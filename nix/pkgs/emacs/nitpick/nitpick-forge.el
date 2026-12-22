;;; nitpick-forge.el --- Post a review to the forge it names -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; One driver per forge, chosen by the host an Org review document names, so
;; `ox-nitpick' can hand a review over without knowing whose API it is.
;;
;; A driver is a function of one argument - the review alist `ox-nitpick'
;; builds - which posts it and returns the URL of what it posted, or nil.
;; Register one by adding it to `nitpick-forge-drivers'.

;;; Code:

(require 'subr-x)
(require 'seq)
(require 'json)
(require 'url)
(require 'url-http)
(require 'url-util)
(require 'auth-source)
(require 'format-spec)

(declare-function nitpick--graphql "nitpick" (query variables))
(declare-function nitpick--gh "nitpick" ())
(defvar url-http-end-of-headers)

(defgroup nitpick-forge nil
  "Posting a review to a forge."
  :group 'nitpick
  :prefix "nitpick-forge-")

(defcustom nitpick-forge-drivers
  '(("github.com"       . nitpick-forge-github-submit)
    ("codeberg.org"     . nitpick-forge-gitea-submit)
    ("git.gutimore.net" . nitpick-forge-gitea-submit)
    ("gitlab.com"       . nitpick-forge-gitlab-submit))
  "What posts a review, by the host its document names.
Each entry is (HOST . FUNCTION).  FUNCTION is called with the review alist
`nitpick-export-review' builds and returns the URL of what it posted, or nil
when the forge names none.

Every instance of a given forge speaks the same API, so adding one is adding
its host here against the driver its kind already has:
`nitpick-forge-gitea-submit' for Forgejo and Gitea,
`nitpick-forge-gitlab-submit' for GitLab."
  :type '(alist :key-type (string :tag "Host")
                :value-type (function :tag "Driver"))
  :group 'nitpick-forge)

(defcustom nitpick-forge-pr-finders
  '(("github.com"       . nitpick-forge-github-find-pr)
    ("codeberg.org"     . nitpick-forge-gitea-find-pr)
    ("git.gutimore.net" . nitpick-forge-gitea-find-pr)
    ("gitlab.com"       . nitpick-forge-gitlab-find-pr))
  "What finds the pull request for a branch, by host.
Each entry is (HOST . FUNCTION).  FUNCTION is called with the host, the
owner/name repository and the branch, and returns the number of the open pull
request from that branch, or nil.

A host with no finder is not an error: nitpick asks for the number instead,
which is also what happens when the forge is unreachable."
  :type '(alist :key-type (string :tag "Host")
                :value-type (function :tag "Finder"))
  :group 'nitpick-forge)

(defcustom nitpick-forge-pr-url-formats
  '(("github.com"       . "https://%h/%r/pull/%n")
    ("codeberg.org"     . "https://%h/%r/pulls/%n")
    ("git.gutimore.net" . "https://%h/%r/pulls/%n")
    ("gitlab.com"       . "https://%h/%r/-/merge_requests/%n"))
  "Where a pull request is read in a browser, by host.
