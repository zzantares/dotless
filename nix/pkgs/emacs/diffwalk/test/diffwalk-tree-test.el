;;; diffwalk-tree-test.el --- Tests for diffwalk-tree -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic ERT suite: no treemacs and no magit.  Drawing is treemacs' and is
;; stubbed; what is asserted here is the state, the windows and the labels - and
;; the windows are real, because batch Emacs has a frame to split.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'diffwalk)
(require 'diffwalk-tree)

;;;; Stub helper

(defun diffwalk-tree-test--call-with-stubs (stubs thunk)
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

(defmacro diffwalk-tree-test--with-stubs (bindings &rest body)
  "Evaluate BODY with BINDINGS, a list of (SYMBOL FUNCTION), installed."
  (declare (indent 1) (debug ((&rest (symbolp form)) body)))
  `(diffwalk-tree-test--call-with-stubs
    (list ,@(mapcar (lambda (b) `(cons ',(car b) ,(cadr b))) bindings))
    (lambda () ,@body)))

(defun diffwalk-tree-test--source (&rest overrides)
  "Return a source with OVERRIDES over answers that are good enough."
  (apply #'diffwalk-make-source
         (append overrides
                 (list :entries (lambda () (list (list :file "a.el" :added 1)))
                       :diff (lambda () (current-buffer))
                       :label "HEAD"
                       :root "/tmp/wt"))))

;;;; What a line says

(ert-deftest diffwalk-tree-test-label-omits-the-marker-of-a-modification ()
  "`M' is most of any diff; the counts already say the file changed."
  (should (equal (substring-no-properties
                  (diffwalk-tree-label
                   '(:name "a.el" :status "M" :added 3 :deleted 1)))
                 "a.el +3 -1")))

(ert-deftest diffwalk-tree-test-label-marks-anything-else ()
  "Added, deleted, untracked: one letter, git's own."
  (should (equal (substring-no-properties
                  (diffwalk-tree-label
                   '(:name "a.el" :status "A" :added 9 :deleted 0)))
                 "a.el A +9"))
  (should (equal (substring-no-properties
                  (diffwalk-tree-label '(:name "new.el" :status "?")))
                 "new.el ?")))

(ert-deftest diffwalk-tree-test-label-names-where-a-rename-came-from ()
  "The marker says it moved; only the old path says what it was."
  (should (equal (substring-no-properties
                  (diffwalk-tree-label
                   '(:name "new.el" :status "R100" :from "src/old.el"
                     :added 1 :deleted 1)))
                 "new.el R +1 -1 <- src/old.el")))

(ert-deftest diffwalk-tree-test-label-says-bin-instead-of-counting ()
  "git will not count a binary file, so neither does the tree."
  (should (equal (substring-no-properties
                  (diffwalk-tree-label '(:name "logo.png" :status "M" :binary t)))
                 "logo.png bin")))

(ert-deftest diffwalk-tree-test-label-of-a-directory-counts-its-subtree ()
  "What a folded directory is hiding, so a collapsed tree still says it."
  (should (equal (substring-no-properties
                  (diffwalk-tree-label '(:name "src" :dir t :added 8 :deleted 44)))
                 "src +8 -44")))

(ert-deftest diffwalk-tree-test-header-names-the-source-and-the-totals ()
  "What the tree is of, said once, where it cannot scroll away."
  (should (equal (substring-no-properties
                  (diffwalk-tree--header "a..b" '(2 5 1)))
                 " a..b  2 files +5 -1")))

(ert-deftest diffwalk-tree-test-header-says-file-for-one-file ()
  "One file, not one files."
  (should (string-match-p
           "1 file " (substring-no-properties
                      (diffwalk-tree--header "HEAD" '(1 1 0))))))

(ert-deftest diffwalk-tree-test-buffer-name-says-which-diff ()
  "One fixed name is what limits a tree to one."
  (should (equal (diffwalk-tree-buffer-name
                  (diffwalk-tree-test--source :label "a..b"))
                 "*diffwalk: a..b*")))

;;;; Node keys

(ert-deftest diffwalk-tree-test-node-key-is-the-path-without-a-group ()
  "A diff buffer holds each path once."
  (should (equal (diffwalk-tree--node-key '(:path "/tmp/wt/a.el"))
                 "/tmp/wt/a.el")))

(ert-deftest diffwalk-tree-test-node-key-carries-the-group ()
  "The same path staged and unstaged is two lines, not one key."
  (should-not (equal (diffwalk-tree--node-key
                      '(:path "/tmp/wt/a.el" :group "Staged"))
                     (diffwalk-tree--node-key
                      '(:path "/tmp/wt/a.el" :group "Unstaged")))))

;;;; Claiming the diff

(defmacro diffwalk-tree-test--with-buffers (&rest body)
  "Run BODY with `diff' and `pane' bound to fresh buffers."
  (declare (indent 0))
  `(let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
         (pane (generate-new-buffer " *diffwalk-test-pane*")))
     (unwind-protect
         (progn
           (with-current-buffer pane
             (setq-local diffwalk-tree--source (diffwalk-tree-test--source)
                         diffwalk-tree--diff-buffer diff))
           ,@body)
       (kill-buffer diff)
       (kill-buffer pane))))

(ert-deftest diffwalk-tree-test-claim-points-the-diff-at-its-tree ()
  "How a second call finds the tree a buffer already has."
  (diffwalk-tree-test--with-buffers
    (diffwalk-tree--claim diff pane)
    (should (eq (diffwalk-tree--pane-of diff) pane))
    (should (buffer-local-value 'diffwalk-tree-diff-mode diff))))

(ert-deftest diffwalk-tree-test-release-hands-the-diff-back ()
  "No pane, no keys: a diff no tree navigates is magit's own."
  (diffwalk-tree-test--with-buffers
    (diffwalk-tree--claim diff pane)
    (diffwalk-tree--release diff)
    (should-not (diffwalk-tree--pane-of diff))
    (should-not (buffer-local-value 'diffwalk-tree-diff-mode diff))))

(ert-deftest diffwalk-tree-test-a-dead-pane-is-not-one ()
  "A killed tree leaves the pointer behind; it is not a tree."
  (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
        (pane (generate-new-buffer " *diffwalk-test-pane*")))
    (unwind-protect
        (progn
          (with-current-buffer pane
            (setq-local diffwalk-tree--source (diffwalk-tree-test--source)))
          (diffwalk-tree--claim diff pane)
          (kill-buffer pane)
          (should-not (diffwalk-tree--pane-of diff)))
      (kill-buffer diff))))

(ert-deftest diffwalk-tree-test-claim-watches-for-magits-refresh ()
  "magit hands out new section objects on every refresh, and a tree holds
them."
  (diffwalk-tree-test--with-buffers
    (diffwalk-tree--claim diff pane)
    (should (memq #'diffwalk-tree-refresh-for-diff
                  (buffer-local-value 'magit-refresh-buffer-hook diff)))
    (diffwalk-tree--release diff)
    (should-not (memq #'diffwalk-tree-refresh-for-diff
                      (buffer-local-value 'magit-refresh-buffer-hook diff)))))

;;;; Scoping the diff

(defun diffwalk-tree-test--section (start end)
  "Return a stand-in for a magit section spanning START to END."
  (list :start start :end end))

(defun diffwalk-tree-test--oref-stub ()
  "Return a `diffwalk--oref' stub reading the plists above."
  (lambda (object slot)
    (plist-get object (intern (concat ":" (symbol-name slot))))))

(defmacro diffwalk-tree-test--scoping (narrow &rest body)
  "Scope a 300-character buffer to one section with NARROW, then run BODY.
On screen, because `recenter' refuses a buffer its window does not display."
  (declare (indent 1))
  `(diffwalk-tree-test--with-frame
     (let ((buffer (generate-new-buffer " *diffwalk-test-scope*")))
       (unwind-protect
           (progn
             (with-current-buffer buffer (insert (make-string 300 ?x)))
             (set-window-buffer (selected-window) buffer)
             (with-current-buffer buffer
               (diffwalk-tree-test--with-stubs
                   ((diffwalk--oref (diffwalk-tree-test--oref-stub))
                    (magit-section-show #'ignore))
                 (diffwalk-tree--scope
                  (list (diffwalk-tree-test--section 100 200)) ,narrow))
               ,@body))
         (kill-buffer buffer)))))

(ert-deftest diffwalk-tree-test-scope-narrows-to-the-sections ()
  "Narrowed, the window shows the span those sections cover and no more."
  (diffwalk-tree-test--scoping t
    (should (equal (list (point-min) (point-max)) '(100 200)))))

(ert-deftest diffwalk-tree-test-scope-only-scrolls-when-not-narrowing ()
  "The whole diff stays, with the section at the top of the window."
  (diffwalk-tree-test--scoping nil
    (should (equal (list (point-min) (point-max)) '(1 301)))
    (should (equal (point) 100))))

(ert-deftest diffwalk-tree-test-widen-gives-the-diff-its-range-back ()
  "What closing a tree owes the buffer it borrowed."
  (diffwalk-tree-test--with-buffers
    (with-current-buffer diff
      (insert (make-string 300 ?x))
      (narrow-to-region 100 200))
    (with-current-buffer pane (diffwalk-tree--widen))
    (with-current-buffer diff
      (should (equal (list (point-min) (point-max)) '(1 301))))))

;;;; The pair of windows

(defmacro diffwalk-tree-test--with-frame (&rest body)
  "Run BODY with the frame's layout put back afterwards."
  (declare (indent 0))
  `(let ((config (current-window-configuration)))
     (unwind-protect (progn ,@body)
       (set-window-configuration config))))

(ert-deftest diffwalk-tree-test-display-puts-the-tree-beside-its-diff ()
  "And makes the two one atom, so a second pair cannot land between them."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (let ((window (diffwalk-tree--display pane (get-buffer-window diff))))
        (should (window-live-p window))
        (should (eq (window-buffer window) pane))
        (should (window-parameter window 'window-atom))))))

(ert-deftest diffwalk-tree-test-display-reuses-a-window-it-already-has ()
  "Re-reading a tree is not a second window for it."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (let* ((first (diffwalk-tree--display pane (get-buffer-window diff)))
             (again (diffwalk-tree--display pane (get-buffer-window diff))))
        (should (eq first again))))))

(ert-deftest diffwalk-tree-test-close-takes-the-tree-window-and-no-other ()
  "`delete-window' refuses a member of an atom rooted at the frame's root
window, which one pair alone always is."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (diffwalk-tree--display pane (get-buffer-window diff))
      (diffwalk-tree--claim diff pane)
      (diffwalk-tree-close pane)
      (should-not (get-buffer-window pane))
      (should (get-buffer-window diff)))))

(ert-deftest diffwalk-tree-test-close-releases-the-diff ()
  "Widened, unclaimed, and still alive: it was never the tree's to kill."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (with-current-buffer diff
        (insert (make-string 300 ?x))
        (narrow-to-region 100 200))
      (set-window-buffer (selected-window) diff)
      (diffwalk-tree--display pane (get-buffer-window diff))
      (diffwalk-tree--claim diff pane)
      (diffwalk-tree-close pane)
      (should (buffer-live-p diff))
      (should-not (diffwalk-tree--pane-of diff))
      (with-current-buffer diff
        (should (equal (list (point-min) (point-max)) '(1 301)))))))

(ert-deftest diffwalk-tree-test-close-runs-its-hook-in-the-tree ()
  "Where a consumer undoes whatever it did when the tree opened."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (let (where)
        (let ((diffwalk-tree-close-hook
               (list (lambda () (setq where (current-buffer))))))
          (set-window-buffer (selected-window) diff)
          (diffwalk-tree--display pane (get-buffer-window diff))
          (diffwalk-tree--claim diff pane)
          (diffwalk-tree-close pane))
        (should (eq where pane))))))

(ert-deftest diffwalk-tree-test-close-refuses-where-there-is-no-tree ()
  "The key says so rather than closing something else."
  (with-temp-buffer
    (should-error (diffwalk-tree-close) :type 'user-error)))

;;;; The command

(ert-deftest diffwalk-tree-test-no-source-outside-a-diff-buffer ()
  "A buffer holding no diff has no files to list."
  (with-temp-buffer
    (fundamental-mode)
    (should-not (diffwalk-tree-source-at-point))))

(ert-deftest diffwalk-tree-test-the-command-closes-where-there-is-no-diff ()
  "`SPC g T' in an ordinary buffer puts a tree away rather than failing."
  (diffwalk-tree-test--with-frame
    (diffwalk-tree-test--with-buffers
      (set-window-buffer (selected-window) diff)
      (diffwalk-tree--display pane (get-buffer-window diff))
      (diffwalk-tree--claim diff pane)
      (with-temp-buffer
        (fundamental-mode)
        (diffwalk-tree))
      (should-not (get-buffer-window pane)))))

(ert-deftest diffwalk-tree-test-back-falls-back-with-no-tree-on-screen ()
  "A diff no tree navigates is magit's own, and so are its keys."
  (with-temp-buffer
    (insert "one\ntwo\n")
    (goto-char (point-min))
    (let (ran)
      (diffwalk-tree-test--with-stubs
          ((diffwalk-tree--unclaimed-binding
            (lambda (_keys) (lambda () (interactive) (setq ran t)))))
        (diffwalk-tree-back))
      (should ran))))

;;;; Opening

(ert-deftest diffwalk-tree-test-open-reads-the-source-and-claims-the-diff ()
  "Drawing is treemacs'; what is asserted is what the tree was handed."
  (diffwalk-tree-test--with-frame
    (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
          (drawn nil))
      (unwind-protect
          (diffwalk-tree-test--with-stubs
              ((diffwalk-tree--define #'ignore)
               (treemacs-node-at-point #'ignore)
               (diffwalk-tree--render
                (lambda (source d items files narrow)
                  (setq drawn (list source d items files narrow))
                  (setq-local diffwalk-tree--source source
                              diffwalk-tree--diff-buffer d))))
            (set-window-buffer (selected-window) diff)
            (let* ((source (diffwalk-tree-test--source))
                   (pane (diffwalk-tree--open source diff)))
              (unwind-protect
                  (progn
                    (should (eq (nth 1 drawn) diff))
                    (should (equal (mapcar (lambda (f) (plist-get f :file))
                                           (nth 3 drawn))
                                   '("a.el")))
                    ;; borrowed, so it does not narrow what it was handed
                    (should-not (nth 4 drawn))
                    (should (eq (diffwalk-tree--pane-of diff) pane)))
                (kill-buffer pane))))
        (kill-buffer diff)))))

(ert-deftest diffwalk-tree-test-open-narrows-a-diff-it-owns ()
  "A tree that built its own diff may narrow it; a borrowed one may not."
  (diffwalk-tree-test--with-frame
    (let ((diff (generate-new-buffer " *diffwalk-test-diff*"))
          (narrow nil))
      (unwind-protect
          (diffwalk-tree-test--with-stubs
              ((diffwalk-tree--define #'ignore)
               (treemacs-node-at-point #'ignore)
               (diffwalk-tree--render
                (lambda (source d _items _files n)
                  (setq narrow n)
                  (setq-local diffwalk-tree--source source
                              diffwalk-tree--diff-buffer d))))
            (set-window-buffer (selected-window) diff)
            (let* ((diffwalk-tree-narrow t)
                   (source (diffwalk-tree-test--source :own t))
                   (pane (diffwalk-tree--open source diff)))
              (unwind-protect (should narrow)
                (kill-buffer pane))))
        (kill-buffer diff)))))

(provide 'diffwalk-tree-test)
;;; diffwalk-tree-test.el ends here
