;;; diffwalk.el --- A tree of the files a diff touches, beside it -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Julio Cesar

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A side tree of the files a diff touches, glued to the diff it is of.  Moving
;; in the tree scrolls the diff to that file, or to the subtree of the directory
;; at point, so a diff reads by walking the tree.  `diffwalk' is the command.
;;
;; One tree per diff buffer, as many as there are diff buffers, each pair an
;; atom window.  A buffer the tree was handed rather than built is borrowed: it
;; is scrolled and expanded, never killed, never narrowed by default.
;;
;; `diffwalk-open' draws a tree of a `diffwalk-source', which is how a consumer
;; drives the pane - `nitpick-tree' is one.  See the README.
;;
;; treemacs and magit are run-time dependencies only, so that a second copy
;; cannot shadow the one the user's Emacs installs.

;;; Code:

(require 'cl-lib)
(require 'diff-mode)
(require 'seq)
(require 'subr-x)
(require 'diffwalk-core)

(declare-function magit-section-show "magit-section" (section))
(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function diffwalk-patch-buffer-source "diffwalk-patch" (buffer))
(declare-function treemacs-node-at-point "treemacs-core-utils" ())
(declare-function treemacs-icon-for-dir "treemacs-icons" (path state))
(declare-function treemacs-icon-for-file "treemacs-icons" (path))
(declare-function treemacs-expand-extension-node "treemacs-treelib" (&optional arg))
(declare-function treemacs-collapse-extension-node "treemacs-treelib" (&optional arg))
;; Defined by `diffwalk--definitions', which treemacs' macros can only
;; expand once treemacs itself is loaded.
(declare-function diffwalk--render "diffwalk"
                  (source diff items files narrow))
(defvar treemacs--open-node-states)
(defvar treemacs-position)
(defvar treemacs-width)
(defvar treemacs-space-between-root-nodes)
(defvar magit-refresh-buffer-hook)
(defvar magit-git-debug)

;;;; Options

(defgroup diffwalk nil
  "A tree of the files a diff touches, beside it."
  :group 'diffwalk
  :prefix "diffwalk-")

