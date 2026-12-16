;;; diffwalk-patch.el --- A patch buffer as magit's own sections -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Julio Cesar

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A `diff-mode' buffer holds no magit sections, and a tree navigates sections.
;; So the text is washed through magit's own washer into a magit diff buffer,
;; and the tree is drawn of that.
;;
;; The consequence is visible and is the point: the buffer beside the tree is a
;; second buffer, not the one that was opened.  What it gains is magit's reading
;; of the diff - folding, section motion, and everything keyed to it.

;;; Code:

(require 'diffwalk-core)

(declare-function magit-diff-wash-diffs "magit-diff" (args &optional limit))
(declare-function magit-refresh-buffer "magit-mode" (&optional toplevel))
(declare-function magit-set-header-line-format "magit-mode" (string))
(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function magit-diff-mode "magit-diff" ())
(defvar magit-diff-mode-map)

;;;; State

(defvar-local diffwalk-patch--text nil
  "The patch this buffer was washed from.
Kept because a refresh has nothing else to wash: there is no repository to
ask, which is what separates a patch from a diff git wrote.")

(defvar-local diffwalk-patch--label nil
  "What to call the patch this buffer was washed from.")

;;;; Washing

(defun diffwalk-patch--strip-prefixes ()
  "Drop the a/ and b/ path prefixes from the headers of the patch at hand.
magit's washer reads what `git diff --no-prefix' writes; a forge serves the
prefixes, and left in they make every file a rename of itself.  Headers only:
a patch of a patch has lines inside its hunks that look like headers."
  (goto-char (point-min))
  (while (re-search-forward "^diff --git " nil t)
    (beginning-of-line)
    (let* ((start (point))
           ;; A marker: every replacement below shortens the header it is the
           ;; end of.
           (end (copy-marker
                 (save-excursion
                   (forward-line 1)
                   (if (re-search-forward "^\\(?:@@\\|diff --git \\)" nil t)
                       (match-beginning 0)
                     (point-max))))))
      (save-restriction
        (narrow-to-region start end)
        (when (looking-at "diff --git a/\\(.*\\) b/\\1$")
          (replace-match "diff --git \\1 \\1"))
        (while (re-search-forward "^\\(---\\|\\+\\+\\+\\) [ab]/" nil t)
          (replace-match "\\1 "))
        (goto-char (point-min))
        (when (re-search-forward "^Binary files a/\\(.*\\) and b/\\(.*\\) differ$" nil t)
          (replace-match "Binary files \\1 and \\2 differ")))
      (goto-char end)
      (set-marker end nil))))

(defun diffwalk-patch--insert (text)
  "Insert TEXT at point, and wash it into magit's own diff sections.
The washer only ever reads the buffer in front of it, so a patch becomes the
sections `git diff' would have produced."
  (let ((beg (point)))
    (insert text)
    (save-restriction
      (narrow-to-region beg (point))
      (diffwalk-patch--strip-prefixes)
      (goto-char (point-min))
      (magit-diff-wash-diffs nil))))

(defun diffwalk-patch-diff-p (text)
  "Whether TEXT holds something magit's washer would find a file in."
  (and (string-match-p "^\\(?:diff --git \\|--- \\)" text) t))

;;;; The buffer

(define-derived-mode diffwalk-patch-mode magit-diff-mode "Magit Patch"
  "Major mode for a diff washed from a patch rather than read from git.
A magit diff buffer in every other way; refreshing it washes the patch again,
which is all a diff with no repository behind it can be refreshed from."
  :group 'diffwalk)

(defconst diffwalk-patch--definitions
  '(progn
     (defun diffwalk-patch-refresh-buffer ()
       "Wash this buffer's patch, again.
Magit's own refresh for `diffwalk-patch-mode': the mode's name is what
`magit-refresh-buffer' derives this one's from."
       (magit-set-header-line-format (concat " " diffwalk-patch--label))
       (magit-insert-section (diffbuf)
         (diffwalk-patch--insert diffwalk-patch--text))))
  "Held as data until magit is loaded.
`magit-insert-section' is a macro and magit is deliberately out of scope when
this file is compiled, the same way `diffwalk' holds its treemacs node
types.  Everything the body calls is a function, compiled as usual.")

(defvar diffwalk-patch--defined nil
  "Whether `diffwalk-patch--definitions' has been evaluated.")

(defun diffwalk-patch--define ()
  "Load magit's diff machinery and evaluate the definitions, once."
  (unless diffwalk-patch--defined
    (require 'magit-diff)
    (eval diffwalk-patch--definitions t)
    (setq diffwalk-patch--defined t)))

(defun diffwalk-patch-buffer-name (label)
  "Return the name of the buffer LABEL's patch is washed into."
  (format "*diffwalk-patch: %s*" label))

(defun diffwalk-patch--buffer (text label root)
  "Return the buffer TEXT is washed into, washing it if need be.
LABEL names it and ROOT is what its paths are relative to, which is where
git calls the washer makes are run."
  (diffwalk-patch--define)
  (let ((buffer (get-buffer (diffwalk-patch-buffer-name label))))
    (if buffer
        (with-current-buffer buffer
          (setq-local diffwalk-patch--text text)
          (magit-refresh-buffer)
          buffer)
      (with-current-buffer (get-buffer-create (diffwalk-patch-buffer-name label))
        (setq default-directory root)
        (diffwalk-patch-mode)
        (setq-local diffwalk-patch--text text
                    diffwalk-patch--label label)
        (magit-refresh-buffer t)
        (current-buffer)))))

;;;; The source

(defun diffwalk-patch-source (text label &optional root)
  "Return the source reading the patch TEXT, named LABEL.
ROOT is what its paths are relative to, `default-directory' by default.  The
washed buffer is the source's own - it made it - so a tree may narrow it.

What no patch says is the revision it was taken against, so the source names
no sides, and nothing can be checked out of it."
  (let ((root (or root default-directory)))
    (unless (diffwalk-patch-diff-p text)
      (user-error "%s holds no diff" label))
    (diffwalk-make-source
     :label label
     :root root
     :own t
     :entries (lambda ()
                (diffwalk-diff-changes (diffwalk-patch--buffer text label root)))
     :diff (lambda () (diffwalk-patch--buffer text label root)))))

(defun diffwalk-patch-buffer-source (buffer)
  "Return the source reading the patch BUFFER holds as text.
Its root is the repository the buffer is of, so the files it names can be
opened; outside one, its own directory."
  (with-current-buffer buffer
    (diffwalk-patch-source
     (buffer-substring-no-properties (point-min) (point-max))
     (or (buffer-file-name) (buffer-name))
     (or (ignore-errors (magit-toplevel)) default-directory))))

(provide 'diffwalk-patch)
;;; diffwalk-patch.el ends here
