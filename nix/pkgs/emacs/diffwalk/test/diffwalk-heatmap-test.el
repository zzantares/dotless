;;; diffwalk-heatmap-test.el --- Tests for the heat scale -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic: no treemacs and no magit.  The scale is arithmetic over node
;; plists; the colour is read off the spec, so a batch frame answers it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'diffwalk-core)
(require 'diffwalk)
(require 'diffwalk-heatmap)

(defun diffwalk-heatmap-test--call-with-stubs (stubs thunk)
  "Install STUBS, an alist of (SYMBOL . FUNCTION), around THUNK."
  (let ((saved (mapcar (lambda (s)
                         (cons (car s)
                               (and (fboundp (car s)) (symbol-function (car s)))))
                       stubs)))
    (unwind-protect
        (progn (dolist (s stubs) (fset (car s) (cdr s)))
               (funcall thunk))
      (dolist (s saved)
        (if (cdr s) (fset (car s) (cdr s)) (fmakunbound (car s)))))))

(defmacro diffwalk-heatmap-test--with-stubs (bindings &rest body)
  "Evaluate BODY with BINDINGS, a list of (SYMBOL FUNCTION), installed."
  (declare (indent 1) (debug ((&rest (symbolp form)) body)))
  `(diffwalk-heatmap-test--call-with-stubs
    (list ,@(mapcar (lambda (b) `(cons ',(car b) ,(cadr b))) bindings))
    (lambda () ,@body)))

(defun diffwalk-heatmap-test--source ()
  "Return a source with answers that are good enough for a stand-in tree."
  (diffwalk-make-source :entries #'ignore :diff #'ignore
                        :label "HEAD" :root "/tmp/wt"))

(defun diffwalk-heatmap-test--leaves (&rest churns)
  "Return a file node per one of CHURNS, as a tree of one level."
  (mapcar (lambda (churn) (list :name (format "f%d.el" churn) :added churn))
          churns))

(defun diffwalk-heatmap-test--levels (scale &rest churns)
  "Return the level SCALE gives each of CHURNS."
  (mapcar (lambda (churn) (gethash churn scale)) churns))

(ert-deftest diffwalk-heatmap-test-spreads-the-coolest-to-the-hottest ()
  "The ends of the scale are the ends of the tree, not of some absolute."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-heatmap-test--levels
                    (diffwalk-heatmap-scale (diffwalk-heatmap-test--leaves 1 50 99))
                    1 50 99)
                   '(1 3 5)))))

(ert-deftest diffwalk-heatmap-test-is-a-rank-not-a-count ()
  "One lockfile must not leave every other file the same shade of cold."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-heatmap-test--levels
                    (diffwalk-heatmap-scale
                     (diffwalk-heatmap-test--leaves 1 2 3 4 400))
                    1 2 3 4 400)
                   '(1 2 3 4 5)))))

(ert-deftest diffwalk-heatmap-test-gives-equal-files-equal-heat ()
  "Two files that changed as much are one colour, in any order."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heatmap-scale (diffwalk-heatmap-test--leaves 7 1 7 90))))
    (should (equal (diffwalk-heatmap-test--levels scale 1 7 7 90) '(1 2 2 5)))))

(ert-deftest diffwalk-heatmap-test-of-one-spread-is-one-step ()
  "Files that all changed as much as each other have no spread to draw."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-heatmap-test--levels
                    (diffwalk-heatmap-scale (diffwalk-heatmap-test--leaves 3 3 3)) 3)
                   '(1)))))

(ert-deftest diffwalk-heatmap-test-leaves-the-directories-off-the-scale ()
  "A directory's churn is its subtree's, and outruns every file under it."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heatmap-scale
                 (list (list :name "src" :dir t :added 100
                             :children (diffwalk-heatmap-test--leaves 1 99))))))
    (should (equal (diffwalk-heatmap-test--levels scale 1 99 100) '(1 5 nil)))))

(ert-deftest diffwalk-heatmap-test-leaves-an-uncounted-file-off-it ()
  "A binary has no churn to rank, and is not the file that changed least."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heatmap-scale
                 (list (list :name "logo.png" :binary t)
                       (list :name "new.el" :status "?")
                       (list :name "a.el" :added 4)))))
    (should (equal (diffwalk-heatmap-test--levels scale 0 4) '(nil 1)))))

(ert-deftest diffwalk-heatmap-test-level-scales-off-the-tree-it-is-in ()
  "The scale is the tree's own, read off the nodes it drew."
  (with-temp-buffer
    (setq-local diffwalk--items (diffwalk-heatmap-test--leaves 1 9))
    (should (equal (diffwalk-heatmap--level '(:name "f1.el" :added 1)) 1))
    (should (equal (diffwalk-heatmap--level '(:name "f9.el" :added 9)) 5))
    ;; Computed once and kept until the next render wipes the local.
    (should diffwalk-heatmap--scale)))

(ert-deftest diffwalk-heatmap-test-level-of-a-directory-is-nothing ()
  "Directories are off the scale, so there is no level to draw."
  (with-temp-buffer
    (setq-local diffwalk--items (diffwalk-heatmap-test--leaves 3))
    (should (null (diffwalk-heatmap--level '(:name "src" :dir t :added 3))))))

(ert-deftest diffwalk-heatmap-test-blend-mixes-into-the-background ()
  "Half way from white to black is the grey in between."
  (should (equal (diffwalk-heatmap--blend "#ffffff" "#000000" 0.5) "#7f7f7f")))

(ert-deftest diffwalk-heatmap-test-blend-reads-the-colour-off-the-spec ()
  "Through `color-name-to-rgb' a terminal answers `#282c34' with pure blue,
and every step of a red heatmap came out purple."
  (let ((blended (diffwalk-heatmap--blend "#ff4d3d" "#282c34" 0.4)))
    (should (equal blended "#7e3937"))
    (should (> (string-to-number (substring blended 1 3) 16)
               (string-to-number (substring blended 5 7) 16)))))

(ert-deftest diffwalk-heatmap-test-blend-has-nothing-to-mix-into-on-a-tty ()
  "A frame never told its background answers `unspecified-bg'."
  (should (null (diffwalk-heatmap--blend "#ff4d3d" "unspecified-bg" 0.4)))
  (should (null (diffwalk-heatmap-face 5 5))))

(defmacro diffwalk-heatmap-test--labelling (face &rest body)
  "Run BODY in a tree of one file, with the mode on and FACE for every level."
  (declare (indent 1))
  `(unwind-protect
       (progn
         (diffwalk-heatmap-mode 1)
         (with-temp-buffer
           (setq-local diffwalk--items (diffwalk-heatmap-test--leaves 3))
           (let ((diffwalk-heatmap t)
                 (diffwalk-heatmap-face-function ,face))
             ,@body)))
     (diffwalk-heatmap-mode -1)))

(ert-deftest diffwalk-heatmap-test-label-carries-the-heat-behind-it ()
  "Behind, so the counts keep the faces that say which is which."
  (diffwalk-heatmap-test--labelling
      (lambda (_level _levels) '(:background "#112233"))
    (let ((label (diffwalk-label '(:name "a.el" :status "M" :added 3))))
      (should (equal (substring-no-properties label) "a.el +3"))
      (should (equal (get-text-property 0 'face label)
                     '(treemacs-file-face (:background "#112233"))))
      (should (equal (get-text-property (1- (length label)) 'face label)
                     '(diffwalk-insertions (:background "#112233")))))))

(ert-deftest diffwalk-heatmap-test-label-of-a-directory-carries-none ()
  "Directories are off the scale, so there is no level to draw."
  (diffwalk-heatmap-test--labelling
      (lambda (_level _levels) '(:background "#112233"))
    (let ((label (diffwalk-label '(:name "src" :dir t :added 3))))
      (should (equal (get-text-property 0 'face label)
                     'treemacs-directory-face)))))

(ert-deftest diffwalk-heatmap-test-label-takes-the-face-it-is-given ()
  "The quiet version of the same toggle, and no fork to get it."
  (diffwalk-heatmap-test--labelling
      (lambda (level _levels) (list :foreground (format "#00000%d" level)))
    (let ((label (diffwalk-label '(:name "a.el" :status "M" :added 3))))
      (should (equal (get-text-property 0 'face label)
                     '(treemacs-file-face (:foreground "#000001")))))))

(ert-deftest diffwalk-heatmap-test-label-is-plain-with-the-heatmap-off ()
  "The mode makes the heat available; the option is what draws it."
  (diffwalk-heatmap-test--labelling
      (lambda (_level _levels) '(:background "#112233"))
    (let* ((diffwalk-heatmap nil)
           (label (diffwalk-label '(:name "a.el" :status "M" :added 3))))
      (should (equal (get-text-property 0 'face label) 'treemacs-file-face)))))

(ert-deftest diffwalk-heatmap-test-mode-off-leaves-the-label-alone ()
  "No mode, no advice: `diffwalk' draws its own labels and knows no heat."
  (let ((diffwalk-heatmap t))
    (with-temp-buffer
      (setq-local diffwalk--items (diffwalk-heatmap-test--leaves 3))
      (should (equal (get-text-property
                      0 'face (diffwalk-label '(:name "a.el" :added 3)))
                     'treemacs-file-face)))))

(ert-deftest diffwalk-heatmap-test-toggle-outside-a-tree-draws-nothing ()
  "The option is global, so `M-x' on it anywhere is the option and no draw."
  (let ((diffwalk-heatmap nil))
    (with-temp-buffer
      (diffwalk-toggle-heatmap)
      (should diffwalk-heatmap))))

;;;; Redrawing when the theme changes

(defun diffwalk-heatmap-test--tree-buffer ()
  "Return a new buffer that passes for a live tree."
  (let ((buffer (generate-new-buffer " *diffwalk-test-tree*")))
    (with-current-buffer buffer
      (setq-local diffwalk--source (diffwalk-heatmap-test--source)
                  diffwalk--diff-buffer (current-buffer)
                  diffwalk--items '((:name "a.el" :added 1))
                  diffwalk--files '((:file "a.el" :added 1))))
    buffer))

(ert-deftest diffwalk-heatmap-test-retheme-queues-one-redraw-for-a-switch ()
  "A switch runs the hook several times: Custom enables `user' beside the
theme, and disabling the old one adds another.  One of them is one redraw."
  (let ((diffwalk-heatmap t)
        (diffwalk-heatmap--retheming nil)
        (queued 0))
    (diffwalk-heatmap-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk-heatmap--retheme 'user)
      (diffwalk-heatmap--retheme 'nordic-night)
      (diffwalk-heatmap--retheme 'nordic-night)
      (should (= queued 1))
      (should diffwalk-heatmap--retheming))))

(ert-deftest diffwalk-heatmap-test-retheme-queues-again-once-it-has-drawn ()
  "The flag is the queue, so it is cleared by the draw it queued."
  (let ((diffwalk-heatmap t)
        (diffwalk-heatmap--retheming nil)
        (queued 0))
    (diffwalk-heatmap-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk-heatmap--retheme 'nordic-night)
      (diffwalk-heatmap--redraw-trees)
      (should-not diffwalk-heatmap--retheming)
      (diffwalk-heatmap--retheme 'doom-solarized-light)
      (should (= queued 2)))))

(ert-deftest diffwalk-heatmap-test-retheme-draws-nothing-without-the-heatmap ()
  "Every other face a label draws in is repainted by the theme itself."
  (let ((diffwalk-heatmap nil)
        (diffwalk-heatmap--retheming nil)
        (queued 0))
    (diffwalk-heatmap-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk-heatmap--retheme 'doom-solarized-light)
      (should (= queued 0))
      (should-not diffwalk-heatmap--retheming))))

(ert-deftest diffwalk-heatmap-test-retheme-redraws-every-tree-only ()
  "Shown or not: a tree buried in the background is read again as it is."
  (let ((one (diffwalk-heatmap-test--tree-buffer))
        (two (diffwalk-heatmap-test--tree-buffer))
        (plain (generate-new-buffer " *diffwalk-test-plain*"))
        (drawn nil))
    (unwind-protect
        (diffwalk-heatmap-test--with-stubs
            ((diffwalk--render
              (lambda (&rest _) (push (current-buffer) drawn)))
             (diffwalk--skip-hidden-parent #'ignore))
          (diffwalk-heatmap--redraw-trees)
          (should (equal (sort (mapcar #'buffer-name drawn) #'string<)
                         (sort (mapcar #'buffer-name (list one two)) #'string<)))
          (should-not (memq plain drawn)))
      (kill-buffer one)
      (kill-buffer two)
      (kill-buffer plain))))

(ert-deftest diffwalk-heatmap-test-retheme-draws-the-rest-when-one-fails ()
  "A theme change must not leave every other tree in the old colours."
  (let ((one (diffwalk-heatmap-test--tree-buffer))
        (two (diffwalk-heatmap-test--tree-buffer))
        (drawn 0))
    (unwind-protect
        (diffwalk-heatmap-test--with-stubs
            ((diffwalk--render
              (lambda (&rest _)
                (setq drawn (1+ drawn))
                (when (= drawn 1) (error "No window for this one"))))
             (diffwalk--skip-hidden-parent #'ignore))
          (diffwalk-heatmap--redraw-trees)
          (should (= drawn 2)))
      (kill-buffer one)
      (kill-buffer two))))

(ert-deftest diffwalk-heatmap-test-mode-installs-what-it-needs ()
  "The advice, the hook and `c': all of them the mode's, none of them at load."
  (should-not (memq #'diffwalk-heatmap--retheme enable-theme-functions))
  (should-not (advice-member-p #'diffwalk-heatmap--label 'diffwalk-label))
  (unwind-protect
      (progn
        (diffwalk-heatmap-mode 1)
        ;; `enable-theme-functions' is custom.el's own, run once a theme is on.
        (should (memq #'diffwalk-heatmap--retheme enable-theme-functions))
        (should (advice-member-p #'diffwalk-heatmap--label 'diffwalk-label))
        (should (eq (lookup-key diffwalk-mode-map "c")
                    #'diffwalk-toggle-heatmap)))
    (diffwalk-heatmap-mode -1))
  (should-not (memq #'diffwalk-heatmap--retheme enable-theme-functions))
  (should-not (advice-member-p #'diffwalk-heatmap--label 'diffwalk-label))
  (should-not (lookup-key diffwalk-mode-map "c")))

(provide 'diffwalk-heatmap-test)
;;; diffwalk-heatmap-test.el ends here
