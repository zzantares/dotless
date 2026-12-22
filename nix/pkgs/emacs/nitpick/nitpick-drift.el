;;; nitpick-drift.el --- Re-anchor a review after the author pushes -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (magit "4.0"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; A review drafted offline goes stale when the author pushes: the lines each
;; comment was anchored on have moved, or stopped existing.
;;
;; Most of that is arithmetic and is done here.  `git diff -M' follows a
;; rename, and `git blame --reverse' maps a line range forward through history
;; - and says, by naming the commit each line last existed in, which lines
;; survived to the new head at all.  A comment whose lines all survived is
;; re-anchored exactly; `nitpick-rebase' does that and re-pins the document.
;;
;; What is left is not arithmetic.  Whether a comment on a line the author
;; rewrote has been addressed, or still stands against the new code, is a
;; question about the comment's meaning.  Those entries are marked
;; `NITPICK_DRIFT: stale' and left alone, for a person or the paired
;; `nitpick-rebase' agent skill to settle.

;;; Code:

(require 'org)
(require 'subr-x)

(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function nitpick-export-review "ox-nitpick" (&optional buffer))

(defgroup nitpick-drift nil
  "Re-anchoring a review document after the pull request moves."
  :group 'nitpick
  :prefix "nitpick-drift-")

(defvar nitpick-drift-worktree-functions nil
  "Functions called with a review alist to name the worktree it reviews.
Each is called until one answers with a directory.  A review document names a
repository, not a checkout of it, so this is how a pane or a project that
knows which checkout answers for it.")

;;;; Reading git

(defcustom nitpick-drift-git-executable "git"
  "The git used to map lines forward.  Nix pins this to a store path."
  :type 'string
  :group 'nitpick-drift)

(defun nitpick-drift--git (root &rest args)
  "Return the output of git ARGS in ROOT, or nil when it fails."
  (let ((default-directory root))
    (with-temp-buffer
      (when (zerop (apply #'call-process nitpick-drift-git-executable
                          nil t nil args))
        (buffer-string)))))

(defun nitpick-drift--head (root)
  "Return the commit ROOT is on."
  (or (string-trim (or (nitpick-drift--git root "rev-parse" "HEAD") ""))
      (user-error "Cannot read HEAD of %s" root)))

(defun nitpick-drift--renames (root old new)
  "Return what moved between OLD and NEW in ROOT, as an alist.
Each entry is (OLD-PATH . NEW-PATH), NEW-PATH nil for a file that was deleted.
A path with no entry did not move.

Taken over the whole tree on purpose: limiting the pathspec to the old name
hides the destination from rename detection, and git then reports the rename
as a plain delete."
  (let ((out (nitpick-drift--git root "diff" "--name-status" "-M" old new))
        (renames nil))
    (dolist (line (split-string (or out "") "\n" t))
      (cond
       ((string-match "\\`R[0-9]*\t\\([^\t]+\\)\t\\(.+\\)\\'" line)
        (push (cons (match-string 1 line) (match-string 2 line)) renames))
       ((string-match "\\`D\t\\(.+\\)\\'" line)
        (push (cons (match-string 1 line) nil) renames))))
    renames))

(defun nitpick-drift--renamed (renames path)
  "Return what PATH is called now, according to RENAMES.
PATH itself when it did not move, nil when it is gone altogether."
  (let ((entry (assoc path renames)))
    (if entry (cdr entry) path)))

(defun nitpick-drift--blame (root old new path start end)
  "Map lines START..END of PATH at OLD forward to NEW.
Return a list of (OLD-LINE NEW-LINE COMMIT), where COMMIT is the last one the
line existed in: equal to NEW when the line is still there, and an earlier one
when the author has since rewritten or removed it."
  (let ((out (nitpick-drift--git root "blame" "--reverse"
                                 (format "%s..%s" old new)
                                 "-L" (format "%d,%d" start end)
                                 "--porcelain" "--" path)))
    (when out
      (let (lines)
        (dolist (line (split-string out "\n" t))
          ;; The porcelain header of a group: <sha> <line at NEW> <line at OLD>
          ;; [<count>].  Reversed blame numbers the new side second.
          (when (string-match "\\`\\([0-9a-f]\\{40\\}\\) \\([0-9]+\\) \\([0-9]+\\)" line)
            (push (list (string-to-number (match-string 3 line))
                        (string-to-number (match-string 2 line))
                        (match-string 1 line))
                  lines)))
        (nreverse lines)))))

