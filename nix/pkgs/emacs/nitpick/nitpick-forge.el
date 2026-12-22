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
    ("git.gutimore.net" . nitpick-forge-gitea-submit))
  "What posts a review, by the host its document names.
Each entry is (HOST . FUNCTION).  FUNCTION is called with the review alist
`nitpick-export-review' builds and returns the URL of what it posted, or nil
when the forge names none.

Every Forgejo and Gitea instance speaks the same API, so adding one is adding
its host here against `nitpick-forge-gitea-submit'."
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
  "Return an API token for HOST, or signal that there is none.
The environment first, because that is how this token is already handed to
scripts; `auth-source' after it, for a machine line in ~/.authinfo.gpg."
  (or (let ((env (getenv nitpick-forge-gitea-token-env)))
        (and env (not (string-empty-p env)) env))
      (let ((found (car (auth-source-search :host host :max 1 :require '(:secret)))))
        (when found
          (let ((secret (plist-get found :secret)))
            (if (functionp secret) (funcall secret) secret))))
      (user-error "No API token for %s: set $%s or add it to auth-source"
                  host nitpick-forge-gitea-token-env)))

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
  "Send PAYLOAD to URL as TOKEN by METHOD (POST by default); return the body.
Signals on any status the API does not call success, with what it said, so a
rejected review is never reported as a published one."
  (let* ((url-request-method (or method "POST"))
         (url-request-extra-headers
          `(("Content-Type" . "application/json")
            ("Accept" . "application/json")
            ("Authorization" . ,(concat "token " token))))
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

(defun nitpick-forge-gitlab-find-pr (_host repo branch)
  "Return the open merge request of REPO from BRANCH, or nil.
GitLab numbers a merge request per project, as `iid\='.  Drafting against
GitLab works; submitting to it has no driver yet."
  (nitpick-forge--first-number
   (nitpick-forge--cli-json "glab" "mr" "list" "--repo" repo
                            "--source-branch" branch "--output" "json")
   'iid))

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

;;;; Dispatch

(defun nitpick-forge-submit (review)
  "Post REVIEW to the forge its host names and return the URL, or nil."
  (let ((host (alist-get 'host review)))
    (funcall (nitpick-forge-driver host) review)))

(provide 'nitpick-forge)
;;; nitpick-forge.el ends here
