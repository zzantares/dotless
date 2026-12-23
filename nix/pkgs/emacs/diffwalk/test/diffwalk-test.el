;;; diffwalk-test.el --- Tests for diffwalk -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic ERT suite: no treemacs and no magit.  Drawing is treemacs' and is
;; stubbed; what is asserted here is the state, the windows and the labels - and
;; the windows are real, because batch Emacs has a frame to split.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'diffwalk-core)
(require 'diffwalk)

;;;; Stub helper

(defun diffwalk-test--call-with-stubs (stubs thunk)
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

(defmacro diffwalk-test--with-stubs (bindings &rest body)
  "Evaluate BODY with BINDINGS, a list of (SYMBOL FUNCTION), installed."
  (declare (indent 1) (debug ((&rest (symbolp form)) body)))
  `(diffwalk-test--call-with-stubs
    (list ,@(mapcar (lambda (b) `(cons ',(car b) ,(cadr b))) bindings))
    (lambda () ,@body)))

(defun diffwalk-test--source (&rest overrides)
  "Return a source with OVERRIDES over answers that are good enough."
  (apply #'diffwalk-make-source
         (append overrides
                 (list :entries (lambda () (list (list :file "a.el" :added 1)))
                       :diff (lambda () (current-buffer))
                       :label "HEAD"
                       :root "/tmp/wt"))))

;;;; What a line says

(ert-deftest diffwalk-test-label-omits-the-marker-of-a-modification ()
  "`M' is most of any diff; the counts already say the file changed."
  (should (equal (substring-no-properties
                  (diffwalk-label
                   '(:name "a.el" :status "M" :added 3 :deleted 1)))
                 "a.el +3 -1")))

(ert-deftest diffwalk-test-label-marks-anything-else ()
  "Added, deleted, untracked: one letter, git's own."
  (should (equal (substring-no-properties
                  (diffwalk-label
                   '(:name "a.el" :status "A" :added 9 :deleted 0)))
                 "a.el A +9"))
  (should (equal (substring-no-properties
                  (diffwalk-label '(:name "new.el" :status "?")))
                 "new.el ?")))

(ert-deftest diffwalk-test-label-names-where-a-rename-came-from ()
  "The marker says it moved; only the old path says what it was."
  (should (equal (substring-no-properties
                  (diffwalk-label
                   '(:name "new.el" :status "R100" :from "src/old.el"
                     :added 1 :deleted 1)))
                 "new.el R +1 -1 <- src/old.el")))

(ert-deftest diffwalk-test-label-says-bin-instead-of-counting ()
  "git will not count a binary file, so neither does the tree."
  (should (equal (substring-no-properties
                  (diffwalk-label '(:name "logo.png" :status "M" :binary t)))
                 "logo.png bin")))

(ert-deftest diffwalk-test-label-of-a-directory-counts-its-subtree ()
  "What a folded directory is hiding, so a collapsed tree still says it."
  (should (equal (substring-no-properties
                  (diffwalk-label '(:name "src" :dir t :added 8 :deleted 44)))
                 "src +8 -44")))

(ert-deftest diffwalk-test-header-names-the-source-and-the-totals ()
  "What the tree is of, said once, where it cannot scroll away."
  (should (equal (substring-no-properties
                  (diffwalk--header "a..b" '(2 5 1)))
                 " a..b  2 files +5 -1")))

(ert-deftest diffwalk-test-header-says-file-for-one-file ()
  "One file, not one files."
  (should (string-match-p
           "1 file " (substring-no-properties
                      (diffwalk--header "HEAD" '(1 1 0))))))

(ert-deftest diffwalk-test-buffer-name-says-which-diff ()
  "One fixed name is what limits a tree to one."
  (should (equal (diffwalk-buffer-name
                  (diffwalk-test--source :label "a..b"))
                 "*diffwalk: a..b*")))

;;;; How hot a line is

(defun diffwalk-test--leaves (&rest churns)
  "Return a file node per one of CHURNS, as a tree of one level."
  (mapcar (lambda (churn) (list :name (format "f%d.el" churn) :added churn))
          churns))

(defun diffwalk-test--levels (scale &rest churns)
  "Return the level SCALE gives each of CHURNS."
  (mapcar (lambda (churn) (gethash churn scale)) churns))

(ert-deftest diffwalk-test-heat-spreads-the-coolest-to-the-hottest ()
  "The ends of the scale are the ends of the tree, not of some absolute."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-test--levels
                    (diffwalk-heat-scale (diffwalk-test--leaves 1 50 99))
                    1 50 99)
                   '(1 3 5)))))

(ert-deftest diffwalk-test-heat-is-a-rank-not-a-count ()
  "One lockfile must not leave every other file the same shade of cold."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-test--levels
                    (diffwalk-heat-scale
                     (diffwalk-test--leaves 1 2 3 4 400))
                    1 2 3 4 400)
                   '(1 2 3 4 5)))))

(ert-deftest diffwalk-test-heat-gives-equal-files-equal-heat ()
  "Two files that changed as much are one colour, in any order."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heat-scale (diffwalk-test--leaves 7 1 7 90))))
    (should (equal (diffwalk-test--levels scale 1 7 7 90) '(1 2 2 5)))))

(ert-deftest diffwalk-test-heat-of-one-spread-is-one-step ()
  "Files that all changed as much as each other have no spread to draw."
  (let ((diffwalk-heatmap-levels 5))
    (should (equal (diffwalk-test--levels
                    (diffwalk-heat-scale (diffwalk-test--leaves 3 3 3)) 3)
                   '(1)))))

(ert-deftest diffwalk-test-heat-leaves-the-directories-off-the-scale ()
  "A directory's churn is its subtree's, and outruns every file under it."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heat-scale
                 (list (list :name "src" :dir t :added 100
                             :children (diffwalk-test--leaves 1 99))))))
    (should (equal (diffwalk-test--levels scale 1 99 100) '(1 5 nil)))))

(ert-deftest diffwalk-test-heat-leaves-an-uncounted-file-off-it ()
  "A binary has no churn to rank, and is not the file that changed least."
  (let* ((diffwalk-heatmap-levels 5)
         (scale (diffwalk-heat-scale
                 (list (list :name "logo.png" :binary t)
                       (list :name "new.el" :status "?")
                       (list :name "a.el" :added 4)))))
    (should (equal (diffwalk-test--levels scale 0 4) '(nil 1)))))

(ert-deftest diffwalk-test-heat-level-is-nothing-with-the-heatmap-off ()
  "The scale is built either way; what the option gates is drawing it."
  (let ((diffwalk--heat (diffwalk-heat-scale (diffwalk-test--leaves 1 9))))
    (should (null (let ((diffwalk-heatmap nil))
                    (diffwalk--heat-level '(:name "f9.el" :added 9)))))
    (should (let ((diffwalk-heatmap t))
              (diffwalk--heat-level '(:name "f9.el" :added 9))))))

(ert-deftest diffwalk-test-blend-mixes-into-the-background ()
  "Half way from white to black is the grey in between."
  (should (equal (diffwalk--blend "#ffffff" "#000000" 0.5) "#7f7f7f")))

(ert-deftest diffwalk-test-blend-reads-the-colour-off-the-spec ()
  "Through `color-name-to-rgb' a terminal answers `#282c34' with pure blue,
and every step of a red heatmap came out purple."
  (let ((blended (diffwalk--blend "#ff4d3d" "#282c34" 0.4)))
    (should (equal blended "#7e3937"))
    (should (> (string-to-number (substring blended 1 3) 16)
               (string-to-number (substring blended 5 7) 16)))))

(ert-deftest diffwalk-test-blend-has-nothing-to-mix-into-on-a-tty ()
  "A frame never told its background answers `unspecified-bg'."
  (should (null (diffwalk--blend "#ff4d3d" "unspecified-bg" 0.4)))
  (should (null (diffwalk-heat-face 5 5))))

(ert-deftest diffwalk-test-label-carries-the-heat-behind-it ()
  "Behind, so the counts keep the faces that say which is which."
  (let* ((diffwalk-heatmap t)
         (diffwalk--heat (diffwalk-heat-scale (diffwalk-test--leaves 3)))
         (diffwalk-heatmap-face-function
          (lambda (_level _levels) '(:background "#112233")))
         (label (diffwalk-label '(:name "a.el" :status "M" :added 3))))
    (should (equal (substring-no-properties label) "a.el +3"))
    (should (equal (get-text-property 0 'face label)
                   '(treemacs-file-face (:background "#112233"))))
    (should (equal (get-text-property (1- (length label)) 'face label)
                   '(diffwalk-insertions (:background "#112233"))))))

(ert-deftest diffwalk-test-label-of-a-directory-carries-none ()
  "Directories are off the scale, so there is no level to draw."
  (let* ((diffwalk-heatmap t)
         (diffwalk--heat (diffwalk-heat-scale (diffwalk-test--leaves 3)))
         (diffwalk-heatmap-face-function
          (lambda (_level _levels) '(:background "#112233")))
         (label (diffwalk-label '(:name "src" :dir t :added 3))))
    (should (equal (get-text-property 0 'face label)
                   'treemacs-directory-face))))

(ert-deftest diffwalk-test-label-takes-the-face-it-is-given ()
  "The quiet version of the same toggle, and no fork to get it."
  (let* ((diffwalk-heatmap t)
         (diffwalk--heat (diffwalk-heat-scale (diffwalk-test--leaves 3)))
         (diffwalk-heatmap-face-function
          (lambda (level _levels) (list :foreground (format "#00000%d" level))))
         (label (diffwalk-label '(:name "a.el" :status "M" :added 3))))
    (should (equal (get-text-property 0 'face label)
                   '(treemacs-file-face (:foreground "#000001"))))))

(ert-deftest diffwalk-test-toggle-heatmap-outside-a-tree-draws-nothing ()
  "The option is global, so `M-x' on it anywhere is the option and no draw."
  (let ((diffwalk-heatmap nil))
    (with-temp-buffer
      (diffwalk-toggle-heatmap)
      (should diffwalk-heatmap))))

;;;; Node keys

(ert-deftest diffwalk-test-node-key-is-the-path-without-a-group ()
  "A diff buffer holds each path once."
  (should (equal (diffwalk--node-key '(:path "/tmp/wt/a.el"))
                 "/tmp/wt/a.el")))

(ert-deftest diffwalk-test-node-key-carries-the-group ()
  "The same path staged and unstaged is two lines, not one key."
  (should-not (equal (diffwalk--node-key
                      '(:path "/tmp/wt/a.el" :group "Staged"))
                     (diffwalk--node-key
                      '(:path "/tmp/wt/a.el" :group "Unstaged")))))

;;;; Claiming the diff

(defmacro diffwalk-test--with-buffers (&rest body)
  "Run BODY with `diff' and `pane' bound to fresh buffers."
  (declare (indent 0))
  `(let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
         (pane (generate-new-buffer " *diffwalk-test-pane*")))
     (unwind-protect
         (progn
           (with-current-buffer pane
             (setq-local diffwalk--source (diffwalk-test--source)
                         diffwalk--diff-buffer diff))
           ,@body)
       (kill-buffer diff)
       (kill-buffer pane))))

(ert-deftest diffwalk-test-claim-points-the-diff-at-its-tree ()
  "How a second call finds the tree a buffer already has."
  (diffwalk-test--with-buffers
    (diffwalk--claim diff pane)
    (should (eq (diffwalk-pane-of diff) pane))
    (should (buffer-local-value 'diffwalk-diff-mode diff))))

(ert-deftest diffwalk-test-release-hands-the-diff-back ()
  "No pane, no keys: a diff no tree navigates is magit's own."
  (diffwalk-test--with-buffers
    (diffwalk--claim diff pane)
    (diffwalk--release diff)
    (should-not (diffwalk-pane-of diff))
    (should-not (buffer-local-value 'diffwalk-diff-mode diff))))

(ert-deftest diffwalk-test-a-dead-pane-is-not-one ()
  "A killed tree leaves the pointer behind; it is not a tree."
  (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
        (pane (generate-new-buffer " *diffwalk-test-pane*")))
    (unwind-protect
        (progn
          (with-current-buffer pane
            (setq-local diffwalk--source (diffwalk-test--source)))
          (diffwalk--claim diff pane)
          (kill-buffer pane)
          (should-not (diffwalk-pane-of diff)))
      (kill-buffer diff))))

(ert-deftest diffwalk-test-claim-watches-for-magits-refresh ()
  "magit hands out new section objects on every refresh, and a tree holds
them."
  (diffwalk-test--with-buffers
    (diffwalk--claim diff pane)
    (should (memq #'diffwalk-refresh-for-diff
                  (buffer-local-value 'magit-refresh-buffer-hook diff)))
    (diffwalk--release diff)
    (should-not (memq #'diffwalk-refresh-for-diff
                      (buffer-local-value 'magit-refresh-buffer-hook diff)))))

;;;; Scoping the diff

(defun diffwalk-test--section (start end)
  "Return a stand-in for a magit section spanning START to END."
  (list :start start :end end))

(defun diffwalk-test--oref-stub ()
  "Return a `diffwalk--oref' stub reading the plists above."
  (lambda (object slot)
    (plist-get object (intern (concat ":" (symbol-name slot))))))

(defmacro diffwalk-test--scoping (narrow &rest body)
  "Scope a 300-character buffer to one section with NARROW, then run BODY.
On screen, because `recenter' refuses a buffer its window does not display."
  (declare (indent 1))
  `(diffwalk-test--with-frame
     (let ((buffer (generate-new-buffer " *diffwalk-test-scope*")))
       (unwind-protect
           (progn
             (with-current-buffer buffer (insert (make-string 300 ?x)))
             (set-window-buffer (selected-window) buffer)
             (with-current-buffer buffer
               (diffwalk-test--with-stubs
                   ((diffwalk--oref (diffwalk-test--oref-stub))
                    (magit-section-show #'ignore))
                 (diffwalk--scope
                  (list (diffwalk-test--section 100 200)) ,narrow))
               ,@body))
         (kill-buffer buffer)))))

(ert-deftest diffwalk-test-scope-narrows-to-the-sections ()
  "Narrowed, the window shows the span those sections cover and no more."
  (diffwalk-test--scoping t
    (should (equal (list (point-min) (point-max)) '(100 200)))))

(ert-deftest diffwalk-test-scope-only-scrolls-when-not-narrowing ()
  "The whole diff stays, with the section at the top of the window."
  (diffwalk-test--scoping nil
    (should (equal (list (point-min) (point-max)) '(1 301)))
    (should (equal (point) 100))))

(ert-deftest diffwalk-test-reveal-reads-narrow-off-the-tree-not-the-diff ()
  "`with-selected-window' makes the diff current, where the tree's own local
reads as the global default - so the flag is settled before the window is."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (with-current-buffer diff (insert (make-string 300 ?x)))
      (set-window-buffer (selected-window) diff)
      (with-current-buffer pane
        (setq-local diffwalk--narrow t)
        (diffwalk-test--with-stubs
            ((diffwalk--oref (diffwalk-test--oref-stub))
             (magit-section-show #'ignore)
             (diffwalk--sections
              (lambda (_node)
                (let ((section (diffwalk-test--section 100 200)))
                  (cons (list section) (list section))))))
          ;; The default stays nil, which is what the diff reads.
          (should-not (default-value 'diffwalk--narrow))
          (diffwalk-reveal '(:file "a.el" :status "M"))))
      (with-current-buffer diff
        (should (equal (list (point-min) (point-max)) '(100 200)))))))

(ert-deftest diffwalk-test-widen-gives-the-diff-its-range-back ()
  "What closing a tree owes the buffer it borrowed."
  (diffwalk-test--with-buffers
    (with-current-buffer diff
      (insert (make-string 300 ?x))
      (narrow-to-region 100 200))
    (with-current-buffer pane (diffwalk--widen))
    (with-current-buffer diff
      (should (equal (list (point-min) (point-max)) '(1 301))))))

;;;; The pair of windows

(defmacro diffwalk-test--with-frame (&rest body)
  "Run BODY with the frame's layout put back afterwards."
  (declare (indent 0))
  `(let ((config (current-window-configuration)))
     (unwind-protect (progn ,@body)
       (set-window-configuration config))))

(ert-deftest diffwalk-test-display-puts-the-tree-beside-its-diff ()
  "And makes the two one atom, so a second pair cannot land between them."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (let ((window (diffwalk--display pane (get-buffer-window diff))))
        (should (window-live-p window))
        (should (eq (window-buffer window) pane))
        (should (window-parameter window 'window-atom))))))

(ert-deftest diffwalk-test-display-reuses-a-window-it-already-has ()
  "Re-reading a tree is not a second window for it."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (let* ((first (diffwalk--display pane (get-buffer-window diff)))
             (again (diffwalk--display pane (get-buffer-window diff))))
        (should (eq first again))))))

(ert-deftest diffwalk-test-close-takes-the-tree-window-and-no-other ()
  "`delete-window' refuses a member of an atom rooted at the frame's root
window, which one pair alone always is."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (diffwalk--display pane (get-buffer-window diff))
      (diffwalk--claim diff pane)
      (diffwalk-close pane)
      (should-not (get-buffer-window pane))
      (should (get-buffer-window diff)))))

(ert-deftest diffwalk-test-close-releases-the-diff ()
  "Widened, unclaimed, and still alive: it was never the tree's to kill."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (with-current-buffer diff
        (insert (make-string 300 ?x))
        (narrow-to-region 100 200))
      (set-window-buffer (selected-window) diff)
      (diffwalk--display pane (get-buffer-window diff))
      (diffwalk--claim diff pane)
      (diffwalk-close pane)
      (should (buffer-live-p diff))
      (should-not (diffwalk-pane-of diff))
      (with-current-buffer diff
        (should (equal (list (point-min) (point-max)) '(1 301)))))))

(ert-deftest diffwalk-test-close-runs-its-hook-in-the-tree ()
  "Where a consumer undoes whatever it did when the tree opened."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (let (where)
        (let ((diffwalk-close-hook
               (list (lambda () (setq where (current-buffer))))))
          (set-window-buffer (selected-window) diff)
          (diffwalk--display pane (get-buffer-window diff))
          (diffwalk--claim diff pane)
          (diffwalk-close pane))
        (should (eq where pane))))))

(ert-deftest diffwalk-test-close-refuses-where-there-is-no-tree ()
  "The key says so rather than closing something else."
  (with-temp-buffer
    (should-error (diffwalk-close) :type 'user-error)))

;;;; The command

(ert-deftest diffwalk-test-no-source-outside-a-diff-buffer ()
  "A buffer holding no diff has no files to list."
  (with-temp-buffer
    (fundamental-mode)
    (should-not (diffwalk--source-here))))

(ert-deftest diffwalk-test-the-command-closes-where-there-is-no-diff ()
  "`SPC g T' in an ordinary buffer puts a tree away rather than failing."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (diffwalk--display pane (get-buffer-window diff))
      (diffwalk--claim diff pane)
      (with-temp-buffer
        (fundamental-mode)
        (diffwalk))
      (should-not (get-buffer-window pane)))))

(ert-deftest diffwalk-test-back-falls-back-with-no-tree-on-screen ()
  "A diff no tree navigates is magit's own, and so are its keys."
  (with-temp-buffer
    (insert "one\ntwo\n")
    (goto-char (point-min))
    (let (ran)
      (diffwalk-test--with-stubs
          ((diffwalk--unclaimed-binding
            (lambda (_keys) (lambda () (interactive) (setq ran t)))))
        (diffwalk-back))
      (should ran))))

;;;; Opening

(ert-deftest diffwalk-test-redraw-draws-the-nodes-it-already-holds ()
  "What a toggle wants: the same nodes, the same line, and git asked nothing.
The locals are read out before the render, which is what wipes them."
  (let ((pane (generate-new-buffer " *diffwalk-test-pane*"))
        (diff (generate-new-buffer " *diffwalk-test-diff*"))
        (drawn nil))
    (unwind-protect
        (diffwalk-test--with-stubs
            ((diffwalk--render (lambda (&rest args) (setq drawn args)))
             (diffwalk--skip-hidden-parent #'ignore))
          (with-current-buffer pane
            (let ((source (diffwalk-test--source)))
              (setq-local diffwalk--source source
                          diffwalk--diff-buffer diff
                          diffwalk--items '((:name "a.el" :added 1))
                          diffwalk--files '((:file "a.el" :added 1))
                          diffwalk--narrow t)
              (insert "one\ntwo\nthree\n")
              (goto-char (point-min))
              (forward-line 2)
              (diffwalk--redraw)
              (should (eq (nth 0 drawn) source))
              (should (eq (nth 1 drawn) diff))
              (should (equal (nth 2 drawn) '((:name "a.el" :added 1))))
              (should (equal (nth 3 drawn) '((:file "a.el" :added 1))))
              (should (eq (nth 4 drawn) t))
              (should (= (line-number-at-pos) 3)))))
      (kill-buffer pane)
      (kill-buffer diff))))

(defun diffwalk-test--tree-buffer ()
  "Return a new buffer that passes for a live tree."
  (let ((buffer (generate-new-buffer " *diffwalk-test-tree*")))
    (with-current-buffer buffer
      (setq-local diffwalk--source (diffwalk-test--source)
                  diffwalk--diff-buffer (current-buffer)
                  diffwalk--items '((:name "a.el" :added 1))
                  diffwalk--files '((:file "a.el" :added 1))))
    buffer))

(ert-deftest diffwalk-test-retheme-queues-one-redraw-for-a-switch ()
  "A switch runs the hook several times: Custom enables `user' beside the
theme, and disabling the old one adds another.  One of them is one redraw."
  (let ((diffwalk-heatmap t)
        (diffwalk--retheming nil)
        (queued 0))
    (diffwalk-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk--retheme 'user)
      (diffwalk--retheme 'nordic-night)
      (diffwalk--retheme 'nordic-night)
      (should (= queued 1))
      (should diffwalk--retheming))))

(ert-deftest diffwalk-test-retheme-queues-again-once-it-has-drawn ()
  "The flag is the queue, so it is cleared by the draw it queued."
  (let ((diffwalk-heatmap t)
        (diffwalk--retheming nil)
        (queued 0))
    (diffwalk-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk--retheme 'nordic-night)
      (diffwalk--redraw-trees)
      (should-not diffwalk--retheming)
      (diffwalk--retheme 'doom-solarized-light)
      (should (= queued 2)))))

(ert-deftest diffwalk-test-retheme-draws-nothing-without-the-heatmap ()
  "Every other face a label draws in is repainted by the theme itself."
  (let ((diffwalk-heatmap nil)
        (diffwalk--retheming nil)
        (queued 0))
    (diffwalk-test--with-stubs
        ((run-with-idle-timer (lambda (&rest _) (setq queued (1+ queued)))))
      (diffwalk--retheme 'doom-solarized-light)
      (should (= queued 0))
      (should-not diffwalk--retheming))))

(ert-deftest diffwalk-test-retheme-redraws-every-tree-and-nothing-else ()
  "Shown or not: a tree buried in the background is read again as it is."
  (let ((one (diffwalk-test--tree-buffer))
        (two (diffwalk-test--tree-buffer))
        (plain (generate-new-buffer " *diffwalk-test-plain*"))
        (drawn nil))
    (unwind-protect
        (diffwalk-test--with-stubs
            ((diffwalk--render
              (lambda (&rest _) (push (current-buffer) drawn)))
             (diffwalk--skip-hidden-parent #'ignore))
          (diffwalk--redraw-trees)
          (should (equal (sort (mapcar #'buffer-name drawn) #'string<)
                         (sort (mapcar #'buffer-name (list one two)) #'string<)))
          (should-not (memq plain drawn)))
      (kill-buffer one)
      (kill-buffer two)
      (kill-buffer plain))))

(ert-deftest diffwalk-test-retheme-draws-the-rest-when-one-fails ()
  "A theme change must not leave every other tree in the old colours."
  (let ((one (diffwalk-test--tree-buffer))
        (two (diffwalk-test--tree-buffer))
        (drawn 0))
    (unwind-protect
        (diffwalk-test--with-stubs
            ((diffwalk--render
              (lambda (&rest _)
                (setq drawn (1+ drawn))
                (when (= drawn 1) (error "No window for this one"))))
             (diffwalk--skip-hidden-parent #'ignore))
          (diffwalk--redraw-trees)
          (should (= drawn 2)))
      (kill-buffer one)
      (kill-buffer two))))

(ert-deftest diffwalk-test-retheme-is-on-the-hook-emacs-runs ()
  "`enable-theme-functions' is `custom.el\='s own, run once a theme is on."
  (should (memq #'diffwalk--retheme enable-theme-functions)))

(ert-deftest diffwalk-test-open-reads-the-source-and-claims-the-diff ()
  "Drawing is treemacs'; what is asserted is what the tree was handed."
  (diffwalk-test--with-frame
    (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
          (drawn nil))
      (unwind-protect
          (diffwalk-test--with-stubs
              ((diffwalk--define #'ignore)
               (treemacs-node-at-point #'ignore)
               (diffwalk--render
                (lambda (source d items files narrow)
                  (setq drawn (list source d items files narrow))
                  (setq-local diffwalk--source source
                              diffwalk--diff-buffer d))))
            (set-window-buffer (selected-window) diff)
            (let* ((source (diffwalk-test--source))
                   (pane (diffwalk-open source diff)))
              (unwind-protect
                  (progn
                    (should (eq (nth 1 drawn) diff))
                    (should (equal (mapcar (lambda (f) (plist-get f :file))
                                           (nth 3 drawn))
                                   '("a.el")))
                    ;; borrowed, so it does not narrow what it was handed
                    (should-not (nth 4 drawn))
                    (should (eq (diffwalk-pane-of diff) pane)))
                (kill-buffer pane))))
        (kill-buffer diff)))))

(ert-deftest diffwalk-test-open-narrows-a-diff-it-owns ()
  "A tree that built its own diff may narrow it; a borrowed one may not."
  (diffwalk-test--with-frame
    (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
          (narrow nil))
      (unwind-protect
          (diffwalk-test--with-stubs
              ((diffwalk--define #'ignore)
               (treemacs-node-at-point #'ignore)
               (diffwalk--render
                (lambda (source d _items _files n)
                  (setq narrow n)
                  (setq-local diffwalk--source source
                              diffwalk--diff-buffer d))))
            (set-window-buffer (selected-window) diff)
            (let* ((diffwalk-narrow t)
                   (source (diffwalk-test--source :own t))
                   (pane (diffwalk-open source diff)))
              (unwind-protect (should narrow)
                (kill-buffer pane))))
        (kill-buffer diff)))))

;;;; Visiting

(ert-deftest diffwalk-test-visit-hands-the-node-to-the-source ()
  "A source naming `:visit' is what opens its own files, side and all."
  (let (asked)
    (with-temp-buffer
      (setq-local diffwalk--source
                  (diffwalk-test--source
                   :visit (lambda (node side &optional _arg)
                            (setq asked (cons node side)))))
      (diffwalk-test--with-stubs
          ((diffwalk-node-at-point (lambda () '(:file "a.el" :status "M"))))
        (diffwalk-visit)
        (should (eq (cdr asked) 'new))
        (should (equal (plist-get (car asked) :file) "a.el"))
        (diffwalk-visit-other)
        (should (eq (cdr asked) 'old))))))

(ert-deftest diffwalk-test-visit-other-of-a-deletion-asks-for-the-worktree ()
  "The side a deleted file is not on is the one `O' means."
  (let (asked)
    (with-temp-buffer
      (setq-local diffwalk--source
                  (diffwalk-test--source
                   :visit (lambda (_node side &optional _arg)
                            (setq asked side))))
      (diffwalk-test--with-stubs
          ((diffwalk-node-at-point (lambda () '(:file "a.el" :status "D"))))
        (diffwalk-visit)
        (should (eq asked 'old))
        (diffwalk-visit-other)
        (should (eq asked 'new))))))

(ert-deftest diffwalk-test-visit-without-a-source-visit-reads-the-worktree ()
  "No `:visit' is the ordinary tree: the new side is a file on disk."
  (let* ((root (make-temp-file "diffwalk-visit" t))
         (file (expand-file-name "a.el" root)))
    (unwind-protect
        (progn
          (with-temp-file file (insert ";; a\n"))
          (with-temp-buffer
            (setq-local diffwalk--source
                        (diffwalk-make-source
                         :entries (lambda () nil) :diff (lambda () nil)
                         :label "HEAD" :root root))
            (diffwalk-test--with-stubs
                ((diffwalk-node-at-point
                  (lambda () '(:file "a.el" :status "M")))
                 (diffwalk--visit-window (lambda () nil)))
              (let ((buffer (diffwalk-visit)))
                (unwind-protect
                    (should (equal (buffer-file-name buffer) file))
                  (kill-buffer buffer))))))
      (delete-directory root t))))

(ert-deftest diffwalk-test-visit-without-a-source-visit-refuses-the-old-side ()
  "A tree alone cannot open what git holds: the diff is where that reads."
  (with-temp-buffer
    (setq-local diffwalk--source (diffwalk-test--source))
    (diffwalk-test--with-stubs
        ((diffwalk-node-at-point (lambda () '(:file "a.el" :status "D"))))
      (should-error (diffwalk-visit) :type 'user-error))))

(ert-deftest diffwalk-test-visit-folds-a-directory-either-way ()
  "Both keys fold on a directory, which has no two versions to pick from."
  (let ((folded 0))
    (with-temp-buffer
      (setq-local diffwalk--source (diffwalk-test--source))
      (diffwalk-test--with-stubs
          ((diffwalk-node-at-point (lambda () '(:name "src" :dir t)))
           (diffwalk--fold (lambda (&optional _arg) (cl-incf folded))))
        (diffwalk-visit)
        (diffwalk-visit-other)
        (should (= folded 2))))))

;;;; Taking the frame

(ert-deftest diffwalk-test-take-frame-does-nothing-by-default ()
  "The ordinary tree glues itself beside a diff and leaves the frame alone."
  (with-temp-buffer
    (let ((diffwalk-take-frame nil)
          (split (split-window)))
      (unwind-protect
          (progn (diffwalk--take-frame (selected-window))
                 (should (window-live-p split)))
        (when (window-live-p split) (delete-window split))))))

(ert-deftest diffwalk-test-take-frame-clears-the-frame-when-asked ()
  "A review has nowhere to put a diff beside a tree in four other windows."
  (with-temp-buffer
    (let ((diffwalk-take-frame t)
          (split (split-window)))
      (diffwalk--take-frame (selected-window))
      (should-not (window-live-p split))
      (should (= (length (window-list nil 'nomini)) 1)))))

(ert-deftest diffwalk-test-take-frame-leaves-a-side-window-alone ()
  "Deleting from inside a side window is an error, not a layout."
  (with-temp-buffer
    (let ((diffwalk-take-frame t)
          (split (split-window)))
      (unwind-protect
          (progn
            (set-window-parameter (selected-window) 'window-side 'left)
            (diffwalk--take-frame (selected-window))
            (should (window-live-p split)))
        (set-window-parameter (selected-window) 'window-side nil)
        (when (window-live-p split) (delete-window split))))))

;;;; The untracked file git has no version of

(ert-deftest diffwalk-test-untracked-preview-reads-the-file-as-added-lines ()
  "`git diff --no-index' against /dev/null, in `diff-mode'."
  (with-temp-buffer
    (setq-local diffwalk--source (diffwalk-test--source :label "HEAD"))
    (diffwalk-test--with-stubs
        ((diffwalk-git-output
          (lambda (&rest _) "--- /dev/null\n+++ b/new.el\n+;; new\n")))
      (let ((buffer (diffwalk--untracked-diff "new.el" "/tmp/wt")))
        (unwind-protect
            (with-current-buffer buffer
              (should (derived-mode-p 'diff-mode))
              (should buffer-read-only)
              (should (string-match-p "+;; new" (buffer-string)))
              (should (equal diffwalk--untracked-file "/tmp/wt/new.el")))
          (kill-buffer buffer))))))

(ert-deftest diffwalk-test-untracked-preview-says-so-for-an-empty-file ()
  "An empty file differs from /dev/null in nothing at all."
  (with-temp-buffer
    (setq-local diffwalk--source (diffwalk-test--source))
    (diffwalk-test--with-stubs ((diffwalk-git-output (lambda (&rest _) "")))
      (let ((buffer (diffwalk--untracked-diff "new.el" "/tmp/wt")))
        (unwind-protect
            (should (string-match-p "is empty" (with-current-buffer buffer
                                                 (buffer-string))))
          (kill-buffer buffer))))))

(ert-deftest diffwalk-test-reveal-of-an-untracked-node-previews-it ()
  "git holds no version of it, so there are no sections to scroll to."
  (let (previewed)
    (with-temp-buffer
      (diffwalk-test--with-stubs
          ((diffwalk--reveal-untracked
            (lambda (node &optional _select) (setq previewed node)))
           (diffwalk--reveal-sections
            (lambda (&rest _) (error "should not be called"))))
        (diffwalk-reveal '(:file "new.el" :status "?"))
        (should (equal (plist-get previewed :file) "new.el"))))))

(ert-deftest diffwalk-test-untracked-visit-needs-a-file ()
  "The command is the preview's; anywhere else it has nothing to open."
  (with-temp-buffer
    (should-error (diffwalk-untracked-visit) :type 'user-error)))

;;;; What a pane holds

(ert-deftest diffwalk-test-undisplay-takes-the-atom-apart-first ()
  "`delete-window' refuses an atom member whose root is the frame's root."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (let ((window (display-buffer-in-atom-window
                     pane `((window . ,(selected-window))
                            (side . left)
                            (dedicated . t)))))
        (should (window-live-p window))
        (diffwalk-undisplay pane)
        (should-not (get-buffer-window pane))
        ;; The diff stays: only the tree's window was asked for.
        (should (get-buffer-window diff))))))

(ert-deftest diffwalk-test-undisplay-takes-the-diff-too-when-asked ()
  "What a caller handing the frame over to something else wants."
  (diffwalk-test--with-frame
    (diffwalk-test--with-buffers
      (let ((other (generate-new-buffer " *diffwalk-test-other*")))
        (unwind-protect
            (progn
              (set-window-buffer (selected-window) diff)
              (display-buffer-in-atom-window
               pane `((window . ,(selected-window)) (side . left)
                      (dedicated . t)))
              (set-window-buffer (split-window) other)
              (diffwalk-undisplay pane 'diff-too)
              (should-not (get-buffer-window pane))
              (should-not (get-buffer-window diff))
              ;; And nothing else: the window holding something else stays.
              (should (get-buffer-window other)))
          (kill-buffer other))))))

(ert-deftest diffwalk-test-pane-accessors-read-the-locals ()
  "What a caller reads a pane it did not build by."
  (let ((diff (generate-new-buffer " *diff*")))
    (unwind-protect
        (with-temp-buffer
          (let ((source (diffwalk-test--source)))
            (setq-local diffwalk--source source
                        diffwalk--diff-buffer diff)
            (should (eq (diffwalk-pane-source) source))
            (should (eq (diffwalk-pane-diff-buffer) diff))
            (kill-buffer diff)
            (should-not (diffwalk-pane-diff-buffer))))
      (when (buffer-live-p diff) (kill-buffer diff)))))

(provide 'diffwalk-test)
;;; diffwalk-test.el ends here