;;;; Re-anchoring one comment

(defun nitpick-drift--remap (root old new comment renames)
  "Return COMMENT re-anchored against NEW, or nil when that needs judgement.
RENAMES is `nitpick-drift--renames' for OLD..NEW.  Nil whenever the lines did
not simply move: the file is gone, a line was rewritten or removed, or what was
one range is no longer contiguous."
  (let* ((path (alist-get 'path comment))
         (line (alist-get 'line comment))
         (start (or (alist-get 'start-line comment) line))
         (moved (nitpick-drift--renamed renames path)))
    (when moved
      (let ((mapped (nitpick-drift--blame root old new path start line)))
        (when (and mapped
                   (= (length mapped) (1+ (- line start)))
                   ;; Every line still present at NEW: blame names the commit
                   ;; a line last existed in, so anything but NEW means the
                   ;; author has since touched it.
                   (seq-every-p (lambda (m) (equal (nth 2 m) new)) mapped)
                   ;; And still one run, not scattered through the file.
                   (let ((news (mapcar #'cadr mapped)))
                     (equal news (number-sequence (car news)
                                                  (+ (car news) (1- (length news)))))))
          (let ((news (mapcar #'cadr mapped)))
            (append `((path . ,moved)
                      (line . ,(car (last news)))
                      (start-line . ,(and (alist-get 'start-line comment)
                                          (car news))))
                    (seq-remove (lambda (cell)
                                  (memq (car cell) '(path line start-line)))
                                comment))))))))

;;;; The document

(defconst nitpick-drift--head-re "^#\\+NITPICK_HEAD:\\(.*\\)$"
  "The keyword naming the commit a document's anchors were written against.")

(defun nitpick-drift--document-head ()
  "Return the commit this document's anchors were written against."
  (save-excursion
    (goto-char (point-min))
    (if (re-search-forward nitpick-drift--head-re nil t)
        (string-trim (match-string 1))
      (user-error "The document has no #+NITPICK_HEAD: to re-anchor from"))))

(defun nitpick-drift--set-document-head (head)
  "Record HEAD as what this document's anchors are now written against."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward nitpick-drift--head-re nil t)
      (replace-match (format "#+NITPICK_HEAD: %s" head) t t))))

