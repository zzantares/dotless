;;; ox-nitpick.el --- Export an Org review to a forge -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; An export backend for the review documents `nitpick-org' writes, so posting
;; a review is `C-c C-e' like exporting anything else rather than a verb of its
;; own to remember.
;;
;; Two things it does that a document exporter does not.  The prose of each
;; comment is transcoded to Markdown, which is what every forge wants and what
;; ox is for.  The anchors are not prose at all - they are the properties of
;; each entry - so the result is a list of comments, not one document.
;;
;; Posting happens in the menu entry's action, never in a translator: a
;; transcoder with side effects would fire under `org-export-as' on every
;; preview, and under async export it would fire in another process.  The
;; action is handed ASYNC as its first argument and refuses it.

;;; Code:

(require 'ox)
(require 'ox-md)
(require 'org-element)
(require 'subr-x)

;; Required where they are used: a preview has no business loading a forge
;; client, and nothing but a submit needs the drift check.
(declare-function nitpick-forge-submit "nitpick-forge" (review))
(declare-function nitpick-drift-check "nitpick-drift" (&optional noerror no-prompt))

(defgroup nitpick-export nil
  "Posting an Org review document to a forge."
  :group 'nitpick
  :prefix "nitpick-export-")

;;;; The backend

(defun nitpick-export-src-block (src-block _contents info)
  "Transcode SRC-BLOCK, dropping the lines a comment was written against.
INFO is as any transcoder's.  A block carrying `#+attr_nitpick: :quote t' is
nitpick's own record of those lines; the forge shows the diff itself, so
repeating it in the comment helps nobody.

Any other block is the reviewer's and is kept, fenced and with its language
named - `ox-md' indents code instead, which every forge renders but which
cannot carry a language, and a GitHub suggestion is a \"suggestion\" block."
  (if (org-export-read-attribute :attr_nitpick src-block :quote)
      ""
    (let ((code (org-remove-indentation
                 (org-export-format-code-default src-block info))))
      (format "```%s\n%s```"
              (or (org-element-property :language src-block) "")
              (if (string-suffix-p "\n" code) code (concat code "\n"))))))

(defun nitpick-export--unfill (text)
  "Return TEXT with the lines of each paragraph joined back into one.
A forge renders a single newline inside a comment body as a line break, so
prose filled at 80 columns arrives broken at every fill column.  The document
keeps its fill; what is posted is unfilled.

A blank line still separates paragraphs, and a Markdown hard break - a line
ending in two spaces, which is what an explicit Org line break is by now -
still breaks."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    ;; The horizontal whitespace around the newline goes with it: a line
    ;; indented under a list item must not join as a double space.
    (while (re-search-forward "\\([ \t]*\\)\n[ \t]*" nil t)
      (unless (or (eobp) (eolp)                      ; a blank line follows
                  (eq (char-before (match-beginning 0)) ?\n) ; or precedes
                  (string-suffix-p "  " (match-string 1)))    ; a hard break
        (replace-match " " t t)))
    (buffer-string)))

(defun nitpick-export-paragraph (paragraph contents info)
  "Transcode PARAGRAPH as `ox-md' does, over unfilled CONTENTS.
INFO is as any transcoder's.  See `nitpick-export--unfill'."
  (org-md-paragraph paragraph (nitpick-export--unfill contents) info))

(defun nitpick-export-property-drawer (&rest _)
  "Transcode a property drawer to nothing.
An entry's anchor is read from these properties, not posted as part of it."
  "")