(defcustom diffwalk-follow t
  "Whether the diff follows the point as the tree is walked.
Off, the tree is a list of files and `d' is what shows the diff of one."
  :type 'boolean
  :group 'diffwalk)

(defcustom diffwalk-narrow nil
  "Whether the diff is narrowed to the file or subtree at point.
Off by default, which is what a borrowed buffer wants: a status buffer
narrowed hides the headers and the stashes you drive it by.  `N' turns it on
for one tree."
  :type 'boolean
  :group 'diffwalk)

(defcustom diffwalk-take-frame nil
  "Whether opening a tree clears the frame down to the pair.
The layout is not given back on closing: one saved on opening is stale by the
time the reading is done."
  :type 'boolean
  :group 'diffwalk)

(defcustom diffwalk-width nil
  "Columns to open a tree at, or nil to follow `treemacs-width'."
  :type '(choice (const :tag "Follow treemacs" nil) integer)
  :group 'diffwalk)

(defcustom diffwalk-width-increment 5
  "Columns `diffwalk-increase-width' resizes a tree by."
  :type 'integer
  :group 'diffwalk)

(defcustom diffwalk-label-function #'diffwalk-label
  "Function returning the text drawn after a node's icon.
Called with the node plist.  Indirect because treemacs node types are global
and declare one label: a consumer adding to a line has nowhere else to say
so."
  :type 'function
  :group 'diffwalk)

(defcustom diffwalk-buffer-name-function #'diffwalk-buffer-name
  "Function returning the name of the tree buffer for a source.
Called with the `diffwalk-source'.  One buffer per diff, so the name has to
say which diff - a single fixed name is what limits a tree to one."
  :type 'function
  :group 'diffwalk)

(defcustom diffwalk-open-hook nil
  "Hook run in the tree buffer once it is drawn and on screen."
  :type 'hook
  :group 'diffwalk)

(defcustom diffwalk-refresh-hook nil
  "Hook run in the tree buffer after it has been re-read."
  :type 'hook
  :group 'diffwalk)

(defcustom diffwalk-close-hook nil
  "Hook run in the tree buffer as it is closed, before its window goes."
  :type 'hook
  :group 'diffwalk)

;;;; Faces

(defface diffwalk-insertions '((t :inherit diff-added))
  "Face of a node's added-line count."
  :group 'diffwalk)

(defface diffwalk-deletions '((t :inherit diff-removed))
  "Face of a node's removed-line count."
  :group 'diffwalk)

(defface diffwalk-status '((t :inherit shadow))
  "Face of a node's status marker, and of what a rename came from."
  :group 'diffwalk)

(defface diffwalk-header '((t :inherit font-lock-constant-face))
  "Face of what the header line says the tree is of."
  :group 'diffwalk)

;;;; What a line says

(defun diffwalk--counts (node)
  "Return NODE's line counts as a string, empty when it has none.
A binary file says so instead: git diffs it without ever saying by how much."
  (let ((added (plist-get node :added))
        (deleted (plist-get node :deleted)))
    (if (plist-get node :binary)
        (propertize " bin" 'face 'diffwalk-status)
      (concat (and added (> added 0)
                   (concat " " (propertize (format "+%d" added)
                                           'face 'diffwalk-insertions)))
              (and deleted (> deleted 0)
                   (concat " " (propertize (format "-%d" deleted)
                                           'face 'diffwalk-deletions)))))))

(defun diffwalk--marker (node)
  "Return NODE's status marker, empty for a plain modification.
`M' is most of any diff, so drawing it on every line says nothing the counts
do not.  Anything else - added, deleted, renamed, untracked - gets a letter."
  (let ((status (plist-get node :status)))
    (if (or (null status) (equal status "M"))
        ""
      (concat " " (propertize (substring status 0 1)
                              'face 'diffwalk-status)))))

(defun diffwalk-label (node)
  "Return the text drawn after NODE's icon."
  (if (plist-get node :dir)
      (concat (propertize (plist-get node :name) 'face 'treemacs-directory-face)
              (diffwalk--counts node))
    (concat (propertize (plist-get node :name) 'face 'treemacs-file-face)
            (diffwalk--marker node)
            (diffwalk--counts node)
            (let ((from (plist-get node :from)))
              (and from (concat " " (propertize (concat "<- " from)
                                                'face 'diffwalk-status)))))))

(defun diffwalk--header (label totals)
  "Return the header line for LABEL and TOTALS."
  (let ((count (nth 0 totals)))
    (concat " " (propertize label 'face 'diffwalk-header)
            (format "  %d file%s" count (if (= count 1) "" "s"))
            (propertize (format " +%d" (nth 1 totals))
                        'face 'diffwalk-insertions)
            (propertize (format " -%d" (nth 2 totals))
                        'face 'diffwalk-deletions))))

(defun diffwalk-buffer-name (source)
  "Return the tree buffer name for SOURCE."
  (format "*diffwalk: %s*" (diffwalk-source-label source)))

;;;; State
;;
;; All of it buffer-local, which is what lets there be more than one tree.  Set
;; from `:and-do', which runs after `treemacs-mode' has wiped the buffer's
;; locals and before the first `:children' call reads them back.

(defvar-local diffwalk--source nil
  "The `diffwalk-source' this tree was drawn from.")

(defvar-local diffwalk--diff-buffer nil
  "The magit buffer this tree navigates.")

(defvar-local diffwalk--items nil
  "The tree's top-level nodes, as `diffwalk-build' returned them.")

(defvar-local diffwalk--files nil
  "The file plists the nodes were built from.")

(defvar-local diffwalk--narrow nil
  "Whether this tree narrows the diff, as opposed to scrolling it.")

(defvar-local diffwalk--followed nil
  "Key of the node the diff was last scrolled to.
So that the several commands a keystroke runs reveal it once, and so that a
command which leaves the point where it was reveals nothing.")

(defvar-local diffwalk--width nil
  "Total width this tree was last given, or nil for the option.")

(defvar-local diffwalk--pane nil
  "In a diff buffer, the tree buffer navigating it.
How a second `diffwalk' finds the tree a buffer already has rather than
drawing a second one.")

;;;; The pair of windows

(defun diffwalk-pane-p (buffer)
  "Whether BUFFER is a live tree."
  (and (bufferp buffer) (buffer-live-p buffer)
       (buffer-local-value 'diffwalk--source buffer)
       t))

(defun diffwalk-pane-of (buffer)
  "Return the live tree navigating BUFFER, or nil."
  (and (buffer-live-p buffer)
       (let ((pane (buffer-local-value 'diffwalk--pane buffer)))
         (and (diffwalk-pane-p pane) pane))))

(defun diffwalk-pane-source (&optional buffer)
  "Return the `diffwalk-source' tree BUFFER was drawn from, or nil.
BUFFER defaults to the current one.  Extend the struct to put a consumer's own
state where a render cannot lose it."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer)
         (buffer-local-value 'diffwalk--source buffer))))

(defun diffwalk-pane-buffers (&optional buffer)
  "Return the live buffers tree BUFFER drives: its diff and its preview."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer)
         (seq-filter #'buffer-live-p
                     (list (buffer-local-value 'diffwalk--diff-buffer buffer)
                           (buffer-local-value 'diffwalk--untracked-buffer
                                               buffer))))))

(defun diffwalk-pane-items (&optional buffer)
  "Return the top-level nodes tree BUFFER drew, as `diffwalk-build' built them."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer)
         (buffer-local-value 'diffwalk--items buffer))))

(defun diffwalk-pane-diff-buffer (&optional buffer)
  "Return the magit buffer tree BUFFER navigates, or nil if it is gone.
BUFFER defaults to the current one."
  (let* ((buffer (or buffer (current-buffer)))
         (diff (and (buffer-live-p buffer)
                    (buffer-local-value 'diffwalk--diff-buffer buffer))))
    (and (buffer-live-p diff) diff)))

(defun diffwalk--window (&optional buffer)
  "Return the window showing tree BUFFER on this frame, or nil."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer) (get-buffer-window buffer))))

(defun diffwalk--diff-window ()
  "Return the window showing this tree's diff, or nil.
Looked up by buffer rather than through the atom: the atom is what keeps the
pair together when windows are split and deleted, not how it is found."
  (and (buffer-live-p diffwalk--diff-buffer)
       (get-buffer-window diffwalk--diff-buffer)))

(defun diffwalk--wanted-width ()
  "Columns to display the tree at: its last resize, or the option."
  (or diffwalk--width
      diffwalk-width
      (if (boundp 'treemacs-width) treemacs-width 40)))

(defun diffwalk--take-frame (diff-window)
  "Leave DIFF-WINDOW alone on the frame, so the tree has room beside it.
Nothing is deleted from inside a side window, where it is an error, and
nothing at all unless `diffwalk-take-frame' asks for it."
  (when (and diffwalk-take-frame
             (window-live-p diff-window)
             (not (window-parameter diff-window 'window-side)))
    (with-selected-window diff-window (delete-other-windows))))

(defun diffwalk--display (buffer diff-window)
  "Show tree BUFFER beside DIFF-WINDOW as one atom, and return its window.
An atom, so a second pair on the frame cannot land between the two."
  (or (get-buffer-window buffer)
      (display-buffer-in-atom-window
       buffer
       `((window . ,diff-window)
         (side . ,(if (boundp 'treemacs-position) treemacs-position 'left))
         (window-width . ,(diffwalk--wanted-width))
         (dedicated . t)))))

(defun diffwalk--unatom (window)
  "Take WINDOW and its atom siblings out of their atom.
What lets a tree close without taking its diff with it."
  (let ((parent (window-parent window)))
    (when parent
      (set-window-parameter parent 'window-atom nil)
      (dolist (sibling (window-list nil 'nomini))
        (when (eq (window-parent sibling) parent)
          (set-window-parameter sibling 'window-atom nil))))))

;;;; The diff beside it

(defun diffwalk--sibling-window ()
  "Return the window beside the tree in its atom, or nil.
Where the diff belongs, whatever buffer is showing there now."
  (let* ((window (diffwalk--window))
         (parent (and window (window-parent window))))
    (and parent
         (seq-find (lambda (sibling)
                     (and (not (eq sibling window))
                          (eq (window-parent sibling) parent)))
                   (window-list nil 'nomini)))))

(defun diffwalk--show-buffer (buffer)
  "Make sure BUFFER is on screen beside the tree, and return its window.
Where it already is, else the tree's own half of the pair."
  (and (buffer-live-p buffer)
       (or (get-buffer-window buffer)
           (let ((window (or (diffwalk--diff-window)
                             (diffwalk--sibling-window))))
             (if window
                 (progn (set-window-buffer window buffer) window)
               (display-buffer buffer))))))

(defun diffwalk--show ()
  "Make sure this tree's diff is on screen, and return its window."
  (diffwalk--show-buffer diffwalk--diff-buffer))

(defun diffwalk--scope (sections narrow)
  "Put the first of SECTIONS at the top of the current window.
With NARROW the window shows nothing but the span SECTIONS cover.  Expanded
either way."
  (widen)
  (if narrow
      (progn (mapc #'magit-section-show sections)
             (narrow-to-region (diffwalk--oref (car sections) 'start)
                               (diffwalk--oref (car (last sections)) 'end)))
    (magit-section-show (car sections)))
  (goto-char (diffwalk--oref (car sections) 'start))
  (recenter 0))

(defun diffwalk--widen ()
  "Give this tree's diff its whole range back, if it is narrowed."
  (when (buffer-live-p diffwalk--diff-buffer)
    (with-current-buffer diffwalk--diff-buffer
      (widen))))

(defun diffwalk-node-at-point ()
  "Return the node plist of the tree's current line, or nil."
  (let ((btn (treemacs-node-at-point)))
    (and btn (get-text-property btn :diffwalk-node))))

(defun diffwalk-goto-file (file)
  "Put point on the tree's line for FILE, and return it, or nil.
The tree is drawn fully expanded, so the line is there to be found."
  (goto-char (point-min))
  (let (found)
    (while (and (not found) (not (eobp)))
      (if (equal (plist-get (diffwalk-node-at-point) :file) file)
          (setq found (point))
        (forward-line 1)))
    found))

(defun diffwalk--node-key (node)
  "Return NODE's key: its path, under its group where it has one.
A status buffer holds the same path under Staged and under Unstaged, and
those are two lines pointing at two sections."
  (let ((group (plist-get node :group))
        (path (plist-get node :path)))
    (if group (cons group path) path)))

(defun diffwalk--group-section (node)
  "Return the section NODE's group is under, or nil for an ungrouped tree."
  (let ((group (plist-get node :group)))
    (and group
         (cdr (assoc group (diffwalk-group-sections diffwalk--diff-buffer))))))

(defun diffwalk--sections (node)
  "Return the sections of this tree's diff that NODE covers."
  (let* ((buffer diffwalk--diff-buffer)
         (root (diffwalk-source-root diffwalk--source))
         (parent (diffwalk--group-section node))
         (all (diffwalk-file-sections buffer parent)))
    (cons all (diffwalk-node-sections all node root))))

;;;; The untracked file git has no version of

(defvar-local diffwalk--untracked-file nil
  "Absolute name of the untracked file this preview shows.")

(defvar-local diffwalk--untracked-buffer nil
  "In a tree, the preview buffer it has read an untracked file into.")

(defvar diffwalk-untracked-mode-map
  (let ((map (make-sparse-keymap)))
    ;; Both keys: git holds no other version of the file, so there is no
    ;; other side for the second one to mean.
    (define-key map (kbd "RET") #'diffwalk-untracked-visit)
    (define-key map (kbd "S-<return>") #'diffwalk-untracked-visit)
    map)
  "Keymap of the untracked preview, composed over `diff-mode-map'.")

(defun diffwalk-untracked-visit ()
  "Open the untracked file this preview shows."
  (interactive)
  (let ((file (or diffwalk--untracked-file
                  (user-error "Not showing an untracked file"))))
    (pop-to-buffer-same-window (find-file-noselect file))))

(defun diffwalk--untracked-diff (file root)
  "Return a buffer showing untracked FILE under ROOT as added lines.
`git diff --no-index' against `/dev/null', in `diff-mode'."
  (let* ((default-directory root)
         ;; --no-index exits non-zero whenever the two files differ, which is
         ;; every time; `magit-git-debug' would report that as a failure.
         (magit-git-debug nil)
         (text (diffwalk-git-output "diff" "--no-index" "--" "/dev/null" file))
         (buffer (get-buffer-create
                  (format "*diffwalk untracked: %s*"
                          (diffwalk-source-label diffwalk--source)))))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        ;; An empty file differs from /dev/null in nothing at all.
        (insert (if (string-empty-p text) (format "%s is empty\n" file) text))
        (diff-mode)
        (use-local-map (make-composed-keymap diffwalk-untracked-mode-map
                                             (current-local-map)))
        (setq-local default-directory root
                    diffwalk--untracked-file (expand-file-name file root)
                    header-line-format (concat " " file "  untracked"))
        (setq buffer-read-only t)
        (goto-char (point-min))))
    buffer))

(defun diffwalk--reveal-untracked (node &optional select)
  "Show NODE's untracked file on screen, selecting it when SELECT.
Returns the window it went in."
  (let* ((root (diffwalk-source-root diffwalk--source))
         (buffer (diffwalk--untracked-diff (plist-get node :file) root))
         (pane (current-buffer)))
    (setq-local diffwalk--untracked-buffer buffer)
    (diffwalk--claim buffer pane 'no-refresh)
    (let ((window (diffwalk--show-buffer buffer)))
      (when (and window select)
        (select-window window))
      window)))

(defun diffwalk-reveal (node &optional select)
  "Show NODE's changes in this tree's diff, and return its window.
Narrowed to NODE when this tree narrows, else scrolled so NODE is at the top.
With SELECT the diff window is selected too."
  (if (equal (plist-get node :status) "?")
      (diffwalk--reveal-untracked node select)
    (diffwalk--reveal-sections node select)))

(defun diffwalk--reveal-sections (node select)
  "Show the sections of this tree's diff that NODE covers, as `diffwalk-reveal'."
  (let* ((both (diffwalk--sections node))
         (all (car both))
         (sections (cdr both))
         ;; Before the window is selected, which makes the diff current: the
         ;; flag is this tree's own local and reads as the default there.
         (narrow (and diffwalk--narrow sections
                      (diffwalk-contiguous-p all sections)))
         (window (diffwalk--show)))
    (cond
     ((and window sections)
      (with-selected-window window
        (diffwalk--scope sections narrow)))
     ((null sections)
      (message "%s: not in the diff - `r' re-reads it"
               (or (plist-get node :file) (plist-get node :name)))))
    (when (and window select)
      (select-window window))
    window))

(defun diffwalk--follow ()
  "Reveal the node the point has moved onto, once per node.
A `user-error' is swallowed, so one unshowable file breaks no keystroke."
  (when diffwalk-follow
    (let* ((node (diffwalk-node-at-point))
           (key (and node (diffwalk--node-key node))))
      (unless (equal key diffwalk--followed)
        (setq diffwalk--followed key)
        (when node
          (ignore-error user-error
            (diffwalk-reveal node)))))))

(defconst diffwalk--hidden-depth -1
  "Depth treemacs gives the invisible node a variadic extension hangs off.")

(defun diffwalk--skip-hidden-parent ()
  "Move the point off the node treemacs hides on the tree's first line.
Treemacs' own motion skips it, evil's does not: `gg' lands on a line drawn as
the first node, where TAB closes the whole tree instead of that node."
  (when (and (= (point) (point-min))
             (eq (get-text-property (point) :depth) diffwalk--hidden-depth)
             (< (line-end-position) (point-max)))
    (forward-line 1)))

(defun diffwalk--post-command ()
  "What the tree does after every command: mind the point, then the diff."
  (diffwalk--skip-hidden-parent)
  (diffwalk--remember-width)
  (diffwalk--follow))

;;;; Width

(defun diffwalk--remember-width ()
  "Record the tree's width, so the next display keeps it."
  (let ((window (diffwalk--window)))
    (when window
      (setq diffwalk--width (window-total-width window)))))

(defun diffwalk--resize (delta)
  "Widen this tree by DELTA columns, or narrow it by -DELTA.
`window-size-fixed' is bound off the way treemacs' own resizing binds it: a
tree leaves it off, a render that has not reached `:and-do' yet has not."
  (let ((window (or (diffwalk--window)
                    (user-error "No diffwalk tree on this frame"))))
    (with-selected-window window
      (let ((window-size-fixed nil))
        (window-resize window delta t)))
    (diffwalk--remember-width)))

(defun diffwalk-increase-width (&optional arg)
  "Widen the tree by `diffwalk-width-increment', ARG times."
  (interactive "p")
  (diffwalk--resize (* (or arg 1) diffwalk-width-increment)))

(defun diffwalk-decrease-width (&optional arg)
  "Narrow the tree by `diffwalk-width-increment', ARG times."
  (interactive "p")
  (diffwalk--resize (- (* (or arg 1) diffwalk-width-increment))))

(defun diffwalk--content-width (window)
  "Columns the longest line in WINDOW's buffer needs, icons and all.
Measured off the text: the tree truncates, so its display is already cut."
  (let ((pixels 0)
        (char (frame-char-width (window-frame window))))
    (with-current-buffer (window-buffer window)
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (setq pixels (max pixels
                            (string-pixel-width
                             (buffer-substring (line-beginning-position)
                                               (line-end-position)))))
          (forward-line 1))))
    (ceiling pixels char)))

(defun diffwalk-fit-width ()
  "Fit the tree to the longest line it draws, capped at half the frame."
  (interactive)
  (let* ((window (or (diffwalk--window)
                     (user-error "No diffwalk tree on this frame")))
         (chrome (- (window-total-width window) (window-body-width window)))
         (wanted (max window-safe-min-width
                      (min (+ (diffwalk--content-width window) chrome 1)
                           (/ (frame-width (window-frame window)) 2)))))
    (diffwalk--resize (- wanted (window-total-width window)))))

;;;; Visiting

(defun diffwalk--visit-window ()
  "Return the window a file opened from the tree should land in.
Never the tree, which `get-mru-window' passes over as dedicated and as the
selected window, and never a split."
  (or (diffwalk--diff-window)
      (get-mru-window (selected-frame) nil :not-selected)))

(defun diffwalk--fold (&optional arg)
  "Expand or collapse the directory on the tree's line.
ARG is treemacs' own prefix argument for one."
  (if (memq (get-text-property (treemacs-node-at-point) :state)
            treemacs--open-node-states)
      (treemacs-collapse-extension-node arg)
    (treemacs-expand-extension-node arg)))

(defun diffwalk-visit-buffer (buffer)
  "Show BUFFER in the window a file opened from the tree lands in.
In that window's history, so `C-x left' works as it would have."
  (let ((window (diffwalk--visit-window)))
    (if window
        (with-selected-window window (switch-to-buffer buffer))
      ;; The tree is the only window: there is nothing to reuse yet.
      (setq window (display-buffer buffer)))
    (when window (select-window window))
    buffer))

(defun diffwalk--visit-worktree (node side)
  "Open NODE's file out of the worktree, and select the window it lands in.
What a source that named no `:visit' gets.  The old side it refuses: there is
no file on disk for it."
  (if (eq side 'old)
      (user-error "%s as it was is the diff's to read, not the tree's"
                  (plist-get node :file))
    (let* ((root (diffwalk-source-root diffwalk--source))
           (file (expand-file-name (plist-get node :file) root)))
      (unless (file-exists-p file)
        (user-error "%s is not in the worktree" (plist-get node :file)))
      (diffwalk-visit-buffer (find-file-noselect file)))))

(defun diffwalk--visit-node (node side &optional arg)
  "Open NODE's file as SIDE holds it, and select the window it lands in.
The source's own `:visit' where it has one, else the worktree.  ARG is the
prefix argument the key carried, for the source to read."
  (let ((visit (diffwalk-source-visit diffwalk--source)))
    (if visit
        (funcall visit node side arg)
      (diffwalk--visit-worktree node side))))

(defun diffwalk-visit (&optional arg)
  "Open the file on the tree's line, or fold the directory on it.
A file opens as the version it belongs to holds it: the worktree for one the
diff changed or added, and nothing for one it deleted - RET reads that in the
diff.  ARG folds a directory; on a file it is the source's to read."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (cond
     ((null node) nil)
     ((plist-get node :dir) (diffwalk--fold arg))
     (t (diffwalk--visit-node node (diffwalk-node-side node) arg)))))

(defun diffwalk-visit-other (&optional arg)
  "Open the file on the tree's line as the other version holds it.
Meaningful only where the source names two sides.  ARG as `diffwalk-visit'."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (cond
     ((null node) nil)
     ((plist-get node :dir) (diffwalk--fold arg))
     (t (diffwalk--visit-node
         node (diffwalk-other-side (diffwalk-node-side node)) arg)))))

(defun diffwalk-visit-diff (&optional stay)
  "Show the changes of the line at point in this tree's diff.
How to ask for it with `diffwalk-follow' off.  With STAY the tree keeps the
point."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (when node
      (setq diffwalk--followed (diffwalk--node-key node))
      (diffwalk-reveal node (not stay)))))

(defun diffwalk-ret (&optional arg)
  "Step into the diff of the file at point, or fold the directory on it.
`o' is what opens the file itself.  ARG folds a directory."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (if (and node (not (plist-get node :dir)))
        (diffwalk-visit-diff)
      (diffwalk-visit arg))))

;;;; Toggles

(defun diffwalk-toggle-follow ()
  "Turn the diff that follows the point in this tree on or off."
  (interactive)
  (setq diffwalk-follow (not diffwalk-follow)
        diffwalk--followed nil)
  (when diffwalk-follow
    (diffwalk--follow))
  (message "diffwalk: follow %s" (if diffwalk-follow "on" "off")))

(defun diffwalk-toggle-narrow ()
  "Narrow this tree's diff to the line at point, or give the range back."
  (interactive)
  (setq diffwalk--narrow (not diffwalk--narrow)
        diffwalk--followed nil)
  (diffwalk--widen)
  (diffwalk--follow)
  (message "diffwalk: narrow %s" (if diffwalk--narrow "on" "off")))

;;;; Keymaps

(defvar diffwalk-mode-map
  (let ((map (make-sparse-keymap)))
    ;; `d' is `treemacs-delete-file' in `treemacs-mode-map', and dead under
    ;; evil, whose motion state suppresses plain letters.  Shadowing it is
    ;; wanted either way: deleting a file out of a diff tree is no accident to
    ;; invite.
    (define-key map "d" #'diffwalk-visit-diff)
    ;; `o' is treemacs' prefix for opening a node in a split.  Here the other
    ;; window is the diff, so splitting it is the friction the tree removes.
    (define-key map "o" #'diffwalk-visit)
    ;; `O' is the other side, which only a source naming both has.  Bound
    ;; either way: the command says so itself rather than going missing.
    (define-key map "O" #'diffwalk-visit-other)
    (define-key map "f" #'diffwalk-toggle-follow)
    ;; `N' rather than `n', which is `treemacs-next-line': the tree is walked
    ;; with it.
    (define-key map "N" #'diffwalk-toggle-narrow)
    ;; `g' and `r' are `treemacs-refresh', which redraws the nodes the tree
    ;; already holds and asks git nothing.  A tree is a snapshot of a diff, so
    ;; its refresh has to re-read it.
    (define-key map "g" #'diffwalk-refresh)
    (define-key map "r" #'diffwalk-refresh)
    ;; `q' is `treemacs-quit', which buries the tree and leaves the diff
    ;; narrowed and claimed.
    (define-key map "q" #'diffwalk-close)
    ;; treemacs' own width keys resize `treemacs-get-local-window', which is
    ;; the file tree, not this one.
    (define-key map ">" #'diffwalk-increase-width)
    (define-key map "<" #'diffwalk-decrease-width)
    (define-key map "w" #'diffwalk-fit-width)
    map)
  "Keymap of a diff tree, on top of `treemacs-mode-map'.")

(define-minor-mode diffwalk-mode
  "Minor mode of a diff tree, for the keys that are only its own.
No behaviour of its own: it is the keymap to rebind, the hook to extend, and
the mode `evil-define-key' hangs an auxiliary map on - which evil users need,
since treemacs' state suppresses plain letters."
  :lighter nil
  :keymap diffwalk-mode-map
  :group 'diffwalk
  ;; Evil installs a minor mode's maps when it normalizes a buffer, which it
  ;; does on state changes, not on a mode turning on.
  (when (fboundp 'evil-normalize-keymaps) (evil-normalize-keymaps)))

(defvar diffwalk-diff-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "j" #'diffwalk-back)
    map)
  "Keymap of a diff a tree navigates, for the keys that walk back to it.
`q' is deliberately not here: the diff is the user's own buffer, and `q'
there is magit's.")

(define-minor-mode diffwalk-diff-mode
  "Minor mode of a diff some tree navigates.
On in the diff while a tree is open on it, so `j' steps back to the tree.
Evil users need an auxiliary map on this mode: magit's state binds `j'."
  :lighter nil
  :keymap diffwalk-diff-mode-map
  :group 'diffwalk
  (when (fboundp 'evil-normalize-keymaps) (evil-normalize-keymaps)))

(defun diffwalk--unclaimed-binding (keys)
  "Return what KEYS run in this buffer with no tree claiming it."
  (let ((diffwalk-diff-mode nil))
    (key-binding keys t)))

(defun diffwalk-back ()
  "Select the tree again, from the diff it handed the point to.
With no tree on screen the key falls back to its ordinary binding here."
  (interactive)
  (let* ((pane (diffwalk-pane-of (current-buffer)))
         (window (and pane (get-buffer-window pane))))
    (if window
        (select-window window)
      (let ((command (diffwalk--unclaimed-binding
                      (this-command-keys-vector))))
        (when (commandp command)
          ;; Motions read `this-command' - `line-move' keeps its goal column
          ;; under it - so the fallback has to run as itself.
          (setq this-command command)
          (call-interactively command))))))

;;;; treemacs node types
;;
;; One monotyped node type, dispatching on whether an item is a directory,
;; because a type declares a single `:child-type': directories and files in the
;; same parent cannot be two types.  Files carry `:leaf' so TAB on one does
;; nothing instead of expanding an empty node.
;;
;; The types are global, and the trees are not: the root reads a buffer-local,
;; which is what lets one type draw every tree.

(defconst diffwalk--definitions
  '(progn
     (treemacs-define-expandable-node-type diffwalk-node
       ;; `treemacs-icon-for-dir' and -for-file, not the theme's own tables:
       ;; these read the icon set treemacs built for this display, so a
       ;; terminal frame gets the text fallbacks instead of nothing.
       :closed-icon (if (plist-get item :dir)
                        (treemacs-icon-for-dir (plist-get item :path) 'closed)
                      (treemacs-icon-for-file (plist-get item :path)))
       :open-icon (if (plist-get item :dir)
                      (treemacs-icon-for-dir (plist-get item :path) 'open)
                    (treemacs-icon-for-file (plist-get item :path)))
       :label (funcall diffwalk-label-function item)
       :key (diffwalk--node-key item)
       :more-properties (if (plist-get item :dir)
                            (list :diffwalk-node item)
                          (list :diffwalk-node item :leaf t))
       :children (plist-get item :children)
       :child-type 'diffwalk-node
       :ret-action #'diffwalk-ret)

     (treemacs-define-variadic-entry-node-type diffwalk-root
       :key 'diffwalk-root
       :children diffwalk--items
       :child-type 'diffwalk-node)

     (defun diffwalk--render (source diff items files narrow)
       "Draw ITEMS in the current buffer as the tree of SOURCE's DIFF.
FILES is what the header's totals are counted over, NARROW whether this tree
narrows the diff it navigates."
       (treemacs-initialize diffwalk-root
         :with-expand-depth 'all
         :and-do (progn
                   (setq-local diffwalk--source source
                               diffwalk--diff-buffer diff
                               diffwalk--items items
                               diffwalk--files files
                               diffwalk--narrow narrow
                               diffwalk--followed nil
                               treemacs-space-between-root-nodes nil
                               ;; `treemacs-mode' locks its buffers at
                               ;; `treemacs-width'.  A diff tree is read by the
                               ;; length of its names, so it is resized.
                               window-size-fixed nil
                               header-line-format
                               (diffwalk--header
                                (diffwalk-source-label source)
                                (diffwalk-totals files)))
                   ;; Buffer-local, and re-added on every render: the locals
                   ;; and the hooks both go when `treemacs-mode' restarts.
                   (add-hook 'post-command-hook
                             #'diffwalk--post-command nil t)
                   (add-hook 'window-configuration-change-hook
                             #'diffwalk--remember-width nil t)
                   (diffwalk-mode 1)))))
  "The treemacs definitions, held as data until treemacs is loaded.
They are macro calls, so a build without treemacs in scope could not compile
them - and putting treemacs in scope would shadow the copy the user's Emacs
installs.  Everything they call is compiled; only this declaration is read.")

(defvar diffwalk--defined nil
  "Whether `diffwalk--definitions' has been evaluated.")

(defun diffwalk--define ()
  "Load treemacs and evaluate the node-type definitions, once.
`treemacs-treelib' by name: it holds the extension macros and nothing in
treemacs proper pulls it in."
  (unless diffwalk--defined
    (require 'treemacs)
    (require 'treemacs-treelib)
    (eval diffwalk--definitions t)
    (setq diffwalk--defined t)))

;;;; Opening, refreshing and closing

(defun diffwalk--claim (diff pane &optional no-refresh)
  "Point DIFF at its tree PANE, and give it the keys that walk back.
With NO-REFRESH magit's refresh hook is left off."
  (when (buffer-live-p diff)
    (with-current-buffer diff
      (setq-local diffwalk--pane pane)
      (diffwalk-diff-mode 1)
      ;; magit replaces every section object when it refreshes, and the tree
      ;; holds them: a status buffer refreshes on every stage.
      (unless no-refresh
        (add-hook 'magit-refresh-buffer-hook
                  #'diffwalk-refresh-for-diff nil t)))))

(defun diffwalk--release (diff)
  "Take DIFF back off its tree: no pane, no keys, no refresh hook."
  (when (buffer-live-p diff)
    (with-current-buffer diff
      (remove-hook 'magit-refresh-buffer-hook #'diffwalk-refresh-for-diff t)
      (diffwalk-diff-mode -1)
      (setq-local diffwalk--pane nil))))

(defun diffwalk-open (source diff)
  "Draw the tree of SOURCE beside DIFF, select it, and return its buffer.
A tree already drawn for DIFF is re-read rather than doubled."
  (diffwalk--define)
  (let* ((existing (diffwalk-pane-of diff))
         (files (diffwalk-source-files source))
         (items (diffwalk-build files (diffwalk-source-root source)))
         (narrow (if existing
                     (buffer-local-value 'diffwalk--narrow existing)
                   (and (diffwalk-source-own source) diffwalk-narrow)))
         ;; Where the tree was, so a re-read does not send the point back to
         ;; the top of a diff being walked line by line.
         (line (and existing
                    (with-current-buffer existing (line-number-at-pos))))
         (buffer (or existing
                     (get-buffer-create
                      (funcall diffwalk-buffer-name-function source))))
         (diff-window (or (get-buffer-window diff)
                          (display-buffer diff))))
    (with-current-buffer buffer
      (diffwalk--render source diff items files narrow))
    (diffwalk--claim diff buffer)
    ;; Before the pair goes up, and only for a tree that is not up already:
    ;; clearing the frame around an open pair would delete its own half.
    (unless existing
      (diffwalk--take-frame diff-window))
    (let ((window (diffwalk--display buffer diff-window)))
      (when window
        (select-window window)
        (when line
          (goto-char (point-min))
          (forward-line (1- line)))
        (diffwalk--skip-hidden-parent)
        ;; Explicitly rather than waiting for the hook, which a re-read driven
        ;; by magit does not reach.
        (diffwalk--follow)
        (run-hooks (if existing
                       'diffwalk-refresh-hook
                     'diffwalk-open-hook))))
    buffer))

(defun diffwalk-redraw ()
  "Draw this tree again from the nodes it already holds, asking git nothing.
What a toggle wants, where `diffwalk-refresh' is a re-read."
  (let ((source diffwalk--source)
        (diff diffwalk--diff-buffer)
        (items diffwalk--items)
        (files diffwalk--files)
        (narrow diffwalk--narrow)
        (line (line-number-at-pos)))
    (diffwalk--render source diff items files narrow)
    (goto-char (point-min))
    (forward-line (1- line))
    (diffwalk--skip-hidden-parent)))

(defun diffwalk-refresh ()
  "Re-read this tree from the diff it navigates.
A tree is a snapshot, so it goes stale exactly when the diff does - and magit
hands out new section objects on every refresh."
  (interactive)
  (let ((source diffwalk--source)
        (diff diffwalk--diff-buffer))
    (if (and source (buffer-live-p diff))
        (save-selected-window (diffwalk-open source diff))
      (user-error "This tree has no diff left to read"))))

(defun diffwalk-refresh-for-diff ()
  "Re-read the tree of the diff buffer this runs in, if it is on screen.
On screen, not merely alive: a closed tree stays closed."
  (let ((pane (diffwalk-pane-of (current-buffer))))
    (when (and pane (get-buffer-window pane t))
      (with-current-buffer pane (diffwalk-refresh)))))

(defun diffwalk--undisplay-window (window)
  "Delete WINDOW, taking its atom apart first so it can be.
A window that cannot be deleted is left alone rather than failing."
  (when (window-live-p window)
    (diffwalk--unatom window)
    (when (eq (window-deletable-p window) t)
      (delete-window window))))

(defun diffwalk-undisplay (pane &optional diff-too)
  "Take tree PANE off screen, keeping everything it holds.
With DIFF-TOO its diff and its untracked preview go too.  Nothing is released
or buried, so the keys that bring the pair back still work."
  (dolist (buffer (cons pane (and diff-too (diffwalk-pane-buffers pane))))
    (dolist (window (get-buffer-window-list buffer nil t))
      (diffwalk--undisplay-window window))))

(defun diffwalk-close (&optional buffer)
  "Close tree BUFFER, or the one at point, and give its window back.
The diff is widened and handed back to magit, and buried rather than killed,
so the key that opened the tree opens it again."
  (interactive)
  (let* ((buffer (or buffer
                     (and (diffwalk-pane-p (current-buffer))
                          (current-buffer))
                     (diffwalk-pane-of (current-buffer))
                     (user-error "No diffwalk tree here")))
         (diff (buffer-local-value 'diffwalk--diff-buffer buffer))
         (preview (buffer-local-value 'diffwalk--untracked-buffer buffer)))
    (with-current-buffer buffer
      (run-hooks 'diffwalk-close-hook)
      (diffwalk--widen))
    (diffwalk--release diff)
    (diffwalk--release preview)
    ;; The tree's window only: the diff is magit's again, and where it was is
    ;; where it stays.
    (diffwalk-undisplay buffer)
    ;; Buried, not killed: the key that opened it opens it again.
    (bury-buffer buffer)))

;;;; The command

(defun diffwalk--source-here ()
  "Return the source for the buffer the point is in, or nil for none.
A magit diff, revision, status or stash buffer, or a `diff-mode' buffer,
whose text is washed into a magit buffer first."
  (cond
   ((derived-mode-p 'magit-diff-mode 'magit-status-mode)
    (diffwalk-buffer-source (current-buffer) (magit-toplevel)))
   ((derived-mode-p 'diff-mode)
    (require 'diffwalk-patch)
    (diffwalk-patch-buffer-source (current-buffer)))))

(defun diffwalk--close-here ()
  "Close the tree of the buffer at point, else the frame's most recent one."
  (let ((pane (or (diffwalk-pane-of (current-buffer))
                  (seq-some (lambda (window)
                              (let ((buffer (window-buffer window)))
                                (and (diffwalk-pane-p buffer)
                                     buffer)))
                            (window-list nil 'nomini)))))
    (if pane
        (diffwalk-close pane)
      (user-error "No diff here, and no diffwalk tree to close"))))

;;;###autoload
(defun diffwalk ()
  "Show a tree of the files the diff in this buffer touches, beside it.

The tree lists only those files, nested by directory, with each one's status
marker and line counts, and moving in it scrolls the diff to that file - or
to the subtree of the directory at point.  `N' narrows the diff to it
instead, `RET' hands the point to the diff, `o' opens the file, `j' steps
back, and `q' closes the tree.

One tree per diff buffer: called again in the same buffer it re-reads that
tree, and a second diff buffer gets a second tree.  In a buffer holding no
diff it closes a tree instead."
  (interactive)
  (let ((source (diffwalk--source-here)))
    (if source
        (diffwalk-open source (current-buffer))
      (diffwalk--close-here))))

(provide 'diffwalk)
;;; diffwalk.el ends here
