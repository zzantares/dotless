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

(declare-function nitpick--graphql "nitpick" (query variables))

(defgroup nitpick-forge nil
  "Posting a review to a forge."
  :group 'nitpick
  :prefix "nitpick-forge-")

(defcustom nitpick-forge-drivers
  '(("github.com" . nitpick-forge-github-submit))
  "What posts a review, by the host its document names.
Each entry is (HOST . FUNCTION).  FUNCTION is called with the review alist
`nitpick-export-review' builds and returns the URL of what it posted, or nil
when the forge names none."
  :type '(alist :key-type (string :tag "Host")
                :value-type (function :tag "Driver"))
  :group 'nitpick-forge)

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
         ;; The document's head is what the anchors were written against; the
         ;; forge's is where they have to land. They differ after a push, which
         ;; is `nitpick-rebase''s business - here the forge's wins, so a line
         ;; outside the current diff is refused by GitHub rather than
         ;; misplaced by us.
         (vars `((pr . ,(car pr)) (oid . ,(cdr pr))
                 (event . ,(alist-get 'verdict review))
                 (threads . ,threads)
                 ,@(unless (string-empty-p body) `((body . ,body)))))
         (data (nitpick--graphql q vars)))
    (alist-get 'url (alist-get 'pullRequestReview
                               (alist-get 'addPullRequestReview data)))))

;;;; Dispatch

(defun nitpick-forge-submit (review)
  "Post REVIEW to the forge its host names and return the URL, or nil."
  (let ((host (alist-get 'host review)))
    (funcall (nitpick-forge-driver host) review)))

(provide 'nitpick-forge)
;;; nitpick-forge.el ends here