(org-export-define-derived-backend 'nitpick 'md
  :options-alist
  ;; A comment body is prose, not a document: `ox-md' would head each one with
  ;; its own table of contents. `#+OPTIONS: toc:t' still overrides this.
  '((:with-toc nil "toc" nil)
    (:nitpick-host "NITPICK_HOST" nil nil t)
    (:nitpick-repo "NITPICK_REPO" nil nil t)
    (:nitpick-pr "NITPICK_PR" nil nil t)
    (:nitpick-url "NITPICK_URL" nil nil t)
    (:nitpick-base "NITPICK_BASE" nil nil t)
    (:nitpick-head "NITPICK_HEAD" nil nil t))
  :translate-alist
  '((paragraph . nitpick-export-paragraph)
    (src-block . nitpick-export-src-block)
    (property-drawer . nitpick-export-property-drawer))
  :menu-entry
  ;; One key per verdict: the verdict is chosen where the review is sent, and
  ;; the document never carries one. `s' is a plain comment, which is what a
  ;; review is unless it says otherwise.
  '(?n "Export as a pull request review"
       ((?p "Preview what would be posted" nitpick-export-preview)
        (?s "Submit as a comment" nitpick-export-submit)
        (?a "Submit and approve" nitpick-export-submit-approve)
        (?r "Submit and request changes" nitpick-export-submit-request-changes))))

;;;; Reading the document

(defun nitpick-export--prose (headline)
  "Return HEADLINE's prose as Markdown, without its drawer or quoted lines.
Exported on its own rather than as part of one document: what a forge is given
is a comment at a time, and this is the only text of it."
  (let* ((drawer (org-element-map (org-element-contents headline)
                     'property-drawer #'identity nil t))
         (beg (or (and drawer (org-element-property :end drawer))
                  (org-element-property :contents-begin headline)))
         (end (org-element-property :contents-end headline)))
    (when (and beg end (< beg end))
      (string-trim
       (org-export-string-as (buffer-substring-no-properties beg end)
                             'nitpick t)))))

(defun nitpick-export--comment (headline)
  "Return the comment HEADLINE carries, or nil when it anchors on nothing.
Keys: `path', `line', `start-line', `side', `commit', `drift', `body'."
  (let ((path (org-element-property :NITPICK_PATH headline))
        (line (org-element-property :NITPICK_LINE headline)))
    (when (and path line)
      (let ((start (org-element-property :NITPICK_START_LINE headline)))
        (list (cons 'path path)
              (cons 'line (string-to-number line))
              (cons 'start-line (and start (string-to-number start)))
              (cons 'side (or (org-element-property :NITPICK_SIDE headline) "RIGHT"))
              (cons 'commit (org-element-property :NITPICK_COMMIT headline))
              (cons 'drift (org-element-property :NITPICK_DRIFT headline))
              (cons 'body (or (nitpick-export--prose headline) "")))))))

(defun nitpick-export-review (&optional buffer)
  "Return the review BUFFER holds, ready to be posted.
Keys: `host', `repo', `pr', `url', `base', `head', `verdict', `summary' and
`comments'.  An entry with a `NITPICK_PATH' is a comment on those lines;
anything else is part of the review's own summary body.

`verdict' is COMMENT here, which is what a review is unless it says otherwise:
a document carries no verdict, and the one it is published with is the submit
key's - see `nitpick-export--publish'."
  (with-current-buffer (or buffer (current-buffer))
    (unless (derived-mode-p 'org-mode)
      (user-error "Not an Org review document"))
    (let* ((info (org-export-get-environment 'nitpick))
           (tree (org-element-parse-buffer))
           (comments nil)
           (skipped 0)
           (summary nil))
      (org-element-map tree 'headline
        (lambda (headline)
          ;; Only top-level entries are a review's parts; anything nested is
          ;; the reviewer's own structure inside one.
          (when (= 1 (org-element-property :level headline))
            (let ((comment (nitpick-export--comment headline)))
              (cond
               ;; Marked addressed by `nitpick-rebase': the author has already
               ;; dealt with it, so posting it would be noise - and its anchor
               ;; is on lines that no longer exist anyway.
               ((and comment (equal (alist-get 'drift comment) "addressed"))
                (setq skipped (1+ skipped)))
               (comment (push comment comments))
               (t (let ((prose (nitpick-export--prose headline)))
                    (when (and prose (not (string-empty-p prose)))
                      (push prose summary)))))))))
      (list (cons 'skipped skipped)
            (cons 'host (plist-get info :nitpick-host))
            (cons 'repo (plist-get info :nitpick-repo))
            (cons 'pr (plist-get info :nitpick-pr))
            (cons 'url (plist-get info :nitpick-url))
            (cons 'base (plist-get info :nitpick-base))
            (cons 'head (plist-get info :nitpick-head))
            (cons 'verdict "COMMENT")
            (cons 'summary (string-join (nreverse summary) "\n\n"))
            (cons 'comments (nreverse comments))))))

(defun nitpick-export--check (review)
  "Signal when REVIEW cannot be posted as it stands."
  (dolist (key '(host repo pr))
    (unless (and (alist-get key review)
                 (not (string-empty-p (alist-get key review))))
      (user-error "The document names no %s: is its #+NITPICK_%s: line there?"
                  key (upcase (symbol-name key)))))
  (unless (member (alist-get 'verdict review)
                  '("COMMENT" "APPROVE" "REQUEST_CHANGES"))
    (user-error "Not a review verdict: %s" (alist-get 'verdict review)))
  review)

;;;; Preview

(defun nitpick-export--render (review)
  "Insert a readable rendering of REVIEW into the current buffer."
  (insert (format "%s#%s on %s\n" (alist-get 'repo review)
                  (alist-get 'pr review) (alist-get 'host review)))
  (when (alist-get 'url review)
    (insert (format "%s\n" (alist-get 'url review))))
  (insert (format "head: %s   base: %s\n"
                  (or (alist-get 'head review) "?")
                  (or (alist-get 'base review) "?")))
  (let ((comments (alist-get 'comments review))
        (skipped (or (alist-get 'skipped review) 0)))
    (insert (format "%d comment(s)%s\n" (length comments)
                    (if (> skipped 0)
                        (format ", %d skipped as addressed" skipped) "")))
    (let ((summary (alist-get 'summary review)))
      (unless (string-empty-p summary)
        (insert "\n--- summary body ---\n" summary "\n")))
    (dolist (comment comments)
      (insert (format "\n--- %s:%s%s%s ---\n"
                      (alist-get 'path comment)
                      (if (alist-get 'start-line comment)
                          (format "%s-%s" (alist-get 'start-line comment)
                                  (alist-get 'line comment))
                        (alist-get 'line comment))
                      (if (equal (alist-get 'side comment) "LEFT")
                          " (base side)" "")
                      (if (alist-get 'drift comment)
                          (format " [DRIFT: %s]" (alist-get 'drift comment)) "")))
      (insert (alist-get 'body comment) "\n"))))

;;;###autoload
(defun nitpick-export-preview (&optional async _subtreep _visible-only _body-only)
  "Show what posting this review document would send, without sending it.
ASYNC is refused: the point of a preview is to read it here and now."
  (interactive)
  (when async (user-error "A review preview is not exported asynchronously"))
  (let ((review (nitpick-export--check (nitpick-export-review)))
        (buffer (get-buffer-create "*nitpick-review*")))
    (with-current-buffer buffer
      (setq buffer-read-only nil)
      (erase-buffer)
      (nitpick-export--render review)
      (goto-char (point-min))
      (setq buffer-read-only t)
      (local-set-key (kbd "q") #'quit-window))
    (pop-to-buffer buffer)
    review))

;;;; Submitting

(defconst nitpick-export--submitted-re "^#\\+NITPICK_SUBMITTED:\\(.*\\)$"
  "The keyword recording that this document has already been posted.")

(defun nitpick-export--submitted ()
  "Return what this document was posted as, or nil."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward nitpick-export--submitted-re nil t)
      (string-trim (match-string 1)))))

(defun nitpick-export--set-keyword (name value)
  "Set the document's `#+NITPICK_NAME:' keyword to VALUE, adding it if absent.
An added line goes after the last keyword of the preamble, so it reads with
the rest rather than after the first entry, where Org stops reading it as a
keyword at all."
  (save-excursion
    (goto-char (point-min))
    (let ((line (format "#+NITPICK_%s: %s" name value))
          (re (format "^#\\+NITPICK_%s:.*$" name)))
      (if (re-search-forward re nil t)
          (replace-match line t t)
        (goto-char (point-min))
        (if (re-search-forward "^#\\+NITPICK_[A-Z_]+:.*$" nil t)
            (progn (goto-char (match-end 0))
                   (while (looking-at "\n#\\+NITPICK_[A-Z_]+:.*$")
                     (goto-char (match-end 0)))
                   (insert "\n" line))
          (insert line "\n"))))))

(defun nitpick-export--record-submitted (review url)
  "Record in the document that REVIEW has been posted, as URL.
One line, carrying the verdict it went out with: the document itself names no
verdict, so this is the only place that says which key sent it."
  (nitpick-export--set-keyword
   "SUBMITTED" (string-join
                (delq nil (list (format-time-string "[%Y-%m-%d %a %H:%M]")
                                (alist-get 'verdict review)
                                url))
                " "))
  (save-buffer))

(defconst nitpick-export--published-sentences
  '(("APPROVE"         . "%s#%s is now approved")
    ("REQUEST_CHANGES" . "%s#%s now has changes requested")
    ("COMMENT"         . "your comments are now on %s#%s"))
  "What the forge now shows, per verdict, as a sentence about the pull request.
The verdict names the act of submitting; this names its result, which is what
the message is read for.")

(defun nitpick-export--published-message (review url)
  "Return what to say now REVIEW has been posted, as URL.
Says that nothing is left to do, and names the key that opens the pull request
for anyone who wants to see that for themselves.  The key is read from the
binding, so a moved prefix still prints the truth."
  (format "Done - %s%s. %s opens it in the browser"
          (format (or (cdr (assoc (alist-get 'verdict review)
                                  nitpick-export--published-sentences))
                      "%s#%s is posted")
                  (alist-get 'repo review) (alist-get 'pr review))
          (if url (concat ": " url) "")
          (substitute-command-keys "\\[nitpick-browse]")))

(defun nitpick-export--confirm (review)
  "Ask before REVIEW is published, and signal unless it is agreed to."
  (unless (yes-or-no-p
           (format "Publish a %s review of %s#%s with %d comment(s) on %s? "
                   (alist-get 'verdict review) (alist-get 'repo review)
                   (alist-get 'pr review) (length (alist-get 'comments review))
                   (alist-get 'host review)))
    (user-error "Not submitted")))

(defun nitpick-export--publish (verdict async)
  "Publish this review document to the forge it names, with VERDICT.
VERDICT is the submit key's - COMMENT, APPROVE or REQUEST_CHANGES.  A document
carries none: a verdict belongs to the act of publishing, not to the draft,
and a keyword to edit first was one more thing to get wrong.

Asks first: a published review is not something the forge lets you take back.
ASYNC is refused - posting belongs to this process, not to a subordinate one
that the export machinery would run a transcoder in.

A document that has already been posted carries `#+NITPICK_SUBMITTED:' and is
refused, so that reading a finished review cannot post it a second time.
Delete that line to post it again on purpose."
  (when async (user-error "A review is not submitted asynchronously"))
  (let ((already (nitpick-export--submitted)))
    (when already
      (user-error "Already submitted %s; delete the #+NITPICK_SUBMITTED: line to repost"
                  already)))
  (require 'nitpick-forge)
  (require 'nitpick-drift)
  ;; Before the confirmation, so a stale review is stopped rather than offered.
  ;; This one only reads the buffer and the worktree, and never asks which
  ;; worktree: the driver's own check is what authoritatively compares against
  ;; the forge, and it cannot be skipped or raced.
  (nitpick-drift-check nil 'no-prompt)
  (let ((review (nitpick-export-review)))
    (setf (alist-get 'verdict review) verdict)
    (setq review (nitpick-export--check review))
    (nitpick-export--confirm review)
    (let ((url (nitpick-forge-submit review)))
      (nitpick-export--record-submitted review url)
      (message "%s" (nitpick-export--published-message review url))
      url)))

;;;###autoload
(defun nitpick-export-submit (&optional async _subtreep _visible-only _body-only)
  "Publish this review document as a plain comment.
Which is what a review is unless it says otherwise, so it is the key that
needs no thinking about.  ASYNC is refused.  See `nitpick-export--publish'."
  (interactive)
  (nitpick-export--publish "COMMENT" async))

;;;###autoload
(defun nitpick-export-submit-approve (&optional async _subtreep _visible-only _body-only)
  "Publish this review document as an approval.
The comments go with it: a forge takes the verdict and the whole batch of
threads in one request, so approving is not a separate act from commenting.
ASYNC is refused.  See `nitpick-export--publish'."
  (interactive)
  (nitpick-export--publish "APPROVE" async))

;;;###autoload
(defun nitpick-export-submit-request-changes (&optional async _subtreep _visible-only _body-only)
  "Publish this review document requesting changes.
ASYNC is refused.  See `nitpick-export--publish'."
  (interactive)
  (nitpick-export--publish "REQUEST_CHANGES" async))

(provide 'ox-nitpick)
;;; ox-nitpick.el ends here
