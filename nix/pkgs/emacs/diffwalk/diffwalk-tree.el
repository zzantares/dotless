;;; diffwalk-tree.el --- A tree of the files a diff touches, beside it -*- lexical-binding: t; -*-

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
(require 'seq)
(require 'subr-x)
(require 'diffwalk)

(declare-function magit-section-show "magit-section" (section))
(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function diffwalk-patch-buffer-source "diffwalk-patch" (buffer))
(declare-function treemacs-node-at-point "treemacs-core-utils" ())
(declare-function treemacs-icon-for-dir "treemacs-icons" (path state))
(declare-function treemacs-icon-for-file "treemacs-icons" (path))
(declare-function treemacs-expand-extension-node "treemacs-treelib" (&optional arg))
(declare-function treemacs-collapse-extension-node "treemacs-treelib" (&optional arg))
;; Defined by `diffwalk-tree--definitions', which treemacs' macros can only
;; expand once treemacs itself is loaded.
(declare-function diffwalk-tree--render "diffwalk-tree"
                  (source diff items files narrow))
(defvar treemacs--open-node-states)
(defvar treemacs-position)
(defvar treemacs-width)
(defvar treemacs-space-between-root-nodes)
(defvar magit-refresh-buffer-hook)

;;;; Options

(defgroup diffwalk-tree nil
  "A tree of the files a diff touches, beside it."
  :group 'diffwalk
  :prefix "diffwalk-tree-")

(defcustom diffwalk-tree-follow t
  "Whether the diff follows the point as the tree is walked.
Off, the tree is a list of files and `d' is what shows the diff of one."
  :type 'boolean
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-narrow nil
  "Whether the diff is narrowed to the file or subtree at point.
Off by default, which is what a borrowed buffer wants: a status buffer
narrowed hides the headers and the stashes you drive it by.  `N' turns it on
for one tree."
  :type 'boolean
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-width nil
  "Columns to open a tree at, or nil to follow `treemacs-width'."
  :type '(choice (const :tag "Follow treemacs" nil) integer)
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-width-increment 5
  "Columns `diffwalk-tree-increase-width' resizes a tree by."
  :type 'integer
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-label-function #'diffwalk-tree-label
  "Function returning the text drawn after a node's icon.
Called with the node plist.  Indirect because treemacs node types are global
and declare one label: a consumer adding to a line has nowhere else to say
so."
  :type 'function
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-buffer-name-function #'diffwalk-tree-buffer-name
  "Function returning the name of the tree buffer for a source.
Called with the `diffwalk-source'.  One buffer per diff, so the name has to
say which diff - a single fixed name is what limits a tree to one."
  :type 'function
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-open-hook nil
  "Hook run in the tree buffer once it is drawn and on screen."
  :type 'hook
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-refresh-hook nil
  "Hook run in the tree buffer after it has been re-read."
  :type 'hook
  :group 'diffwalk-tree)

(defcustom diffwalk-tree-close-hook nil
  "Hook run in the tree buffer as it is closed, before its window goes."
  :type 'hook
  :group 'diffwalk-tree)

;;;; Faces

(defface diffwalk-tree-insertions '((t :inherit diff-added))
  "Face of a node's added-line count."
  :group 'diffwalk-tree)

(defface diffwalk-tree-deletions '((t :inherit diff-removed))
  "Face of a node's removed-line count."
  :group 'diffwalk-tree)

(defface diffwalk-tree-status '((t :inherit shadow))
  "Face of a node's status marker, and of what a rename came from."
  :group 'diffwalk-tree)

(defface diffwalk-tree-label '((t :inherit font-lock-constant-face))
  "Face of what the header line says the tree is of."
  :group 'diffwalk-tree)

;;;; What a line says

(defun diffwalk-tree--counts (node)
  "Return NODE's line counts as a string, empty when it has none.
A binary file says so instead: git diffs it without ever saying by how much."
  (let ((added (plist-get node :added))
        (deleted (plist-get node :deleted)))
    (if (plist-get node :binary)
        (propertize " bin" 'face 'diffwalk-tree-status)
      (concat (and added (> added 0)
                   (concat " " (propertize (format "+%d" added)
                                           'face 'diffwalk-tree-insertions)))
              (and deleted (> deleted 0)
                   (concat " " (propertize (format "-%d" deleted)
                                           'face 'diffwalk-tree-deletions)))))))

(defun diffwalk-tree--marker (node)
  "Return NODE's status marker, empty for a plain modification.
`M' is most of any diff, so drawing it on every line says nothing the counts
do not.  Anything else - added, deleted, renamed, untracked - gets a letter."
  (let ((status (plist-get node :status)))
    (if (or (null status) (equal status "M"))
        ""
      (concat " " (propertize (substring status 0 1)
                              'face 'diffwalk-tree-status)))))

(defun diffwalk-tree-label (node)
  "Return the text drawn after NODE's icon."
  (if (plist-get node :dir)
      (concat (propertize (plist-get node :name) 'face 'treemacs-directory-face)
              (diffwalk-tree--counts node))
    (concat (propertize (plist-get node :name) 'face 'treemacs-file-face)
            (diffwalk-tree--marker node)
            (diffwalk-tree--counts node)
            (let ((from (plist-get node :from)))
              (and from (concat " " (propertize (concat "<- " from)
                                                'face 'diffwalk-tree-status)))))))

(defun diffwalk-tree--header (label totals)
  "Return the header line for LABEL and TOTALS."
  (let ((count (nth 0 totals)))
    (concat " " (propertize label 'face 'diffwalk-tree-label)
            (format "  %d file%s" count (if (= count 1) "" "s"))
            (propertize (format " +%d" (nth 1 totals))
                        'face 'diffwalk-tree-insertions)
            (propertize (format " -%d" (nth 2 totals))
                        'face 'diffwalk-tree-deletions))))

(defun diffwalk-tree-buffer-name (source)
  "Return the tree buffer name for SOURCE."
  (format "*diffwalk: %s*" (diffwalk-source-label source)))

;;;; State
;;
;; All of it buffer-local, which is what lets there be more than one tree.  Set
;; from `:and-do', which runs after `treemacs-mode' has wiped the buffer's
;; locals and before the first `:children' call reads them back.

(defvar-local diffwalk-tree--source nil
  "The `diffwalk-source' this tree was drawn from.")

(defvar-local diffwalk-tree--diff-buffer nil
  "The magit buffer this tree navigates.")

(defvar-local diffwalk-tree--items nil
  "The tree's top-level nodes, as `diffwalk-build' returned them.")

(defvar-local diffwalk-tree--files nil
  "The file plists the nodes were built from.")

(defvar-local diffwalk-tree--narrow nil
  "Whether this tree narrows the diff, as opposed to scrolling it.")

(defvar-local diffwalk-tree--followed nil
  "Key of the node the diff was last scrolled to.
So that the several commands a keystroke runs reveal it once, and so that a
command which leaves the point where it was reveals nothing.")

(defvar-local diffwalk-tree--width nil
  "Total width this tree was last given, or nil for the option.")

(defvar-local diffwalk-tree--pane nil
  "In a diff buffer, the tree buffer navigating it.
How a second `diffwalk-tree' finds the tree a buffer already has rather than
drawing a second one.")

;;;; The pair of windows

(defun diffwalk-tree--tree-buffer-p (buffer)
  "Whether BUFFER is a live tree."
  (and (bufferp buffer) (buffer-live-p buffer)
       (buffer-local-value 'diffwalk-tree--source buffer)
       t))

(defun diffwalk-tree--pane-of (buffer)
  "Return the live tree navigating BUFFER, or nil."
  (and (buffer-live-p buffer)
       (let ((pane (buffer-local-value 'diffwalk-tree--pane buffer)))
         (and (diffwalk-tree--tree-buffer-p pane) pane))))

(defun diffwalk-tree--window (&optional buffer)
  "Return the window showing tree BUFFER on this frame, or nil."
  (let ((buffer (or buffer (current-buffer))))
    (and (buffer-live-p buffer) (get-buffer-window buffer))))

(defun diffwalk-tree--diff-window ()
  "Return the window showing this tree's diff, or nil.
Looked up by buffer rather than through the atom: the atom is what keeps the
pair together when windows are split and deleted, not how it is found."
  (and (buffer-live-p diffwalk-tree--diff-buffer)
       (get-buffer-window diffwalk-tree--diff-buffer)))

(defun diffwalk-tree--wanted-width ()
  "Columns to display the tree at: its last resize, or the option."
  (or diffwalk-tree--width
      diffwalk-tree-width
      (if (boundp 'treemacs-width) treemacs-width 40)))

(defun diffwalk-tree--display (buffer diff-window)
  "Show tree BUFFER beside DIFF-WINDOW as one atom, and return its window.
An atom so the two are one window for splitting and deletion, which is what
keeps a second pair on the frame from landing between them."
  (or (get-buffer-window buffer)
      (display-buffer-in-atom-window
       buffer
       `((window . ,diff-window)
         (side . ,(if (boundp 'treemacs-position) treemacs-position 'left))
         (window-width . ,(diffwalk-tree--wanted-width))
         (dedicated . t)))))

(defun diffwalk-tree--unatom (window)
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

(defun diffwalk-tree--show ()
  "Make sure this tree's diff is on screen, and return its window."
  (or (diffwalk-tree--diff-window)
      (and (buffer-live-p diffwalk-tree--diff-buffer)
           (display-buffer diffwalk-tree--diff-buffer))))

(defun diffwalk-tree--scope (sections narrow)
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

(defun diffwalk-tree--widen ()
  "Give this tree's diff its whole range back, if it is narrowed."
  (when (buffer-live-p diffwalk-tree--diff-buffer)
    (with-current-buffer diffwalk-tree--diff-buffer
      (widen))))

(defun diffwalk-tree--node-at-point ()
  "Return the node plist of the tree's current line, or nil."
  (let ((btn (treemacs-node-at-point)))
    (and btn (get-text-property btn :diffwalk-node))))

(defun diffwalk-tree--node-key (node)
  "Return NODE's key: its path, under its group where it has one.
A status buffer holds the same path under Staged and under Unstaged, and
those are two lines pointing at two sections."
  (let ((group (plist-get node :group))
        (path (plist-get node :path)))
    (if group (cons group path) path)))

(defun diffwalk-tree--group-section (node)
  "Return the section NODE's group is under, or nil for an ungrouped tree."
  (let ((group (plist-get node :group)))
    (and group
         (cdr (assoc group (diffwalk-group-sections diffwalk-tree--diff-buffer))))))

(defun diffwalk-tree--sections (node)
  "Return the sections of this tree's diff that NODE covers."
  (let* ((buffer diffwalk-tree--diff-buffer)
         (root (diffwalk-source-root diffwalk-tree--source))
         (parent (diffwalk-tree--group-section node))
         (all (diffwalk-file-sections buffer parent)))
    (cons all (diffwalk-node-sections all node root))))

(defun diffwalk-tree-reveal (node &optional select)
  "Show NODE's changes in this tree's diff, and return its window.
Narrowed to NODE when this tree narrows, else the whole diff scrolled so
NODE is at the top.  A subtree the diff holds out of order is scrolled to
rather than narrowed: Emacs narrows to one region, and a hole in it would
hide a file worth reading.

With SELECT the diff window is selected, which is RET: the tree hands the
point over and magit's own keys take it from there."
  (let* ((both (diffwalk-tree--sections node))
         (all (car both))
         (sections (cdr both))
         (window (diffwalk-tree--show)))
    (cond
     ((and window sections)
      (with-selected-window window
        (diffwalk-tree--scope
         sections
         (and diffwalk-tree--narrow (diffwalk-contiguous-p all sections)))))
     ((null sections)
      (message "%s: not in the diff - `r' re-reads it"
               (or (plist-get node :file) (plist-get node :name)))))
    (when (and window select)
      (select-window window))
    window))

(defun diffwalk-tree--follow ()
  "Reveal the node the point has moved onto, once per node.
A `user-error' is swallowed: a file whose diff cannot be shown must not break
every keystroke in the tree."
  (when diffwalk-tree-follow
    (let* ((node (diffwalk-tree--node-at-point))
           (key (and node (diffwalk-tree--node-key node))))
      (unless (equal key diffwalk-tree--followed)
        (setq diffwalk-tree--followed key)
        (when node
          (ignore-error user-error
            (diffwalk-tree-reveal node)))))))

(defconst diffwalk-tree--hidden-depth -1
  "Depth treemacs gives the invisible node a variadic extension hangs off.")

(defun diffwalk-tree--skip-hidden-parent ()
  "Move the point off the node treemacs hides on the tree's first line.
Treemacs' own motion skips it, evil's does not: `gg' lands on a line drawn as
the first node, where TAB closes the whole tree instead of that node."
  (when (and (= (point) (point-min))
             (eq (get-text-property (point) :depth) diffwalk-tree--hidden-depth)
             (< (line-end-position) (point-max)))
    (forward-line 1)))

(defun diffwalk-tree--post-command ()
  "What the tree does after every command: mind the point, then the diff."
  (diffwalk-tree--skip-hidden-parent)
  (diffwalk-tree--remember-width)
  (diffwalk-tree--follow))

;;;; Width

(defun diffwalk-tree--remember-width ()
  "Record the tree's width, so the next display keeps it."
  (let ((window (diffwalk-tree--window)))
    (when window
      (setq diffwalk-tree--width (window-total-width window)))))

(defun diffwalk-tree--resize (delta)
  "Widen this tree by DELTA columns, or narrow it by -DELTA.
`window-size-fixed' is bound off the way treemacs' own resizing binds it: a
tree leaves it off, a render that has not reached `:and-do' yet has not."
  (let ((window (or (diffwalk-tree--window)
                    (user-error "No diffwalk tree on this frame"))))
    (with-selected-window window
      (let ((window-size-fixed nil))
        (window-resize window delta t)))
    (diffwalk-tree--remember-width)))

(defun diffwalk-tree-increase-width (&optional arg)
  "Widen the tree by `diffwalk-tree-width-increment', ARG times."
  (interactive "p")
  (diffwalk-tree--resize (* (or arg 1) diffwalk-tree-width-increment)))

(defun diffwalk-tree-decrease-width (&optional arg)
  "Narrow the tree by `diffwalk-tree-width-increment', ARG times."
  (interactive "p")
  (diffwalk-tree--resize (- (* (or arg 1) diffwalk-tree-width-increment))))

(defun diffwalk-tree--content-width (window)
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

(defun diffwalk-tree-fit-width ()
  "Fit the tree to the longest line it draws, so no name is cut off.
Half the frame is the cap: the diff beside it is the half being read."
  (interactive)
  (let* ((window (or (diffwalk-tree--window)
                     (user-error "No diffwalk tree on this frame")))
         (chrome (- (window-total-width window) (window-body-width window)))
         (wanted (max window-safe-min-width
                      (min (+ (diffwalk-tree--content-width window) chrome 1)
                           (/ (frame-width (window-frame window)) 2)))))
    (diffwalk-tree--resize (- wanted (window-total-width window)))))

;;;; Visiting

(defun diffwalk-tree--visit-window ()
  "Return the window a file opened from the tree should land in.
Never the tree, which `get-mru-window' passes over as dedicated and as the
selected window, and never a split."
  (or (diffwalk-tree--diff-window)
      (get-mru-window (selected-frame) nil :not-selected)))

(defun diffwalk-tree-visit (&optional arg)
  "Open the file on the tree's line, or fold the directory on it.
A directory expands or collapses, as everywhere in treemacs; ARG is treemacs'
prefix argument for one.  A file opens from the worktree, which every buffer
a tree is drawn for has behind it.  A deleted file has nothing there to open:
that version is the diff's to read, which is what RET shows."
  (interactive "P")
  (let ((node (diffwalk-tree--node-at-point)))
    (cond
     ((null node) nil)
     ((plist-get node :dir)
      (if (memq (get-text-property (treemacs-node-at-point) :state)
                treemacs--open-node-states)
          (treemacs-collapse-extension-node arg)
        (treemacs-expand-extension-node arg)))
     ((equal (plist-get node :status) "D")
      (user-error "%s is deleted - RET reads it in the diff"
                  (plist-get node :file)))
     (t
      (let* ((root (diffwalk-source-root diffwalk-tree--source))
             (file (expand-file-name (plist-get node :file) root))
             (buffer (find-file-noselect file))
             (window (diffwalk-tree--visit-window)))
        (if window
            (with-selected-window window (switch-to-buffer buffer))
          (setq window (display-buffer buffer)))
        (when window (select-window window))
        buffer)))))

(defun diffwalk-tree-visit-diff (&optional stay)
  "Show the changes of the line at point in this tree's diff.
What following the point does on its own - this is how to ask for it with
`diffwalk-tree-follow' off.  With a prefix argument STAY the diff is shown
but the tree keeps the point."
  (interactive "P")
  (let ((node (diffwalk-tree--node-at-point)))
    (when node
      (setq diffwalk-tree--followed (diffwalk-tree--node-key node))
      (diffwalk-tree-reveal node (not stay)))))

(defun diffwalk-tree-ret (&optional arg)
  "Step into the diff of the file at point, or fold the directory on it.
A file hands the point to the diff window, where magit's keys read it; `o' is
what opens the file itself.  ARG is treemacs' prefix argument."
  (interactive "P")
  (let ((node (diffwalk-tree--node-at-point)))
    (if (and node (not (plist-get node :dir)))
        (diffwalk-tree-visit-diff)
      (diffwalk-tree-visit arg))))

;;;; Toggles

(defun diffwalk-tree-toggle-follow ()
  "Turn the diff that follows the point in this tree on or off."
  (interactive)
  (setq diffwalk-tree-follow (not diffwalk-tree-follow)
        diffwalk-tree--followed nil)
  (when diffwalk-tree-follow
    (diffwalk-tree--follow))
  (message "diffwalk-tree: follow %s" (if diffwalk-tree-follow "on" "off")))

(defun diffwalk-tree-toggle-narrow ()
  "Narrow this tree's diff to the line at point, or give the range back.
Off is the default for a buffer the tree borrowed: narrowing a status buffer
hides the headers and the stashes you drive it by."
  (interactive)
  (setq diffwalk-tree--narrow (not diffwalk-tree--narrow)
        diffwalk-tree--followed nil)
  (diffwalk-tree--widen)
  (diffwalk-tree--follow)
  (message "diffwalk-tree: narrow %s" (if diffwalk-tree--narrow "on" "off")))

;;;; Keymaps

(defvar diffwalk-tree-mode-map
  (let ((map (make-sparse-keymap)))
    ;; `d' is `treemacs-delete-file' in `treemacs-mode-map', and dead under
    ;; evil, whose motion state suppresses plain letters.  Shadowing it is
    ;; wanted either way: deleting a file out of a diff tree is no accident to
    ;; invite.
    (define-key map "d" #'diffwalk-tree-visit-diff)
    ;; `o' is treemacs' prefix for opening a node in a split.  Here the other
    ;; window is the diff, so splitting it is the friction the tree removes.
    (define-key map "o" #'diffwalk-tree-visit)
    (define-key map "f" #'diffwalk-tree-toggle-follow)
    ;; `N' rather than `n', which is `treemacs-next-line': the tree is walked
    ;; with it.
    (define-key map "N" #'diffwalk-tree-toggle-narrow)
    ;; `g' and `r' are `treemacs-refresh', which redraws the nodes the tree
    ;; already holds and asks git nothing.  A tree is a snapshot of a diff, so
    ;; its refresh has to re-read it.
    (define-key map "g" #'diffwalk-tree-refresh)
    (define-key map "r" #'diffwalk-tree-refresh)
    ;; `q' is `treemacs-quit', which buries the tree and leaves the diff
    ;; narrowed and claimed.
    (define-key map "q" #'diffwalk-tree-close)
    ;; treemacs' own width keys resize `treemacs-get-local-window', which is
    ;; the file tree, not this one.
    (define-key map ">" #'diffwalk-tree-increase-width)
    (define-key map "<" #'diffwalk-tree-decrease-width)
    (define-key map "w" #'diffwalk-tree-fit-width)
    map)
  "Keymap of a diff tree, on top of `treemacs-mode-map'.")

(define-minor-mode diffwalk-tree-mode
  "Minor mode of a diff tree, for the keys that are only its own.
It carries no behaviour of its own, and exists so there is one keymap to
rebind, one hook to extend, and one mode for `evil-define-key' to hang an
auxiliary map on - under evil the map is shadowed until something does,
because treemacs' evil state enables motion state, which binds every plain
letter to `undefined'."
  :lighter nil
  :keymap diffwalk-tree-mode-map
  :group 'diffwalk-tree
  ;; Evil installs a minor mode's maps when it normalizes a buffer, which it
  ;; does on state changes, not on a mode turning on.
  (when (fboundp 'evil-normalize-keymaps) (evil-normalize-keymaps)))

(defvar diffwalk-tree-diff-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "j" #'diffwalk-tree-back)
    map)
  "Keymap of a diff a tree navigates, for the keys that walk back to it.
`q' is deliberately not here: the diff is the user's own buffer, and `q'
there is magit's.")

(define-minor-mode diffwalk-tree-diff-mode
  "Minor mode of a diff some tree navigates.
Turned on in the diff buffer while a tree is open on it, so `j' steps back to
the tree the way `l' stepped into the diff.

Under evil the map is shadowed until `evil-define-key' hangs an auxiliary map
on this mode: magit's state binds every plain letter itself."
  :lighter nil
  :keymap diffwalk-tree-diff-mode-map
  :group 'diffwalk-tree
  (when (fboundp 'evil-normalize-keymaps) (evil-normalize-keymaps)))

(defun diffwalk-tree--unclaimed-binding (keys)
  "Return what KEYS run in this buffer with no tree claiming it."
  (let ((diffwalk-tree-diff-mode nil))
    (key-binding keys t)))

(defun diffwalk-tree-back ()
  "Select the tree again, from the diff it handed the point to.
With no tree on screen the key does what it does in this buffer with no tree
on it: a diff no tree navigates is magit's own."
  (interactive)
  (let* ((pane (diffwalk-tree--pane-of (current-buffer)))
         (window (and pane (get-buffer-window pane))))
    (if window
        (select-window window)
      (let ((command (diffwalk-tree--unclaimed-binding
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

(defconst diffwalk-tree--definitions
  '(progn
     (treemacs-define-expandable-node-type diffwalk-tree-node
       ;; `treemacs-icon-for-dir' and -for-file, not the theme's own tables:
       ;; these read the icon set treemacs built for this display, so a
       ;; terminal frame gets the text fallbacks instead of nothing.
       :closed-icon (if (plist-get item :dir)
                        (treemacs-icon-for-dir (plist-get item :path) 'closed)
                      (treemacs-icon-for-file (plist-get item :path)))
       :open-icon (if (plist-get item :dir)
                      (treemacs-icon-for-dir (plist-get item :path) 'open)
                    (treemacs-icon-for-file (plist-get item :path)))
       :label (funcall diffwalk-tree-label-function item)
       :key (diffwalk-tree--node-key item)
       :more-properties (if (plist-get item :dir)
                            (list :diffwalk-node item)
                          (list :diffwalk-node item :leaf t))
       :children (plist-get item :children)
       :child-type 'diffwalk-tree-node
       :ret-action #'diffwalk-tree-ret)

     (treemacs-define-variadic-entry-node-type diffwalk-tree-root
       :key 'diffwalk-tree-root
       :children diffwalk-tree--items
       :child-type 'diffwalk-tree-node)

     (defun diffwalk-tree--render (source diff items files narrow)
       "Draw ITEMS in the current buffer as the tree of SOURCE's DIFF.
FILES is what the header's totals are counted over, NARROW whether this tree
narrows the diff it navigates."
       (treemacs-initialize diffwalk-tree-root
         :with-expand-depth 'all
         :and-do (progn
                   (setq-local diffwalk-tree--source source
                               diffwalk-tree--diff-buffer diff
                               diffwalk-tree--items items
                               diffwalk-tree--files files
                               diffwalk-tree--narrow narrow
                               diffwalk-tree--followed nil
                               treemacs-space-between-root-nodes nil
                               ;; `treemacs-mode' locks its buffers at
                               ;; `treemacs-width'.  A diff tree is read by the
                               ;; length of its names, so it is resized.
                               window-size-fixed nil
                               header-line-format
                               (diffwalk-tree--header
                                (diffwalk-source-label source)
                                (diffwalk-totals files)))
                   ;; Buffer-local, and re-added on every render: the locals
                   ;; and the hooks both go when `treemacs-mode' restarts.
                   (add-hook 'post-command-hook
                             #'diffwalk-tree--post-command nil t)
                   (add-hook 'window-configuration-change-hook
                             #'diffwalk-tree--remember-width nil t)
                   (diffwalk-tree-mode 1)))))
  "The treemacs definitions, held as data until treemacs is loaded.
They are macro calls, so a build without treemacs in scope could not compile
them - and putting treemacs in scope would shadow the copy the user's Emacs
installs.  Everything they call is compiled; only this declaration is read.")

(defvar diffwalk-tree--defined nil
  "Whether `diffwalk-tree--definitions' has been evaluated.")

(defun diffwalk-tree--define ()
  "Load treemacs and evaluate the node-type definitions, once.
`treemacs-treelib' by name: it holds the extension macros and nothing in
treemacs proper pulls it in."
  (unless diffwalk-tree--defined
    (require 'treemacs)
    (require 'treemacs-treelib)
    (eval diffwalk-tree--definitions t)
    (setq diffwalk-tree--defined t)))

;;;; Opening, refreshing and closing

(defun diffwalk-tree--claim (diff pane)
  "Point DIFF at its tree PANE, and give it the keys that walk back."
  (when (buffer-live-p diff)
    (with-current-buffer diff
      (setq-local diffwalk-tree--pane pane)
      (diffwalk-tree-diff-mode 1)
      ;; magit replaces every section object when it refreshes, and the tree
      ;; holds them: a status buffer refreshes on every stage.
      (add-hook 'magit-refresh-buffer-hook #'diffwalk-tree-refresh-for-diff nil t))))

(defun diffwalk-tree--release (diff)
  "Take DIFF back off its tree: no pane, no keys, no refresh hook."
  (when (buffer-live-p diff)
    (with-current-buffer diff
      (remove-hook 'magit-refresh-buffer-hook #'diffwalk-tree-refresh-for-diff t)
      (diffwalk-tree-diff-mode -1)
      (setq-local diffwalk-tree--pane nil))))

(defun diffwalk-tree--open (source diff)
  "Draw the tree of SOURCE beside DIFF, select it, and return its buffer.
A tree already drawn for DIFF is re-read rather than doubled."
  (diffwalk-tree--define)
  (let* ((existing (diffwalk-tree--pane-of diff))
         (files (diffwalk-source-files source))
         (items (diffwalk-build files (diffwalk-source-root source)))
         (narrow (if existing
                     (buffer-local-value 'diffwalk-tree--narrow existing)
                   (and (diffwalk-source-own source) diffwalk-tree-narrow)))
         ;; Where the tree was, so a re-read does not send the point back to
         ;; the top of a diff being walked line by line.
         (line (and existing
                    (with-current-buffer existing (line-number-at-pos))))
         (buffer (or existing
                     (get-buffer-create
                      (funcall diffwalk-tree-buffer-name-function source))))
         (diff-window (or (get-buffer-window diff)
                          (display-buffer diff))))
    (with-current-buffer buffer
      (diffwalk-tree--render source diff items files narrow))
    (diffwalk-tree--claim diff buffer)
    (let ((window (diffwalk-tree--display buffer diff-window)))
      (when window
        (select-window window)
        (when line
          (goto-char (point-min))
          (forward-line (1- line)))
        (diffwalk-tree--skip-hidden-parent)
        ;; Explicitly rather than waiting for the hook, which a re-read driven
        ;; by magit does not reach.
        (diffwalk-tree--follow)
        (run-hooks (if existing
                       'diffwalk-tree-refresh-hook
                     'diffwalk-tree-open-hook))))
    buffer))

(defun diffwalk-tree-refresh ()
  "Re-read this tree from the diff it navigates.
A tree is a snapshot, so it goes stale exactly when the diff does - and magit
hands out new section objects on every refresh."
  (interactive)
  (let ((source diffwalk-tree--source)
        (diff diffwalk-tree--diff-buffer))
    (if (and source (buffer-live-p diff))
        (save-selected-window (diffwalk-tree--open source diff))
      (user-error "This tree has no diff left to read"))))

(defun diffwalk-tree-refresh-for-diff ()
  "Re-read the tree of the diff buffer this runs in, if it is on screen.
On screen, not merely alive: magit refreshes on every commit and every
staging, and pushing a tree in front of a buffer it was closed on is not a
redraw."
  (let ((pane (diffwalk-tree--pane-of (current-buffer))))
    (when (and pane (get-buffer-window pane t))
      (with-current-buffer pane (diffwalk-tree-refresh)))))

(defun diffwalk-tree-close (&optional buffer)
  "Close tree BUFFER, or the one at point, and give its window back.
The diff is widened and handed back to magit; a buffer the tree borrowed is
never killed, and the frame is left as it was found."
  (interactive)
  (let* ((buffer (or buffer
                     (and (diffwalk-tree--tree-buffer-p (current-buffer))
                          (current-buffer))
                     (diffwalk-tree--pane-of (current-buffer))
                     (user-error "No diffwalk tree here")))
         (diff (buffer-local-value 'diffwalk-tree--diff-buffer buffer)))
    (with-current-buffer buffer
      (run-hooks 'diffwalk-tree-close-hook)
      (diffwalk-tree--widen))
    (diffwalk-tree--release diff)
    (let ((window (get-buffer-window buffer)))
      (when (window-live-p window)
        ;; Out of the atom first: `delete-window' refuses a member whose atom
        ;; root is the frame's root window, which one pair alone always is.
        (diffwalk-tree--unatom window)
        (when (eq (window-deletable-p window) t)
          (delete-window window))))
    ;; Buried, not killed: the key that opened it opens it again.
    (bury-buffer buffer)))

;;;; The command

(defun diffwalk-tree-source-at-point ()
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

(defun diffwalk-tree--close-here ()
  "Close the tree of the buffer at point, else the frame's most recent one."
  (let ((pane (or (diffwalk-tree--pane-of (current-buffer))
                  (seq-some (lambda (window)
                              (let ((buffer (window-buffer window)))
                                (and (diffwalk-tree--tree-buffer-p buffer)
                                     buffer)))
                            (window-list nil 'nomini)))))
    (if pane
        (diffwalk-tree-close pane)
      (user-error "No diff here, and no diffwalk tree to close"))))

;;;###autoload
(defun diffwalk-tree ()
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
  (let ((source (diffwalk-tree-source-at-point)))
    (if source
        (diffwalk-tree--open source (current-buffer))
      (diffwalk-tree--close-here))))

(provide 'diffwalk-tree)
;;; diffwalk-tree.el ends here
