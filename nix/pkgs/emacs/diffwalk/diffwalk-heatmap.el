;;; diffwalk-heatmap.el --- Colour a diff tree by churn -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Julio Cesar

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A warm tint behind a file's name in a `diffwalk' tree, darkest for the file
;; that changed least and brightest for the one that changed most.
;;
;; `diffwalk-heatmap-mode' turns it on; `c' in a tree toggles it per session.
;; Off by default, and where `diffwalk-sort' already puts churn first the order
;; has said it - this is for the other orders, and for a glance.
;;
;; `diffwalk-heatmap-color', `-intensity' and `-levels' are the tint;
;; `diffwalk-heatmap-face-function' replaces how a level is drawn.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'seq)
(require 'subr-x)
(require 'diffwalk)
(require 'diffwalk-core)

;;;; Options

(defgroup diffwalk-heatmap nil
  "Colour a diff tree's files by how much they changed."
  :group 'diffwalk
  :prefix "diffwalk-heatmap-")

(defcustom diffwalk-heatmap nil
  "Whether a tree draws its files on a heat scale.
`c' in a tree toggles it."
  :type 'boolean
  :group 'diffwalk-heatmap)

(defcustom diffwalk-heatmap-levels 5
  "How many steps of heat there are."
  :type 'integer
  :group 'diffwalk-heatmap)

(defcustom diffwalk-heatmap-color "#ff4d3d"
  "Colour the hottest step is blended towards."
  :type 'string
  :group 'diffwalk-heatmap)

(defcustom diffwalk-heatmap-intensity 0.4
  "How far towards `diffwalk-heatmap-color' the hottest step is blended.
0.0 draws nothing, 1.0 draws the colour itself."
  :type 'number
  :group 'diffwalk-heatmap)

(defcustom diffwalk-heatmap-face-function #'diffwalk-heatmap-face
  "Function returning the face of a heat level, given the level and how many.
Return a `:foreground' instead of the default's `:background' for the quiet
version of the same thing."
  :type 'function
  :group 'diffwalk-heatmap)

;;;; The scale

(defvar-local diffwalk-heatmap--scale nil
  "Hash of churn to heat level over this tree's files.
Computed as a label asks for it and dropped with every other local when
`treemacs-mode' restarts, so a redraw rescales.")

(defun diffwalk-heatmap--leaf-churns (nodes)
  "Return the churn of every file under NODES."
  (seq-mapcat
   (lambda (node)
     (if (plist-get node :dir)
         (diffwalk-heatmap--leaf-churns (plist-get node :children))
       (list (diffwalk-churn node))))
   nodes))

(defun diffwalk-heatmap-scale (items)
  "Return a hash of churn to heat level over the files ITEMS hold.
A file's rank among this tree's files, so the coolest is the bottom step and
the hottest the top whether the diff holds three files or three hundred, and
files that changed as much as each other are one step.

Directories and files git could not count are not on the scale: a directory's
churn is its whole subtree's, and an uncounted file has none to rank."
  (let* ((levels diffwalk-heatmap-levels)
         (churns (sort (seq-filter (lambda (churn) (> churn 0))
                                   (diffwalk-heatmap--leaf-churns items))
                       #'<))
         (span (max 1 (1- (length churns))))
         (table (make-hash-table :test 'eql))
         (rank 0))
    (when (> levels 0)
      (dolist (churn churns)
        (unless (gethash churn table)
          (puthash churn
                   (1+ (floor (* (1- levels) (/ (float rank) span))))
                   table))
        (setq rank (1+ rank))))
    table))

(defun diffwalk-heatmap--level (node)
  "Return NODE's heat as a level of `diffwalk-heatmap-levels', or nil."
  (unless (plist-get node :dir)
    (unless diffwalk-heatmap--scale
      (setq diffwalk-heatmap--scale
            (diffwalk-heatmap-scale (diffwalk-pane-items))))
    (gethash (diffwalk-churn node) diffwalk-heatmap--scale)))

;;;; The colour

(defun diffwalk-heatmap--color-rgb (color)
  "Return COLOR as three components of 0.0 to 1.0, or nil for no such colour.
Read off the spec rather than the frame: a terminal answers `#282c34' with
the nearest of its 256, and a red scale drawn through that comes out blue."
  (let ((values (or (color-values-from-color-spec color)
                    (and (display-graphic-p)
                         (mapcar (lambda (value) (* 65535 value))
                                 (color-name-to-rgb color))))))
    (and values (mapcar (lambda (value) (/ value 65535.0)) values))))

(defun diffwalk-heatmap--blend (color background fraction)
  "Return COLOR mixed FRACTION of the way into BACKGROUND, as a hex string.
Nil where either cannot be read - a frame never told its background answers
`unspecified-bg'."
  (let ((a (diffwalk-heatmap--color-rgb color))
        (b (diffwalk-heatmap--color-rgb background)))
    (and a b
         (apply #'color-rgb-to-hex
                (append (cl-mapcar (lambda (x y)
                                     (+ (* x fraction) (* y (- 1 fraction))))
                                   a b)
                        '(2))))))

(defun diffwalk-heatmap-face (level levels)
  "Return the face of heat LEVEL of LEVELS: this frame's background, warmed."
  (let ((color (diffwalk-heatmap--blend
                diffwalk-heatmap-color
                (face-attribute 'default :background nil t)
                (* diffwalk-heatmap-intensity (/ (float level) levels)))))
    (and color (list :background color))))

;;;; Drawing it

(defun diffwalk-heatmap--label (fn node)
  "Return FN's label for NODE with its heat behind it.
`:around' `diffwalk-label'.  Appended, so a label that already draws in a
face of its own keeps drawing it."
  (let ((label (funcall fn node)))
    (if (not diffwalk-heatmap)
        label
      (let* ((level (diffwalk-heatmap--level node))
             (face (and level (funcall diffwalk-heatmap-face-function
                                       level diffwalk-heatmap-levels))))
        (if (not face)
            label
          (let ((heated (copy-sequence label)))
            (add-face-text-property 0 (length heated) face t heated)
            heated))))))

;;;; Redrawing when the theme changes

(defvar diffwalk-heatmap--retheming nil
  "Whether a redraw of every tree is already queued for a theme change.")

(defun diffwalk-heatmap--redraw-trees ()
  "Draw every live tree again, shown or not.
An error in one is reported and the rest are still drawn."
  (setq diffwalk-heatmap--retheming nil)
  (dolist (buffer (buffer-list))
    (when (diffwalk-pane-p buffer)
      (with-current-buffer buffer
        (with-demoted-errors "diffwalk-heatmap: %S"
          (diffwalk-redraw))))))

(defun diffwalk-heatmap--retheme (&optional _theme)
  "Queue a redraw of every tree, the heat being a baked colour.
Queued because one switch is several of these - Custom enables the `user'
theme beside the theme itself - and the first arrives before the new
background is in place."
  (when (and diffwalk-heatmap (not diffwalk-heatmap--retheming))
    (setq diffwalk-heatmap--retheming t)
    (run-with-idle-timer 0 nil #'diffwalk-heatmap--redraw-trees)))

;;;; The command and the mode

;;;###autoload
(defun diffwalk-toggle-heatmap ()
  "Turn the heat behind this tree's files on or off."
  (interactive)
  (setq diffwalk-heatmap (not diffwalk-heatmap))
  (when (diffwalk-pane-p (current-buffer))
    (diffwalk-redraw))
  (message "diffwalk: heatmap %s" (if diffwalk-heatmap "on" "off")))

;;;###autoload
(define-minor-mode diffwalk-heatmap-mode
  "Draw `diffwalk' trees on a heat scale, and bind `c' to toggle it.
Turn `diffwalk-heatmap' on for the scale itself; this only makes it
available."
  :global t
  :lighter nil
  :group 'diffwalk-heatmap
  (if diffwalk-heatmap-mode
      (progn
        (advice-add 'diffwalk-label :around #'diffwalk-heatmap--label)
        (add-hook 'enable-theme-functions #'diffwalk-heatmap--retheme)
        ;; `c' is treemacs' prefix for creating files and directories, which a
        ;; tree of a diff that has already happened has no use for.
        (define-key diffwalk-mode-map "c" #'diffwalk-toggle-heatmap))
    (advice-remove 'diffwalk-label #'diffwalk-heatmap--label)
    (remove-hook 'enable-theme-functions #'diffwalk-heatmap--retheme)
    (define-key diffwalk-mode-map "c" nil)))

(provide 'diffwalk-heatmap)
;;; diffwalk-heatmap.el ends here
