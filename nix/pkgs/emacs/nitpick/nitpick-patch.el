;;; nitpick-patch.el --- Review a patch, whatever wrote it -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (magit "4.0"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; A patch read into the pane `nitpick-tree' draws, rather than a range read
;; out of git: `git diff | nitpick' from a shell, a .diff file from `M-x
;; nitpick-patch', or the diff a forge serves (`nitpick-pr', which builds on
;; what is here).  The diff beside the pane is magit's own, washed out of the
;; patch text rather than run, so the pane's keys all work on it.
;;
;; What a patch holds is the changes; what it does not hold is the files, and
;; what it does not say is the revision it was taken against.  So a source
;; declares what it can answer for - `nitpick-patch' names the worktree the
;; patch was piped from, where `o' opens the files on disk, and `nitpick-pr'
;; names a pull request, where the first `o' checks one out.  Neither can
;; anchor a review comment on a bare patch.

;;; Code:

(require 'nitpick)
(require 'nitpick-tree)

(declare-function magit-diff-mode "magit-diff" ())
(declare-function magit-diff-wash-diffs "magit-diff" (args &optional limit))
(declare-function magit-file-at-point "magit-git" (&optional expand assert))
(declare-function magit-refresh-buffer "magit-mode" (&optional created &rest args))
(declare-function magit-set-header-line-format "magit-mode" (string))
(declare-function magit-toplevel "magit-git" (&optional directory))
(defvar magit-diff-mode-map)

;;;; Options

(defcustom nitpick-patch-directory (expand-file-name "nitpick" temporary-file-directory)
  "Where the patches read into the pane are kept.
`nitpick-pr' writes the forge's diff here, one file per pull request, and a
patch with no repository behind it has its pane keyed under here too - there
is no checkout to key it by, and nothing is written there for one."
  :type 'directory
  :group 'nitpick)

(defun nitpick-patch--directory ()
  "Return `nitpick-patch-directory', made if it is not there yet."
  (let ((dir (file-name-as-directory nitpick-patch-directory)))
    (make-directory dir t)
    dir))

;;;; What a source answers for