Each entry is (HOST . FORMAT), with `%h' the host, `%r' the owner/name
repository and `%n' the number.

A host absent here gets no URL rather than a guessed one: every forge spells
that path differently - GitHub `pull', Forgejo and Gitea `pulls', GitLab
`-/merge_requests' - so a guess is a link that 404s."
  :type '(alist :key-type (string :tag "Host")
                :value-type (string :tag "URL format"))
  :group 'nitpick-forge)

(defun nitpick-forge-pr-url (host repo number)
  "Return the browser URL of pull request NUMBER of REPO on HOST, or nil.
Nil when `nitpick-forge-pr-url-formats' names no format for HOST."
  (let ((format (alist-get host nitpick-forge-pr-url-formats nil nil #'equal)))
    (when (and format repo number)
      (format-spec format `((?h . ,host) (?r . ,repo) (?n . ,number))))))

(defun nitpick-forge-find-pr (host repo branch)
  "Return the open pull request of REPO on HOST from BRANCH, or nil.
Never signals.  Finding the number is a convenience on the way to drafting a
review, and a forge that cannot be reached must leave drafting possible - so a
failure here means nitpick asks, rather than that nitpick stops."
  (let ((finder (alist-get host nitpick-forge-pr-finders nil nil #'equal)))
    (when (and finder branch (not (string-empty-p branch)))
      (ignore-errors (funcall finder host repo branch)))))

(defun nitpick-forge--first-number (json key)
  "Return KEY of the first object in JSON, a list of alists, as a number."
  (let ((value (alist-get key (car json))))
    (and (numberp value) value)))

(defun nitpick-forge--cli-json (program &rest args)
  "Run PROGRAM with ARGS and parse its standard output as JSON, or nil."
  (with-temp-buffer
    (when (zerop (apply #'call-process program nil (list t nil) nil args))
      (goto-char (point-min))
      (ignore-errors (json-parse-buffer :object-type 'alist :array-type 'list)))))

(defun nitpick-forge-driver (host)
  "Return the driver for HOST, or signal that there is none."
  (or (alist-get host nitpick-forge-drivers nil nil #'equal)
      (user-error "No driver for %s: see `nitpick-forge-drivers'" host)))

(defun nitpick-forge--split-repo (repo)
  "Return (OWNER . NAME) for REPO, which is owner/name."
  (let ((parts (split-string repo "/" t)))
    (unless (= 2 (length parts))
      (user-error "Not an owner/name repository: %s" repo))
    (cons (nth 0 parts) (nth 1 parts))))

(defun nitpick-forge--postable (review)
  "Signal unless REVIEW has something to post."
  (when (and (string-empty-p (or (alist-get 'summary review) ""))
             (null (alist-get 'comments review)))
    (user-error "Nothing to post: the document has no comments and no summary"))
  review)

(defun nitpick-forge--sha (value)
  "Return VALUE as a commit to compare against, or nil when it is not one."
  (and (stringp value)
       (let ((trimmed (string-trim value)))
         (and (not (string-empty-p trimmed)) trimmed))))

(defun nitpick-forge--abbrev (sha)
  "Return the first seven characters of SHA."
  (substring sha 0 (min 7 (length sha))))

(defun nitpick-forge--require-current (review forge-head)
  "Signal unless REVIEW was anchored on FORGE-HEAD, the head the forge is on.
Every driver calls this before it posts, with the head it reads from the forge
in the same breath.  It is the only check that sees what the pull request is
actually on: the local one compares the document against a worktree, which
knows nothing of a push until it is fetched.

It matters because the forge is no safety net.  An anchor outside the new diff
is rejected there, but one still inside it is accepted against whatever code
now sits at that line number, and the comment lands on something unrelated
with nothing said.

When either commit cannot be read - the document names none, or the forge
answered without one - this asks whether to publish regardless.  Not knowing is
not evidence of staleness, so refusing outright would make one unexpected API
shape enough to stop every review.  But it is not a check either, and passing
in silence would pass it off as one.  A failed request is a different thing and
has already raised by the time this runs."
  (let ((head (nitpick-forge--sha (alist-get 'head review)))
        (forge-head (nitpick-forge--sha forge-head))
        (name (format "%s#%s" (alist-get 'repo review) (alist-get 'pr review))))
    (cond
     ((and head forge-head)
      (unless (equal head forge-head)
        (user-error "%s is on %s, the review on %s: fetch, then `nitpick-rebase'"
                    name (nitpick-forge--abbrev forge-head)
                    (nitpick-forge--abbrev head))))
     ((not (yes-or-no-p
            (format "Cannot tell whether %s has moved (%s).  Publish anyway? "
                    name (if head
                             "the forge did not say which commit it is on"
                           "the review document names no commit"))))
      (user-error "Not submitted"))))
  review)

;;;; Talking to an API directly

(defun nitpick-forge--token (host env)
  "Return an API token for HOST, from the variable named ENV or `auth-source'.
Signals when there is none.  The environment first, because that is how these
tokens are already handed to scripts; `auth-source' after it, for a machine
line in ~/.authinfo.gpg."
  (or (let ((value (getenv env)))
        (and value (not (string-empty-p value)) value))
      (let ((found (car (auth-source-search :host host :max 1 :require '(:secret)))))
        (when found
          (let ((secret (plist-get found :secret)))
            (if (functionp secret) (funcall secret) secret))))
      (user-error "No API token for %s: set $%s or add it to auth-source" host env)))

(defun nitpick-forge--request (url auth payload &optional method)
  "Send PAYLOAD to URL with AUTH by METHOD (POST by default); return the body.
AUTH is the (HEADER . VALUE) pair the forge authenticates by, since Forgejo and
GitLab disagree on which header that is.  Signals on any status the API does
not call success, with what it said, so a rejected review is never reported as
a published one."
  (let* ((url-request-method (or method "POST"))
         (url-request-extra-headers
          `(("Content-Type" . "application/json")
            ("Accept" . "application/json")
            ,auth))
         (url-request-data (and payload
                                (encode-coding-string (json-encode payload) 'utf-8)))
         (buffer (url-retrieve-synchronously url t)))
    (unless buffer (error "No answer from %s" url))
    (unwind-protect
        (with-current-buffer buffer
          (goto-char (point-min))
          (let ((status (and (re-search-forward "\\`HTTP/[0-9.]+ \\([0-9]+\\)" nil t)
                             (string-to-number (match-string 1))))
                (body (buffer-substring-no-properties
                       (min (1+ (or url-http-end-of-headers (point-min))) (point-max))
                       (point-max))))
            (unless (and status (<= 200 status) (< status 300))
              (error "%s said %s: %s" url (or status "nothing") (string-trim body)))
            (unless (string-empty-p (string-trim body))
              (json-parse-string body :object-type 'alist :array-type 'list))))
      (kill-buffer buffer))))

;;;; GitHub

(defun nitpick-forge-github--pull-request (owner name number)
  "Return (ID . HEAD-OID) for pull request NUMBER of OWNER/NAME.
Read from the forge rather than from a worktree, because a review document
need not have one: it may have been written against a patch."
  (let* ((q "query($owner:String!,$name:String!,$number:Int!){
               repository(owner:$owner,name:$name){
                 pullRequest(number:$number){ id headRefOid } } }")
         (data (nitpick--graphql q `((owner . ,owner) (name . ,name)
                                     (number . ,number))))
         (pr (alist-get 'pullRequest (alist-get 'repository data))))
    (unless (alist-get 'id pr)
      (user-error "No pull request %s in %s/%s" number owner name))
    (cons (alist-get 'id pr) (alist-get 'headRefOid pr))))

(defun nitpick-forge-github-find-pr (_host repo branch)
  "Return the open pull request of REPO from BRANCH on github.com, or nil.
`gh pr list\=' rather than `pr view\=': it takes the repository and the branch as
arguments, so it answers from anywhere, not only from inside that checkout."
  (nitpick-forge--first-number
   (nitpick-forge--cli-json (nitpick--gh) "pr" "list" "--repo" repo
                            "--head" branch "--state" "open"
                            "--limit" "1" "--json" "number")
   'number))

(defun nitpick-forge-github--thread (comment)
  "Return COMMENT as a GitHub draft review thread.
A range needs both ends on the same side, which is the only side a comment
anchored on removed lines has."
  (let* ((line (alist-get 'line comment))
         (start (alist-get 'start-line comment))
         (side (or (alist-get 'side comment) "RIGHT"))
         (thread `((path . ,(alist-get 'path comment))
                   (body . ,(alist-get 'body comment))
                   (line . ,line)
                   (side . ,side))))
    (if (and start (/= start line))
        (append thread `((startLine . ,start) (startSide . ,side)))
      thread)))

(defun nitpick-forge-github-submit (review)
  "Post REVIEW to github.com and return the URL of the published review.
One mutation: `addPullRequestReview' takes the whole batch of threads and,
given an event, publishes rather than leaving it pending.  So a review either
lands whole or does not land, instead of half-posting if the network drops
between two comments."
  (nitpick-forge--postable review)
  (let* ((repo (nitpick-forge--split-repo (alist-get 'repo review)))
         (number (string-to-number (alist-get 'pr review)))
         (pr (nitpick-forge-github--pull-request (car repo) (cdr repo) number))
         ;; Free: that query reads the head alongside the node id.
         (_ (nitpick-forge--require-current review (cdr pr)))
         (body (or (alist-get 'summary review) ""))
         (threads (apply #'vector
                         (mapcar #'nitpick-forge-github--thread
                                 (alist-get 'comments review))))
         (q "mutation($pr:ID!,$oid:GitObjectID!,$body:String,
                      $event:PullRequestReviewEvent!,
                      $threads:[DraftPullRequestReviewThread!]){
               addPullRequestReview(input:{pullRequestId:$pr,commitOID:$oid,
                 body:$body,event:$event,threads:$threads}){
                 pullRequestReview { url state } } }")
         ;; The anchors were written against the document's head; they have to
         ;; land on the forge's. A line outside the new diff is refused here,
         ;; but one still inside it is accepted against whatever code now sits
         ;; at that number - so `nitpick-drift-check' refuses to get this far
         ;; with a document the pull request has moved past.
         (vars `((pr . ,(car pr)) (oid . ,(cdr pr))
                 (event . ,(alist-get 'verdict review))
                 (threads . ,threads)
                 ,@(unless (string-empty-p body) `((body . ,body)))))
         (data (nitpick--graphql q vars)))
    (alist-get 'url (alist-get 'pullRequestReview
                               (alist-get 'addPullRequestReview data)))))

;;;; Forgejo and Gitea

(defcustom nitpick-forge-gitea-token-env "FORGEJO_ACCESS_TOKEN"
  "Environment variable holding the API token, tried before `auth-source'."
  :type 'string
  :group 'nitpick-forge)

(defun nitpick-forge-gitea--token (host)
  "Return an API token for HOST, or signal that there is none."
  (nitpick-forge--token host nitpick-forge-gitea-token-env))

(defun nitpick-forge-gitea--event (verdict)
  "Return VERDICT as the review state Gitea names it.
It agrees with GitHub on two of the three and calls the other APPROVED."
  (pcase verdict
    ("APPROVE" "APPROVED")
    ((or "COMMENT" "REQUEST_CHANGES") verdict)
    (_ (user-error "Not a review verdict: %s" verdict))))

(defun nitpick-forge-gitea--comment (comment)
  "Return COMMENT as a Gitea review comment.
Gitea anchors a comment on one line per side - `new_position' on the pull
request's, `old_position' on the base's - and has no range, so a range is
posted on the line it ends at."
  (let ((line (alist-get 'line comment))
        (left (equal (alist-get 'side comment) "LEFT")))
    `((path . ,(alist-get 'path comment))
      (body . ,(alist-get 'body comment))
      (new_position . ,(if left 0 line))
      (old_position . ,(if left line 0)))))

(defun nitpick-forge-gitea--repo-url (host owner name)
  "Return the API endpoint of the OWNER/NAME repository on HOST."
  (format "https://%s/api/v1/repos/%s/%s" host owner name))

(defun nitpick-forge-gitea--pull-url (host owner name pr)
  "Return the endpoint describing PR of OWNER/NAME on HOST."
  (format "%s/pulls/%s" (nitpick-forge-gitea--repo-url host owner name) pr))

(defun nitpick-forge-gitea--url (host owner name pr)
  "Return the create-review endpoint for PR of OWNER/NAME on HOST."
  (concat (nitpick-forge-gitea--pull-url host owner name pr) "/reviews"))

(defun nitpick-forge-gitea--head (host owner name pr token)
  "Return the commit PR of OWNER/NAME on HOST is on, or nil.
Nil rather than an error when the API answers without one: a head that cannot
be read is not evidence that the review is stale."
  (let ((answer (nitpick-forge-gitea--request
                 (nitpick-forge-gitea--pull-url host owner name pr)
                 token nil "GET")))
    (alist-get 'sha (alist-get 'head answer))))

(defun nitpick-forge-gitea--request (url token payload &optional method)
  "Send PAYLOAD to URL as TOKEN by METHOD (POST by default); return the body."
  (nitpick-forge--request url (cons "Authorization" (concat "token " token))
                          payload method))

(defun nitpick-forge-gitea-find-pr (host repo branch)
  "Return the open pull request of REPO from BRANCH on HOST, or nil.
Over the API rather than `tea\=', which is not installed here and would be a
second way to hold the same token.  The list endpoint has no dependable filter
by head branch across versions, so the matching is done here."
  (let* ((parts (nitpick-forge--split-repo repo))
         (url (format "%s/pulls?state=open&limit=50"
                      (nitpick-forge-gitea--repo-url host (car parts) (cdr parts))))
         (answer (nitpick-forge-gitea--request
                  url (nitpick-forge-gitea--token host) nil "GET")))
    (seq-some (lambda (pr)
                (and (equal (alist-get 'ref (alist-get 'head pr)) branch)
                     (let ((number (alist-get 'number pr)))
                       (and (numberp number) number))))
              answer)))

(defun nitpick-forge-gitea-submit (review)
  "Post REVIEW to the Forgejo or Gitea instance it names, returning its URL.
One request: the create-review endpoint takes the whole batch of comments and
an event, so the review is published as a unit."
  (nitpick-forge--postable review)
  (let* ((repo (nitpick-forge--split-repo (alist-get 'repo review)))
         (host (alist-get 'host review))
         (url (nitpick-forge-gitea--url host (car repo) (cdr repo)
                                       (alist-get 'pr review)))
         (body (or (alist-get 'summary review) ""))
         (payload
          `((event . ,(nitpick-forge-gitea--event (alist-get 'verdict review)))
            (comments . ,(apply #'vector
                                (mapcar #'nitpick-forge-gitea--comment
                                        (alist-get 'comments review))))
            ,@(unless (string-empty-p body) `((body . ,body)))))
         (token (nitpick-forge-gitea--token host)))
    ;; One extra GET, and only here: this is the request that publishes.
    (nitpick-forge--require-current
     review (nitpick-forge-gitea--head host (car repo) (cdr repo)
                                       (alist-get 'pr review) token))
    (alist-get 'html_url (nitpick-forge-gitea--request url token payload))))

;;;; GitLab

(defcustom nitpick-forge-gitlab-token-env "GITLAB_TOKEN"
  "Environment variable holding the API token, tried before `auth-source'."
  :type 'string
  :group 'nitpick-forge)

(defun nitpick-forge-gitlab--token (host)
  "Return an API token for HOST, or signal that there is none."
  (nitpick-forge--token host nitpick-forge-gitlab-token-env))

(defun nitpick-forge-gitlab--request (url token payload &optional method)
  "Send PAYLOAD to URL as TOKEN by METHOD (POST by default); return the body."
  (nitpick-forge--request url (cons "PRIVATE-TOKEN" token) payload method))

(defun nitpick-forge-gitlab--project-url (host repo)
  "Return the API endpoint of the REPO project on HOST.
GitLab takes a project as its whole path in one URL-encoded segment, so a
nested group needs no splitting - and must not be split, which is why this
does not go through `nitpick-forge--split-repo'."
  (format "https://%s/api/v4/projects/%s" host (url-hexify-string repo)))

(defun nitpick-forge-gitlab--mr-url (host repo mr)
  "Return the endpoint describing MR of REPO on HOST."
  (format "%s/merge_requests/%s" (nitpick-forge-gitlab--project-url host repo) mr))

(defun nitpick-forge-gitlab--reviewer-state (verdict)
  "Return VERDICT as the reviewer state GitLab publishes a review with.
GitLab keeps approval apart from the review, so there is no approving state
here: approving is the extra request `nitpick-forge-gitlab--approve' makes."
  (pcase verdict
    ((or "COMMENT" "APPROVE") "reviewed")
    ("REQUEST_CHANGES" "requested_changes")
    (_ (user-error "Not a review verdict: %s" verdict))))

(defun nitpick-forge-gitlab--pairs (diff)
  "Return (NEW->OLD . OLD->NEW) line tables for the unified DIFF of one file.
Only a line both sides have is in either table.  That is what distinguishes a
comment on an unchanged line, which GitLab wants told with both numbers, from
one on a line only this side has, which it wants told with only its own."
  (let ((new->old (make-hash-table))
        (old->new (make-hash-table))
        (old 0)
        (new 0))
    (dolist (line (split-string (or diff "") "\n"))
      (cond
       ((string-match "\\`@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? \\+\\([0-9]+\\)" line)
        (setq old (string-to-number (match-string 1 line))
              new (string-to-number (match-string 2 line))))
       ((string-prefix-p "+" line) (setq new (1+ new)))
       ((string-prefix-p "-" line) (setq old (1+ old)))
       ((string-prefix-p " " line)
        (puthash new old new->old)
        (puthash old new old->new)
        (setq old (1+ old)
              new (1+ new)))))
    (cons new->old old->new)))

(defun nitpick-forge-gitlab--diffs (host repo mr token)
  "Return every diff entry of MR of REPO on HOST.
Paged through to the end: a page short of what was asked for is the last one,
so this needs no response header to know when to stop."
  (let ((per-page 100)
        (page 1)
        (entries nil)
        (more t))
    (while more
      (let ((batch (nitpick-forge-gitlab--request
                    (format "%s/diffs?per_page=%d&page=%d"
                            (nitpick-forge-gitlab--mr-url host repo mr) per-page page)
                    token nil "GET")))
        (setq entries (append entries batch)
              more (and batch (= (length batch) per-page))
              page (1+ page))))
    entries))

(defun nitpick-forge-gitlab--files (entries)
  "Return what ENTRIES, the diff of a merge request, says about each file.
Keyed by both paths, so a comment naming either side of a rename finds it.  The
value is (OLD-PATH NEW-PATH NEW->OLD . OLD->NEW).  A file GitLab collapsed
carries no diff text, so its tables come out empty and its comments are posted
on one side."
  (let ((files nil))
    (dolist (entry entries files)
      (let* ((old-path (alist-get 'old_path entry))
             (new-path (alist-get 'new_path entry))
             (pairs (nitpick-forge-gitlab--pairs (alist-get 'diff entry)))
             (file (list old-path new-path (car pairs) (cdr pairs))))
        (dolist (path (delete-dups (delq nil (list new-path old-path))))
          (push (cons path file) files))))))

(defun nitpick-forge-gitlab--position (comment files refs)
  "Return the diff position COMMENT anchors on, against REFS.
FILES is what `nitpick-forge-gitlab--files' returned.  GitLab has no range, so
a range is posted on the line it ends at, as on Gitea.  Both paths go in every
position because a renamed file is two paths and GitLab asks for both."
  (let* ((path (alist-get 'path comment))
         (line (alist-get 'line comment))
         (left (equal (alist-get 'side comment) "LEFT"))
         (file (alist-get path files nil nil #'equal))
         (paired (and file (gethash line (if left (nth 3 file) (nth 2 file))))))
    `((position_type . "text")
      (base_sha . ,(alist-get 'base_sha refs))
      (start_sha . ,(alist-get 'start_sha refs))
      (head_sha . ,(alist-get 'head_sha refs))
      (old_path . ,(or (nth 0 file) path))
      (new_path . ,(or (nth 1 file) path))
      ,@(if left
            `((old_line . ,line) ,@(and paired `((new_line . ,paired))))
          `((new_line . ,line) ,@(and paired `((old_line . ,paired))))))))

(defun nitpick-forge-gitlab--clear-drafts (host repo mr token)
  "Discard the unpublished draft notes on MR of REPO on HOST, having asked.
A review is published out of whatever drafts the merge request holds, so drafts
left by a submit that failed part way would be posted along with this one - and
drafts written in the web UI would be posted without being seen here.  Neither
is this command's to throw away silently, so it asks, and stops when told no."
  (let ((drafts (nitpick-forge-gitlab--request
                 (format "%s/draft_notes" (nitpick-forge-gitlab--mr-url host repo mr))
                 token nil "GET")))
    (when drafts
      (unless (yes-or-no-p
               (format "%s#%s has %d unpublished draft note(s), which would be posted too.  Discard them? "
                       repo mr (length drafts)))
        (user-error "Not submitted"))
      (dolist (draft drafts)
        (nitpick-forge-gitlab--request
         (format "%s/draft_notes/%s" (nitpick-forge-gitlab--mr-url host repo mr)
                 (alist-get 'id draft))
         token nil "DELETE")))))

(defun nitpick-forge-gitlab--approve (host repo mr token)
  "Approve MR of REPO on HOST, or say why it could not be approved.
GitLab keeps approval apart from the review, and the endpoint belongs to an
API its instance may not have licensed.  By the time this runs the review is
published, so a refusal here is a message about a missing approval rather than
an error about a review that did land."
  (condition-case err
      (nitpick-forge-gitlab--request
       (format "%s/approve" (nitpick-forge-gitlab--mr-url host repo mr)) token nil)
    (error (message "Review published, but %s#%s could not be approved: %s"
                    repo mr (error-message-string err)))))

(defun nitpick-forge-gitlab-submit (review)
  "Post REVIEW to the GitLab instance it names, returning the URL of its MR.
GitLab has no one request that takes a whole review, so each comment is written
as a draft note - invisible until published - and one `bulk_publish' then posts
the batch with the summary and the verdict together.  Failing part way leaves
drafts and no review, which the next submit offers to discard; it cannot leave
half a review published."
  (nitpick-forge--postable review)
  (let* ((host (alist-get 'host review))
         (repo (alist-get 'repo review))
         (mr (alist-get 'pr review))
         (token (nitpick-forge-gitlab--token host))
         (url (nitpick-forge-gitlab--mr-url host repo mr))
         (merge-request (nitpick-forge-gitlab--request url token nil "GET"))
         (refs (alist-get 'diff_refs merge-request))
         (comments (alist-get 'comments review))
         (body (or (alist-get 'summary review) "")))
    (nitpick-forge--require-current review (alist-get 'sha merge-request))
    (nitpick-forge-gitlab--clear-drafts host repo mr token)
    ;; The diff is read once, and only when there is something to anchor: every
    ;; position carries the line the other side has for it.
    (let ((files (and comments
                      (nitpick-forge-gitlab--files
                       (nitpick-forge-gitlab--diffs host repo mr token)))))
      (dolist (comment comments)
        (nitpick-forge-gitlab--request
         (format "%s/draft_notes" url) token
         `((note . ,(alist-get 'body comment))
           (position . ,(nitpick-forge-gitlab--position comment files refs))))))
    (nitpick-forge-gitlab--request
     (format "%s/draft_notes/bulk_publish" url) token
     `((reviewer_state . ,(nitpick-forge-gitlab--reviewer-state
                           (alist-get 'verdict review)))
       ,@(unless (string-empty-p body) `((note . ,body)))))
    (when (equal (alist-get 'verdict review) "APPROVE")
      (nitpick-forge-gitlab--approve host repo mr token))
    (alist-get 'web_url merge-request)))

(defun nitpick-forge-gitlab-find-pr (host repo branch)
  "Return the open merge request of REPO from BRANCH on HOST, or nil.
GitLab numbers a merge request per project, as `iid\='.

Over the API rather than `glab\=', for two reasons: `glab mr list\=' takes no
host, reading one from the checkout or the environment, so it cannot be pointed
at HOST; and glab withholds a token from the environment unless the host is
also in its own configuration file, which is a file no module can write."
  (nitpick-forge--first-number
   (nitpick-forge-gitlab--request
    (format "%s/merge_requests?state=opened&source_branch=%s&per_page=1"
            (nitpick-forge-gitlab--project-url host repo)
            (url-hexify-string branch))
    (nitpick-forge-gitlab--token host) nil "GET")
   'iid))

;;;; Dispatch

(defun nitpick-forge-submit (review)
  "Post REVIEW to the forge its host names and return the URL, or nil."
  (let ((host (alist-get 'host review)))
    (funcall (nitpick-forge-driver host) review)))

(provide 'nitpick-forge)
;;; nitpick-forge.el ends here
