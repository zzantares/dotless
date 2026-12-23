;;; diffwalk.el --- A tree of the files a diff touches, beside it -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Julio Cesar

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A side tree of the files a diff touches, glued to the diff it is of.  Moving
;; in the tree scrolls the diff to that file, or to the subtree of the directory
;; at point, so a diff reads by walking the tree.
;;
;; One tree per diff buffer, as many as there are diff buffers.  Each pair is an
;; atom window, so two pairs share a frame without either taking it, and nothing
;; here is held outside the buffer it belongs to.
;;
;; A buffer the tree was handed rather than built is borrowed: it is scrolled and
;; expanded, never killed, never narrowed by default, and the frame it sits in is
;; left as the user arranged it.
;;
;; treemacs draws the tree, and magit holds the diff.  Neither is in scope at
;; build time: the user's own Emacs installs them, and a second copy would shadow
;; that one.

;;; Code:

(require 'cl-lib)
(require 'color)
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

(defcustom diffwalk-heatmap nil
  "Whether a file's background says how much of the diff it is.
Off by default, and `c' is what turns it on: it is a glance at where the
churn is, not a way to read a tree all day - and where `diffwalk-sort' puts
churn first the order has already said it."
  :type 'boolean
  :group 'diffwalk)

(defcustom diffwalk-heatmap-levels 5
  "Steps of heat between the coolest file of a tree and the hottest."
  :type 'integer
  :group 'diffwalk)

(defcustom diffwalk-heatmap-color "#ff4d3d"
  "The colour the hottest step is blended towards."
  :type 'color
  :group 'diffwalk)

(defcustom diffwalk-heatmap-intensity 0.4
  "How far towards `diffwalk-heatmap-color' the hottest step is blended.
1.0 is that colour itself, which no theme wants its own text drawn on."
  :type 'float
  :group 'diffwalk)

(defcustom diffwalk-heatmap-face-function #'diffwalk-heat-face
  "Function returning the face of a heat level.
Called with the level and how many there are, and returns a face - a plist, a
face name, or nil for no heat.  The default warms the frame's own background,
so a theme change is picked up by the next draw; returning a `:foreground'
instead is the quiet version of the same toggle."
  :type 'function
  :group 'diffwalk)

(defcustom diffwalk-take-frame nil
  "Whether opening a tree clears the frame down to the pair.
What the tree drives is the diff beside it, and a layout of four other windows
has nowhere to put that.  The layout is not given back on closing: a window
configuration saved on opening is stale by the time the reading is done, and
restoring it would undo whatever was arranged in the meantime."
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
  (diffwalk--heat
   node
   (if (plist-get node :dir)
       (concat (propertize (plist-get node :name) 'face 'treemacs-directory-face)
               (diffwalk--counts node))
     (concat (propertize (plist-get node :name) 'face 'treemacs-file-face)
             (diffwalk--marker node)
             (diffwalk--counts node)
             (let ((from (plist-get node :from)))
               (and from (concat " " (propertize (concat "<- " from)
                                                 'face 'diffwalk-status))))))))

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

(defvar-local diffwalk--heat nil
  "Hash of churn to heat level over this tree's files, or nil.
The scale is the tree's own, so a level means the same thing on no other.")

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

;;;; How hot a line is

(defun diffwalk--leaf-churns (nodes)
  "Return the churn of every file under NODES, a directory's being its files'."
  (seq-mapcat
   (lambda (node)
     (if (plist-get node :dir)
         (diffwalk--leaf-churns (plist-get node :children))
       (list (diffwalk-churn node))))
   nodes))

(defun diffwalk-heat-scale (items)
  "Return a hash of churn to heat level over the files ITEMS hold.
A file's rank among this tree's files, not its count: one lockfile is 400
lines of many a diff, and on an absolute scale every other file in it is the
same shade of cold.

Directories are not on the scale and are not drawn on it.  A directory's
churn is its whole subtree's, which outruns any one file under it, so every
directory would sit at the top of a scale it shares with files.

A file git could not count is not on it either: it has no churn to rank, and
the coolest step would say it changed least rather than unmeasurably.

The coolest file of a tree is the bottom step and the hottest the top, so the
spread is the same whether a diff holds three files or three hundred.  A tree
whose files all changed as much as each other is all one step: there is no
spread to draw."
  (let* ((levels diffwalk-heatmap-levels)
         (churns (sort (seq-filter (lambda (churn) (> churn 0))
                                   (diffwalk--leaf-churns items))
                       #'<))
         (span (max 1 (1- (length churns))))
         (table (make-hash-table :test 'eql))
         (rank 0))
    (when (> levels 0)
      (dolist (churn churns)
        ;; The first of a value is its rank, so files that changed as much as
        ;; each other are the one colour whatever order they were read in.
        (unless (gethash churn table)
          (puthash churn
                   (1+ (floor (* (1- levels) (/ (float rank) span))))
                   table))
        (setq rank (1+ rank))))
    table))

(defun diffwalk--heat-level (node)
  "Return NODE's heat as a level of `diffwalk-heatmap-levels', or nil."
  (and diffwalk-heatmap
       diffwalk--heat
       (not (plist-get node :dir))
       (gethash (diffwalk-churn node) diffwalk--heat)))

(defun diffwalk--color-rgb (color)
  "Return COLOR as three components of 0.0 to 1.0, or nil for no such colour.
Read off the spec, not `color-name-to-rgb\='s frame: a terminal resolves a
colour through its own map, which answers `#282c34\=' with the nearest of 256 -
and a red heatmap drawn through that comes out blue.  A name the frame alone
knows is still asked of it, where it can answer exactly."
  (let ((values (or (color-values-from-color-spec color)
                    (and (display-graphic-p)
                         (mapcar (lambda (value) (* 65535 value))
                                 (color-name-to-rgb color))))))
    (and values (mapcar (lambda (value) (/ value 65535.0)) values))))

(defun diffwalk--blend (color background fraction)
  "Return COLOR mixed FRACTION of the way into BACKGROUND, as a hex string.
Nil where either is no colour that can be read: a frame that was never told
its background answers `unspecified-bg\=', and there is nothing to mix into."
  (let ((a (diffwalk--color-rgb color))
        (b (diffwalk--color-rgb background)))
    (and a b
         (apply #'color-rgb-to-hex
                (append (cl-mapcar (lambda (x y)
                                     (+ (* x fraction) (* y (- 1 fraction))))
                                   a b)
                        '(2))))))

(defun diffwalk-heat-face (level levels)
  "Return the face of heat LEVEL of LEVELS: this frame's background, warmed.
Computed rather than kept, so the theme it is blended from is the one on
screen."
  (let ((color (diffwalk--blend
                diffwalk-heatmap-color
                (face-attribute 'default :background nil t)
                (* diffwalk-heatmap-intensity (/ (float level) levels)))))
    (and color (list :background color))))

(defun diffwalk--heat (node label)
  "Return LABEL with NODE's heat behind it, or LABEL as it was.
Appended, so whatever the label already draws in a face of its own keeps
drawing it: heat is the background and nothing else."
  (let* ((level (diffwalk--heat-level node))
         (face (and level (funcall diffwalk-heatmap-face-function
                                   level diffwalk-heatmap-levels))))
    (if (not face)
        label
      (let ((heated (copy-sequence label)))
        (add-face-text-property 0 (length heated) face t heated)
        heated))))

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
BUFFER defaults to the current one.  What a caller reads a pane it did not
build by: the revision, the root and the label are all the source's."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer)
         (buffer-local-value 'diffwalk--source buffer))))

(defun diffwalk-pane-buffers (&optional buffer)
  "Return the live buffers tree BUFFER drives: its diff and its preview.
What a caller takes off screen along with the tree itself."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer)
         (seq-filter #'buffer-live-p
                     (list (buffer-local-value 'diffwalk--diff-buffer buffer)
                           (buffer-local-value 'diffwalk--untracked-buffer
                                               buffer))))))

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
An atom so the two are one window for splitting and deletion, which is what
keeps a second pair on the frame from landing between them."
  (or (get-buffer-window buffer)
      (display-buffer-in-atom-window
       buffer
       `((window . ,diff-window)
         (side . ,(if (boundp 'treemacs-position) treemacs-position 'left))
         (window-width . ,(diffwalk--wanted-width))
         (dedicated . t)))))

(defun diffwalk--unatom (window)
  "Take WINDOW and its atom siblings out of their atom.
`delete-window' refuses a member of an atom whose root is the frame's root
window, which one pair alone always is.  Undoing the atom first is what lets
a tree close without taking its diff with it."
  (let ((parent (window-parent window)))
    (when parent
      (set-window-parameter parent 'window-atom nil)
      (dolist (sibling (window-list nil 'nomini))
        (when (eq (window-parent sibling) parent)
          (set-window-parameter sibling 'window-atom nil))))))

;;;; The diff beside it

(defun diffwalk--sibling-window ()
  "Return the window beside the tree in its atom, or nil.
Where the diff belongs when something else is in it: the atom is the pair, so
its other half is the diff's window whatever buffer is showing there now."
  (let* ((window (diffwalk--window))
         (parent (and window (window-parent window))))
    (and parent
         (seq-find (lambda (sibling)
                     (and (not (eq sibling window))
                          (eq (window-parent sibling) parent)))
                   (window-list nil 'nomini)))))

(defun diffwalk--show-buffer (buffer)
  "Make sure BUFFER is on screen beside the tree, and return its window.
Where it already is, else the tree's own half of the pair - which is how the
diff comes back after an untracked file was previewed in its place."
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
With NARROW the window shows nothing but SECTIONS: the diff is narrowed to
the span they cover, which for a directory is its subtree alone.  Expanded
first either way - magit draws a deleted file collapsed, and that is a file
worth reading."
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
`git diff --no-index' against `/dev/null', in `diff-mode' rather than as a
magit section: git holds no version of the file, so it is in no range diff -
but a file a commit forgot to add is the one most worth reading."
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
Narrowed to NODE when this tree narrows, else the whole diff scrolled so
NODE is at the top.  A subtree the diff holds out of order is scrolled to
rather than narrowed: Emacs narrows to one region, and a hole in it would
hide a file worth reading.

With SELECT the diff window is selected, which is RET: the tree hands the
point over and magit's own keys take it from there."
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
A `user-error' is swallowed: a file whose diff cannot be shown must not break
every keystroke in the tree."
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
Measured off the text rather than off the window: `truncate-lines' is on in
the tree, so what it displays is already cut to the width being asked about."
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
  "Fit the tree to the longest line it draws, so no name is cut off.
Half the frame is the cap: the diff beside it is the half being read."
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
`switch-to-buffer' in that window rather than `set-window-buffer', so the file
lands in its history and `C-x left' works as it would have."
  (let ((window (diffwalk--visit-window)))
    (if window
        (with-selected-window window (switch-to-buffer buffer))
      ;; The tree is the only window: there is nothing to reuse yet.
      (setq window (display-buffer buffer)))
    (when window (select-window window))
    buffer))

(defun diffwalk--visit-worktree (node side)
  "Open NODE's file out of the worktree, and select the window it lands in.
What a source that named no `:visit' gets: the new side is a file on disk,
and the old side is nothing a tree alone can open."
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
The source's own `:visit' where it has one - how a caller that knows more
about the two sides than a worktree says so - and the worktree otherwise.
ARG is the prefix argument the key carried, which the source may read: on a
file it means nothing to the tree itself."
  (let ((visit (diffwalk-source-visit diffwalk--source)))
    (if visit
        (funcall visit node side arg)
      (diffwalk--visit-worktree node side))))

(defun diffwalk-visit (&optional arg)
  "Open the file on the tree's line, or fold the directory on it.
A directory expands or collapses, as everywhere in treemacs; ARG is treemacs'
prefix argument for one.  A file opens as the version it belongs to holds it:
the worktree for one the diff changed or added, and for one it deleted
nothing - that version is the diff's to read, which is what RET shows.  On a
file ARG is the source's to read, and means nothing without one."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (cond
     ((null node) nil)
     ((plist-get node :dir) (diffwalk--fold arg))
     (t (diffwalk--visit-node node (diffwalk-node-side node) arg)))))

(defun diffwalk-visit-other (&optional arg)
  "Open the file on the tree's line as the other version holds it.
The old side for a file the diff changed or added, the new side for one it
deleted.  ARG folds a directory, which has no two versions, and on a file is
the source's to read."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (cond
     ((null node) nil)
     ((plist-get node :dir) (diffwalk--fold arg))
     (t (diffwalk--visit-node
         node (diffwalk-other-side (diffwalk-node-side node)) arg)))))

(defun diffwalk-visit-diff (&optional stay)
  "Show the changes of the line at point in this tree's diff.
What following the point does on its own - this is how to ask for it with
`diffwalk-follow' off.  With a prefix argument STAY the diff is shown
but the tree keeps the point."
  (interactive "P")
  (let ((node (diffwalk-node-at-point)))
    (when node
      (setq diffwalk--followed (diffwalk--node-key node))
      (diffwalk-reveal node (not stay)))))

(defun diffwalk-ret (&optional arg)
  "Step into the diff of the file at point, or fold the directory on it.
A file hands the point to the diff window, where magit's keys read it; `o' is
what opens the file itself.  ARG is treemacs' prefix argument."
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
  "Narrow this tree's diff to the line at point, or give the range back.
Off is the default for a buffer the tree borrowed: narrowing a status buffer
hides the headers and the stashes you drive it by."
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
    ;; `c' is treemacs' prefix for creating files and directories, which a
    ;; tree of a diff that has already happened has no use for.
    (define-key map "c" #'diffwalk-toggle-heatmap)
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
It carries no behaviour of its own, and exists so there is one keymap to
rebind, one hook to extend, and one mode for `evil-define-key' to hang an
auxiliary map on - under evil the map is shadowed until something does,
because treemacs' evil state enables motion state, which binds every plain
letter to `undefined'."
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
Turned on in the diff buffer while a tree is open on it, so `j' steps back to
the tree the way `l' stepped into the diff.

Under evil the map is shadowed until `evil-define-key' hangs an auxiliary map
on this mode: magit's state binds every plain letter itself."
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
With no tree on screen the key does what it does in this buffer with no tree
on it: a diff no tree navigates is magit's own."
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
                               ;; Before the labels are drawn, which read it.
                               diffwalk--heat (diffwalk-heat-scale items)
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
With NO-REFRESH the refresh hook is left off, which is what a preview that
magit never drew wants."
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

(defun diffwalk--redraw ()
  "Draw this tree again from the nodes it already holds.
What a toggle wants where `diffwalk-refresh' is a re-read: the same nodes and
the same sections, drawn differently.  The locals are read out first -
`treemacs-initialize' wipes them, and the render puts them back."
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

(defvar diffwalk--retheming nil
  "Whether a redraw of every tree is already queued for a theme change.")

(defun diffwalk--redraw-trees ()
  "Draw every live tree again, shown or not.
An error in one is reported and the rest are still drawn: a theme change must
not leave every other tree in the old theme's colours."
  (setq diffwalk--retheming nil)
  (dolist (buffer (buffer-list))
    (when (diffwalk-pane-p buffer)
      (with-current-buffer buffer
        (with-demoted-errors "diffwalk: %S"
          (diffwalk--redraw))))))

(defun diffwalk--retheme (&optional _theme)
  "Queue a redraw of every tree, the heat being a colour and not a face.
`load-theme' repaints what a label draws in a face of its own.  The heat is
the hex a level blended into a background that has just changed, and nothing
but a draw reads it again.

Queued rather than drawn, because one switch is several of these: Custom
enables the `user\=' theme beside the theme itself, and a switch that disables
the old one first adds another - the first of them arriving before the new
background is in place.  One idle timer is one redraw, of the faces that
settled."
  (when (and diffwalk-heatmap (not diffwalk--retheming))
    (setq diffwalk--retheming t)
    (run-with-idle-timer 0 nil #'diffwalk--redraw-trees)))

;; Global, and the handler no-ops where there is no heat baked into a label and
;; no tree to redraw.
(add-hook 'enable-theme-functions #'diffwalk--retheme)

(defun diffwalk-toggle-heatmap ()
  "Turn the heat behind this tree's files on or off.
The scale is the tree's own and the colour the frame's own, so both are read
again as it is drawn."
  (interactive)
  (setq diffwalk-heatmap (not diffwalk-heatmap))
  (when (diffwalk-pane-p (current-buffer))
    (diffwalk--redraw))
  (message "diffwalk: heatmap %s" (if diffwalk-heatmap "on" "off")))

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
On screen, not merely alive: magit refreshes on every commit and every
staging, and pushing a tree in front of a buffer it was closed on is not a
redraw."
  (let ((pane (diffwalk-pane-of (current-buffer))))
    (when (and pane (get-buffer-window pane t))
      (with-current-buffer pane (diffwalk-refresh)))))

(defun diffwalk--undisplay-window (window)
  "Delete WINDOW, taking its atom apart first so it can be.
`delete-window' refuses a member of an atom whose root is the frame's root
window, which one pair alone always is.  The sole window of a frame cannot be
deleted either, and nothing here is a reason to fail."
  (when (window-live-p window)
    (diffwalk--unatom window)
    (when (eq (window-deletable-p window) t)
      (delete-window window))))

(defun diffwalk-undisplay (pane &optional diff-too)
  "Take tree PANE off screen, keeping everything it holds.
With DIFF-TOO its diff and its untracked preview go as well, which is what a
caller handing the frame over to something else wants.  Nothing is released
and nothing is buried, so the keys that bring the pair back still work."
  (dolist (buffer (cons pane (and diff-too (diffwalk-pane-buffers pane))))
    (dolist (window (get-buffer-window-list buffer nil t))
      (diffwalk--undisplay-window window))))

(defun diffwalk-close (&optional buffer)
  "Close tree BUFFER, or the one at point, and give its window back.
The diff is widened and handed back to magit; a buffer the tree borrowed is
never killed, and the frame is left as it was found."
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
A diff or a revision buffer keeps its files at its root; a status or a stash
buffer under groups, which `diffwalk-buffer-source' reads either way.  A
`diff-mode' buffer holds no sections at all, so its text is washed into a
magit buffer and the tree is drawn of that."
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
tree, and a second diff buffer gets a second tree of its own, beside its own
diff.  In a buffer that holds no diff the key closes a tree instead."
  (interactive)
  (let ((source (diffwalk--source-here)))
    (if source
        (diffwalk-open source (current-buffer))
      (diffwalk--close-here))))

(provide 'diffwalk)
;;; diffwalk.el ends here