(defvar-local nitpick-patch--source nil
  "The source plist this buffer's patch was washed from.

`nitpick-tree' reads `:label', `:diff', `:sides' and `:check-out' out of it;
the keys read here are:

  :label     what the pane and the diff's header line call the patch
  :note      what the header line adds, when the patch needs a caveat
  :file      the patch itself, washed on every refresh
  :visit     (FILE LINE) opening a file the patch names, or nil for none
  :comment   why `nitpick-comment' has nothing to anchor a thread on")

;;;; The patch as a magit diff buffer

(defun nitpick-patch--buffer-name (source)
  "Return the name of the buffer SOURCE's patch is washed into."
  (format "*nitpick: %s*" (plist-get source :label)))

(defun nitpick-patch--header-line (source)
  "Return the header line of the buffer SOURCE's patch is washed into.
No leading space: magit's own header line starts with one."
  (concat (plist-get source :label)
          (let ((note (plist-get source :note)))
            (and note (concat "  " note)))))

(defun nitpick-patch--strip-prefixes ()
  "Drop the a/ and b/ path prefixes from the headers of the patch in the buffer.
magit's washer reads what `git diff --no-prefix\=' writes; a forge serves the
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

(defun nitpick-patch--insert (file)
  "Insert FILE at point, and wash it into magit's own diff sections.
The washer only ever reads the buffer in front of it, so a patch becomes the
sections `git diff' would have produced - which is what the pane narrows to."
  (let ((beg (point)))
    (goto-char (+ beg (cadr (insert-file-contents file))))
    (save-restriction
      (narrow-to-region beg (point))
      (nitpick-patch--strip-prefixes)
      (goto-char (point-min))
      (magit-diff-wash-diffs nil))))

(defun nitpick-patch-visit ()
  "Open the file the point is in, as the patch's source can give it.
`RET' and `S-RET' in a patch buffer: a patch holds no files, so what opens
one is the source's own answer - the files on disk for a patch piped out of a
worktree, and a checkout of the pull request for `nitpick-pr'."
  (interactive)
  (let ((source (or nitpick-patch--source (user-error "Not a patch buffer")))
        (file (or (magit-file-at-point) (user-error "No file here"))))
    (funcall (or (plist-get source :visit)
                 (user-error "This patch has no files to open"))
             file (nitpick--visit-line 'new))))

(defun nitpick-patch-comment ()
  "Say why there is nothing to comment on.
A thread is anchored on a pull request's head commit and on the files it
names; a patch on its own carries neither."
  (interactive)
  (user-error
   "%s" (or (plist-get nitpick-patch--source :comment)
            "Not a pull request: there is nothing to anchor a comment on")))

(defvar nitpick-patch-mode-map
  (let ((map (make-sparse-keymap)))
    ;; Remaps, because the keys themselves are bound in magit's section maps,
    ;; which are text properties and outrank any mode map here.
    (define-key map [remap nitpick-visit] #'nitpick-patch-visit)
    (define-key map [remap nitpick-visit-other] #'nitpick-patch-visit)
    (define-key map [remap nitpick-comment] #'nitpick-patch-comment)
    map)
  "Keymap of a patch buffer, on top of `magit-diff-mode-map'.")

(define-derived-mode nitpick-patch-mode magit-diff-mode "Magit Patch"
  "Major mode for a diff washed from a patch rather than read from git.
A magit diff buffer in every other way; refreshing it re-washes the patch,
which is all a diff with no repository behind it can be refreshed from."
  :group 'nitpick)

(defconst nitpick-patch--definitions
  '(progn
     (defun nitpick-patch-refresh-buffer ()
       "Wash this buffer's patch, again.
Magit's own refresh for `nitpick-patch-mode': the mode's name is what
`magit-refresh-buffer' derives this one's from."
       (magit-set-header-line-format
        (nitpick-patch--header-line nitpick-patch--source))
       (magit-insert-section (diffbuf)
         (nitpick-patch--insert (plist-get nitpick-patch--source :file)))))
  "Held as data until magit is loaded.
`magit-insert-section' is a macro and magit is deliberately out of scope when
this file is compiled, the same way `nitpick-tree' holds its treemacs node
types.  Everything the body calls is a function, compiled as usual.")

(defvar nitpick-patch--defined nil
  "Whether `nitpick-patch--definitions' has been evaluated.")

(defun nitpick-patch--define ()
  "Load magit's diff machinery and evaluate the definitions, once."
  (unless nitpick-patch--defined
    (require 'magit-diff)
    (eval nitpick-patch--definitions t)
    (setq nitpick-patch--defined t)))

(defun nitpick-patch--buffer (source &optional reread)
  "Return the buffer SOURCE's patch is washed into, washing it if need be.
With REREAD the patch file is washed again, which is how a second read of the
same source reaches a buffer that is already up.  Never displayed here: where
the diff goes is the pane's business."
  (nitpick-patch--define)
  (let ((buffer (get-buffer (nitpick-patch--buffer-name source))))
    (cond
     ((and buffer reread)
      (with-current-buffer buffer (magit-refresh-buffer))
      buffer)
     (buffer buffer)
     (t
      (with-current-buffer (get-buffer-create (nitpick-patch--buffer-name source))
        ;; Not the repository the review was started from: magit would send
        ;; every git call the washer makes into a tree the patch need not be
        ;; of.  What the patch does name, it names through `:visit'.
        (setq default-directory (nitpick-patch--directory))
        (nitpick-patch-mode)
        (setq-local nitpick-patch--source source)
        (magit-refresh-buffer t)
        (current-buffer))))))

;;;; A patch of a worktree

(defun nitpick-patch--worktree-visit (root file line)
  "Open ROOT's copy of FILE, at LINE, and paint the changes it holds.
Where `RET' in a diff lands for a patch piped out of a worktree: the new side
of those changes is the file on disk, so it is the file itself that opens -
editable, with its LSP and with diff-hl painting it."
  (let ((path (expand-file-name file root)))
    (unless (file-exists-p path)
      (user-error "%s is not in %s" file (abbreviate-file-name root)))
    (switch-to-buffer (find-file-noselect path))
    (nitpick-tree--paint-buffer)
    (if line
        (progn (goto-char (point-min)) (forward-line (1- line)))
      (nitpick-tree--show-hunk))))

(defun nitpick-patch--root (directory)
  "Return the worktree DIRECTORY is in, or nil when it is in none."
  (and directory
       (file-directory-p directory)
       (let ((default-directory (file-name-as-directory directory)))
         (magit-toplevel))))

(defun nitpick-patch--label (file)
  "Return what to call the patch in FILE."
  (file-name-nondirectory (directory-file-name file)))

(defun nitpick-patch--pane-root (file root)
  "Return the directory the pane folds the patch in FILE's paths under.
ROOT when the patch came out of one: its paths are that worktree's, and the
files it names are there to open.  Failing that a directory of its own under
`nitpick-patch-directory', named after the patch - nothing is written there,
the pane only needs an absolute prefix to key its nodes by."
  (or (and root (file-name-as-directory root))
      (file-name-as-directory
       (expand-file-name (nitpick-patch--label file) (nitpick-patch--directory)))))

(defun nitpick-patch--source (file &optional root)
  "Return what the pane needs to drive the patch in FILE.

ROOT is the worktree the patch was taken out of, when it was: its files are
the new side of every change, so `o' opens them and diff-hl paints them, and
`:sides' says so with the sentinel `nitpick--visit-exists-p' reads.  The old
side is nil whatever ROOT is - a patch does not say which revision it was
taken against, so the only honest answer is that there is none to open.

With no ROOT the patch is all there is: the diff reads, and opening a file
says there is none."
  (let (source)
    (setq source
          (list :label (nitpick-patch--label file)
                :note (unless root "no worktree")
                :file file
                :sides (cons nil (and root "{worktree}"))
                :visit (and root
                            (lambda (path line)
                              (nitpick-patch--worktree-visit root path line)))
                :diff (lambda () (nitpick-patch--buffer source))))
    source))

(defun nitpick-patch--diff-p (file)
  "Whether FILE holds something magit's washer would find a file in."
  (with-temp-buffer
    (insert-file-contents file nil 0 65536)
    (goto-char (point-min))
    (and (re-search-forward "^\\(?:diff --git \\|--- \\)" nil t) t)))

;;;; The command

;;;###autoload
(defun nitpick-patch (file &optional directory)
  "Review the patch in FILE, the way a diff piped to `nitpick' is read.

The pane `nitpick-tree' draws, over the files the patch changes, with the
patch itself as the diff beside it - what `git diff | diffnav' shows, from a
patch Emacs is handed rather than one it runs.  This is what the `nitpick'
shell front end calls: it spools its standard input to a file and names it
here.

DIRECTORY is where the patch was taken, and only its worktree is kept.  Given
one, the patch's new side is that worktree, so `o' in the pane and `RET' on a
hunk open the files themselves - editable, painted by diff-hl.  Given none,
the patch is all there is to read: the diff and the pane are the whole review
and nothing opens.

What no patch says is the revision it was taken against, so the base side
never opens, and `nitpick-comment' has no pull request to anchor a thread
on - `nitpick-pr' is the command for one of those.

Interactively, the patch is read by name and the repository at hand is the
DIRECTORY."
  (interactive
   (list (read-file-name "Review patch: " nil nil t)
         default-directory))
  (let ((file (expand-file-name file)))
    (unless (file-readable-p file)
      (user-error "Cannot read %s" file))
    (unless (nitpick-patch--diff-p file)
      (user-error "%s holds no diff" (nitpick-patch--label file)))
    (let* ((root (nitpick-patch--root directory))
           (source (nitpick-patch--source file root)))
      (nitpick-patch--buffer source 'reread)
      (nitpick-tree (nitpick-patch--pane-root file root) nil source))))

(provide 'nitpick-patch)

;;; nitpick-patch.el ends here