(defun nitpick-drift--worktree (review)
  "Return the worktree holding the pull request REVIEW is of.
Recorded in the document once answered, because a review is read more than
once and nobody wants to name the checkout every time."
  (or (save-excursion
        (goto-char (point-min))
        (when (re-search-forward "^#\\+NITPICK_WORKTREE:\\(.*\\)$" nil t)
          (let ((dir (string-trim (match-string 1))))
            (and (not (string-empty-p dir)) (file-directory-p dir) dir))))
      (run-hook-with-args-until-success 'nitpick-drift-worktree-functions review)
      (let ((dir (read-directory-name
                  (format "Worktree of %s: " (alist-get 'repo review))
                  nil nil t)))
        (unless (file-directory-p dir) (user-error "Not a directory: %s" dir))
        (save-excursion
          (goto-char (point-min))
          (if (re-search-forward "^#\\+NITPICK_HEAD:.*$" nil t)
              (progn (goto-char (match-end 0))
                     (insert (format "\n#+NITPICK_WORKTREE: %s"
                                     (directory-file-name dir))))
            (insert (format "#+NITPICK_WORKTREE: %s\n" (directory-file-name dir)))))
        dir)))

(defun nitpick-drift--entries ()
  "Return a marker for every comment entry of this document."
  (let (markers)
    (org-map-entries
     (lambda ()
       (when (org-entry-get nil "NITPICK_PATH")
         (push (point-marker) markers))))
    (nreverse markers)))

(defun nitpick-drift--comment-at-point ()
  "Return the comment anchored at the entry at point."
  (let ((start (org-entry-get nil "NITPICK_START_LINE")))
    (list (cons 'path (org-entry-get nil "NITPICK_PATH"))
          (cons 'line (string-to-number (or (org-entry-get nil "NITPICK_LINE") "0")))
          (cons 'start-line (and start (string-to-number start)))
          (cons 'side (or (org-entry-get nil "NITPICK_SIDE") "RIGHT")))))

(defun nitpick-drift--write-at-point (remapped head)
  "Write REMAPPED back to the entry at point, pinned to HEAD."
  (org-entry-put nil "NITPICK_PATH" (alist-get 'path remapped))
  (org-entry-put nil "NITPICK_LINE" (number-to-string (alist-get 'line remapped)))
  (if (alist-get 'start-line remapped)
      (org-entry-put nil "NITPICK_START_LINE"
                     (number-to-string (alist-get 'start-line remapped)))
    (org-entry-delete nil "NITPICK_START_LINE"))
  (org-entry-put nil "NITPICK_COMMIT" head)
  (org-entry-delete nil "NITPICK_DRIFT")
  ;; The heading is the anchor written out, so it has to follow it.
  (org-edit-headline
   (format "%s:%s" (alist-get 'path remapped)
           (if (alist-get 'start-line remapped)
               (format "%s-%s" (alist-get 'start-line remapped)
                       (alist-get 'line remapped))
             (alist-get 'line remapped)))))

;;;; Commands

;;;###autoload
(defun nitpick-rebase ()
  "Re-anchor this review document on the pull request's current head.
Fetch the worktree to the new head first - `nitpick-refresh' does that - since
what the comments are moved onto is where that checkout now is.

A comment whose lines simply moved is re-anchored and re-pinned.  One whose
lines the author rewrote or removed, or whose file is gone, is left where it
is and marked `NITPICK_DRIFT: stale': where it belongs now is a question about
what the comment says, not about line numbers.  Submitting is refused while
any remain."
  (interactive)
  (require 'ox-nitpick)
  (let* ((review (nitpick-export-review))
         (old (nitpick-drift--document-head))
         (root (nitpick-drift--worktree review))
         (new (nitpick-drift--head root))
         (renames nil)
         (moved 0) (stale 0) (already 0))
    (when (equal old new)
      (user-error "Already anchored on %s" (substring new 0 (min 7 (length new)))))
    ;; Once for the whole document, not once per comment.
    (setq renames (nitpick-drift--renames root old new))
    (save-excursion
      (dolist (marker (nitpick-drift--entries))
        (goto-char marker)
        (let ((comment (nitpick-drift--comment-at-point)))
          (if (equal (org-entry-get nil "NITPICK_COMMIT") new)
              (setq already (1+ already))
            (let ((remapped (nitpick-drift--remap root old new comment renames)))
              (cond
               (remapped (nitpick-drift--write-at-point remapped new)
                         (setq moved (1+ moved)))
               (t (org-entry-put nil "NITPICK_DRIFT" "stale")
                  (setq stale (1+ stale)))))))
        (set-marker marker nil)))
    (nitpick-drift--set-document-head new)
    (save-buffer)
    (message "Re-anchored on %s: %d moved, %d stale%s"
             (substring new 0 (min 7 (length new))) moved stale
             (if (> already 0) (format ", %d already there" already) ""))))

;;;###autoload
(defun nitpick-rebase-file (file)
  "Re-anchor the review document FILE, and return what it did as a string.
The entry point for a caller outside Emacs - `nitpick --rebase' is this over
`emacsclient' - so it settles the three things such a caller cannot:

FILE need not be open, and a buffer opened for it here is closed again rather
than left in whatever workspace happened to be current.  A buffer with unsaved
changes stops it: `nitpick-rebase' saves, and a half-written comment is not
something to commit on someone else's behalf.  Nothing to do is answered for
rather than signalled over, and so is anything that would otherwise be asked
in a minibuffer no caller of this can see."
  (let* ((file (expand-file-name file))
         (open (find-buffer-visiting file))
         (buf (or open (find-file-noselect file))))
    (unwind-protect
        ;; Plain text: what is read out of an Org buffer carries properties,
        ;; and a caller reading this off emacsclient is handed `#("..."' then.
        (substring-no-properties
         (with-current-buffer buf
           (unless (derived-mode-p 'org-mode) (org-mode))
           (cond
            ((buffer-modified-p)
             (user-error "%s has unsaved changes: save it first" (buffer-name)))
            ;; Before anything reads it: without one, `nitpick-rebase' asks for
            ;; the worktree, and a prompt in a daemon is a wedged daemon.
            ((not (nitpick-drift--worktree-noprompt nil))
             (user-error "%s names no #+NITPICK_WORKTREE: to re-anchor against"
                         (buffer-name)))
            ((not (nitpick-drift-behind))
             (format "nothing to re-anchor: already on %s"
                     (nitpick-drift--document-head)))
            (t (nitpick-rebase)))))
      ;; Never over a modified buffer: killing one asks, which is the prompt
      ;; this function exists to avoid.
      (unless (or open (buffer-modified-p buf)) (kill-buffer buf)))))

(defun nitpick-drift--worktree-noprompt (_review)
  "Return the worktree recorded in this document, without asking for one."
  (let ((nitpick-drift-worktree-functions nil))
    (ignore-errors
      (save-excursion
        (goto-char (point-min))
        (when (re-search-forward "^#\\+NITPICK_WORKTREE:\\(.*\\)$" nil t)
          (let ((dir (string-trim (match-string 1))))
            (and (not (string-empty-p dir)) (file-directory-p dir) dir)))))))

(defun nitpick-drift-behind (&optional prompt)
  "Return the commit this document is behind, or nil when it is current.
The worktree's HEAD is what it is compared against, so bring that to the pull
request's head first - `nitpick-refresh'.  Without PROMPT, a document with no
`#+NITPICK_WORKTREE:' answers nil rather than asking for one."
  (let* ((review (progn (require 'ox-nitpick) (nitpick-export-review)))
         (root (if prompt
                   (nitpick-drift--worktree review)
                 (nitpick-drift--worktree-noprompt review))))
    (when root
      (let ((head (ignore-errors (nitpick-drift--document-head)))
            (now (nitpick-drift--head root)))
        (and head now (not (string-empty-p now)) (not (equal head now)) now)))))

(defun nitpick-drift--markers ()
  "Count what the entries of this document are marked, without touching git.
Keys: `stale', `addressed', and `off-head' - those not pinned to the
document's own head."
  (let ((stale 0) (addressed 0) (off-head 0)
        (head (nitpick-drift--document-head)))
    (save-excursion
      (org-map-entries
       (lambda ()
         (when (org-entry-get nil "NITPICK_PATH")
           ;; Only `stale' blocks.  The `nitpick-rebase' skill marks a comment
           ;; the author has since dealt with `addressed', which is a note on a
           ;; finished review, not an anchor nobody has checked.
           (pcase (org-entry-get nil "NITPICK_DRIFT")
             ("stale" (setq stale (1+ stale)))
             ("addressed" (setq addressed (1+ addressed))))
           (unless (equal (org-entry-get nil "NITPICK_COMMIT") head)
             (setq off-head (1+ off-head)))))))
    (list (cons 'stale stale) (cons 'addressed addressed)
          (cons 'off-head off-head))))

(defun nitpick-drift-status (&optional prompt)
  "Return what has drifted in this review document, as an alist.
`nitpick-drift--markers' plus `behind', the commit the document is behind, or
nil.  PROMPT allows asking which worktree to compare against."
  (append (nitpick-drift--markers)
          (list (cons 'behind (nitpick-drift-behind prompt)))))

;;;###autoload
(defun nitpick-drift-check (&optional noerror no-prompt)
  "Report whether this review document still matches the pull request's head.
Unless NOERROR, signals when the document is behind that head, or when any
comment is marked stale.  NO-PROMPT keeps it from asking which worktree to
compare against, answering as though none were known.

This compares against a worktree, which knows nothing of a push until it is
fetched.  What the pull request is really on is checked by the driver as it
publishes - see `nitpick-forge--require-current\=' - so this is the early and
cheap answer, not the authoritative one.

It refuses rather than warns because an anchor from an older commit is not
merely rejected by the forge.  A line that still falls inside the new diff is
accepted there, against whatever code now sits at that number, so an
un-re-anchored review posts comments on the wrong lines and says nothing."
  (interactive)
  ;; Markers first: they are read from the buffer, so a review already known to
  ;; be unfinished is refused without running git or asking for a worktree.
  (let* ((markers (nitpick-drift--markers))
         (stale (alist-get 'stale markers)))
    (when (and (not noerror) (> stale 0))
      (user-error "%d comment(s) marked stale: re-anchor them, or clear NITPICK_DRIFT"
                  stale))
    (let* ((behind (nitpick-drift-behind (and (not noerror) (not no-prompt))))
           (status (append markers (list (cons 'behind behind)))))
      (when (and (not noerror) behind)
        (user-error "The pull request has moved to %s: run `nitpick-rebase' first"
                    (substring behind 0 (min 7 (length behind)))))
      (when (called-interactively-p 'interactive)
        (message "%s" (nitpick-drift--describe status)))
      status)))

(defun nitpick-drift--describe (status)
  "Return a one-line reading of STATUS."
  (let ((behind (alist-get 'behind status))
        (stale (alist-get 'stale status))
        (addressed (alist-get 'addressed status)))
    (concat
     (if behind
         (format "Behind %s - `nitpick-rebase' to re-anchor"
                 (substring behind 0 (min 7 (length behind))))
       "On the pull request's head")
     (when (> stale 0) (format "; %d stale" stale))
     (when (> addressed 0) (format "; %d addressed" addressed)))))

;;;###autoload
(defun nitpick-drift-report ()
  "Say whether this review document has drifted, without ever signalling.
Quiet when it is current, and quiet when there is no worktree recorded to
compare against: this runs on opening a document, where a prompt would be an
ambush and an error would be worse."
  (interactive)
  (when (derived-mode-p 'org-mode)
    (let ((status (ignore-errors (nitpick-drift-status nil))))
      (when (and status (or (alist-get 'behind status)
                            (> (alist-get 'stale status) 0)))
        (message "%s" (nitpick-drift--describe status))))))

(defun nitpick-drift--report-on-open ()
  "Report drift when the file just opened is a review document."
  (when (and buffer-file-name
             (string-prefix-p (file-name-as-directory
                               (expand-file-name
                                (if (boundp 'nitpick-org-directory)
                                    (symbol-value 'nitpick-org-directory)
                                  "~/Documents/org/nitpick")))
                              (expand-file-name buffer-file-name)))
    (nitpick-drift-report)))

;;;###autoload
(define-minor-mode nitpick-drift-notify-mode
  "Say so on opening a review document the pull request has moved past.
Opt-in, like the rest of nitpick's defaults: it adds one `git rev-parse' to
opening a file under `nitpick-org-directory', and nothing else."
  :global t
  :group 'nitpick-drift
  (if nitpick-drift-notify-mode
      (add-hook 'find-file-hook #'nitpick-drift--report-on-open)
    (remove-hook 'find-file-hook #'nitpick-drift--report-on-open)))

(provide 'nitpick-drift)
;;; nitpick-drift.el ends here
