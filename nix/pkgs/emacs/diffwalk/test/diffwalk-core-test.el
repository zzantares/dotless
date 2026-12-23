;;; diffwalk-core-test.el --- Tests for diffwalk-core -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic ERT suite: no network and no magit.  Stubs stand in for the process
;; boundary and for magit's section objects, whose classes are not here to
;; instantiate, so the tests assert on what git's output folds into.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'diffwalk-core)

;;;; Stub helper

(defun diffwalk-test--call-with-stubs (stubs thunk)
  "Install STUBS, an alist of (SYMBOL . FUNCTION), around THUNK.
Symbols that were unbound are made unbound again afterwards, so stubbing
magit does not leave definitions behind."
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

;;;; Reading git

(defun diffwalk-test--nul (&rest fields)
  "Return FIELDS as git writes them with `-z': NUL after every one.
Spelled out rather than written into the string literals, where a NUL ahead
of a digit reads as one octal escape."
  (mapconcat (lambda (field) (concat field "\0")) fields ""))

(defun diffwalk-test--git-stub (table)
  "Return a `diffwalk-git-output' stub answering from TABLE.
TABLE is an alist keyed by the git subcommand and its first switch, so one
stub can answer the three calls a tree needs."
  (lambda (&rest args)
    (or (cdr (assoc (format "%s %s" (nth 0 args) (nth 1 args)) table)) "")))

(ert-deftest diffwalk-test-parses-name-status ()
  "A NUL-separated status and path per file."
  (should (equal (diffwalk-parse-name-status
                  (diffwalk-test--nul "M" "a.el" "A" "dir/b.el"))
                 '(("a.el" "M") ("dir/b.el" "A")))))

(ert-deftest diffwalk-test-name-status-keeps-the-new-path-of-a-rename ()
  "A rename names the old path then the new one; the new one is the file."
  (should (equal (diffwalk-parse-name-status
                  (diffwalk-test--nul "R100" "old.el" "new.el" "M" "c.el"))
                 '(("new.el" "R100" "old.el") ("c.el" "M")))))

(ert-deftest diffwalk-test-name-status-of-an-empty-diff-is-empty ()
  "Nothing changed is not a parse error."
  (should-not (diffwalk-parse-name-status "")))

(ert-deftest diffwalk-test-parses-numstat ()
  "Counts and path share one field, TAB separated."
  (should (equal (diffwalk-parse-numstat
                  (diffwalk-test--nul "3\t1\ta.el" "12\t0\tdir/b.el"))
                 '(("a.el" 3 1) ("dir/b.el" 12 0)))))

(ert-deftest diffwalk-test-numstat-counts-a-binary-file-as-nil ()
  "git writes `-' for both counts of a binary file rather than a number."
  (should (equal (diffwalk-parse-numstat (diffwalk-test--nul "-\t-\tlogo.png"))
                 '(("logo.png" nil nil)))))

(ert-deftest diffwalk-test-numstat-of-a-rename-reads-the-two-paths-after-it ()
  "A rename ends its field after the counts: the empty path is the marker."
  (should (equal (diffwalk-parse-numstat
                  ;; The counts, an empty path, then the two paths.
                  (diffwalk-test--nul "4\t2\t" "old.el" "new.el" "5\t0\tc.el"))
                 '(("new.el" 4 2) ("c.el" 5 0)))))

(ert-deftest diffwalk-test-changes-joins-the-status-with-the-counts ()
  "Both git calls describe the same file; a tree wants them as one plist."
  (diffwalk-test--with-stubs
      ((diffwalk-git-output
        (diffwalk-test--git-stub
         `(("diff --name-status" . ,(diffwalk-test--nul "M" "a.el"))
           ("diff --numstat" . ,(diffwalk-test--nul "3\t1\ta.el"))))))
    (should (equal (diffwalk-changes "/tmp/wt" "origin/master")
                   '((:file "a.el" :status "M" :from nil
                      :added 3 :deleted 1 :binary nil))))))

(ert-deftest diffwalk-test-changes-marks-a-binary-file ()
  "Counted by neither side, but git did diff it: that is not `untracked'."
  (diffwalk-test--with-stubs
      ((diffwalk-git-output
        (diffwalk-test--git-stub
         `(("diff --name-status" . ,(diffwalk-test--nul "M" "logo.png"))
           ("diff --numstat" . ,(diffwalk-test--nul "-\t-\tlogo.png"))))))
    (should (plist-get (car (diffwalk-changes "/tmp/wt" "HEAD")) :binary))))

(ert-deftest diffwalk-test-changes-passes-the-revision-to-git-as-given ()
  "A merge base is the caller's to resolve: git is handed what it was handed."
  (let (asked)
    (diffwalk-test--with-stubs
        ((diffwalk-git-output (lambda (&rest args) (push args asked) "")))
      (diffwalk-changes "/tmp/wt" "origin/master")
      (should (seq-every-p (lambda (args) (equal (car (last args)) "origin/master"))
                           asked)))))

(defun diffwalk-test--untracked-root (contents fn)
  "Call FN with a worktree holding an untracked `new.el' of CONTENTS."
  (let ((root (make-temp-file "diffwalk-wt" t)))
    (unwind-protect
        (let ((coding-system-for-write 'no-conversion))
          (with-temp-file (expand-file-name "new.el" root) (insert contents))
          (funcall fn root))
      (delete-directory root t))))

(defun diffwalk-test--untracked-entry (contents)
  "Return the file plist of an untracked `new.el' holding CONTENTS."
  (diffwalk-test--untracked-root
   contents
   (lambda (root)
     (let ((default-directory root))
       (diffwalk-untracked-entry "new.el")))))

(ert-deftest diffwalk-test-changes-appends-the-untracked-files ()
  "A file never added is absent from every diff, and still worth listing."
  (diffwalk-test--with-stubs
      ((diffwalk-git-output
        (diffwalk-test--git-stub
         `(("diff --name-status" . ,(diffwalk-test--nul "M" "a.el"))
           ("diff --numstat" . ,(diffwalk-test--nul "3\t1\ta.el"))
           ("ls-files --others" . ,(diffwalk-test--nul "new.el"))))))
    (diffwalk-test--untracked-root
     "one\ntwo\n"
     (lambda (root)
       (let ((files (diffwalk-changes root "HEAD" t)))
         (should (equal (mapcar (lambda (f) (plist-get f :file)) files)
                        '("a.el" "new.el")))
         (should (equal (plist-get (nth 1 files) :status) "?"))
         ;; counted here: git has no version of it to diff
         (should (equal (plist-get (nth 1 files) :added) 2)))))))

(ert-deftest diffwalk-test-changes-can-leave-the-untracked-files-out ()
  "Without the flag, only what git diffs - which is what a forge shows."
  (diffwalk-test--with-stubs
      ((diffwalk-git-output
        (diffwalk-test--git-stub
         `(("diff --name-status" . ,(diffwalk-test--nul "M" "a.el"))
           ("diff --numstat" . ,(diffwalk-test--nul "3\t1\ta.el"))
           ("ls-files --others" . ,(diffwalk-test--nul "new.el"))))))
    (should (equal (mapcar (lambda (f) (plist-get f :file))
                           (diffwalk-changes "/tmp/wt" "HEAD"))
                   '("a.el")))))

(ert-deftest diffwalk-test-untracked-entry-counts-every-line-as-added ()
  "The whole file is new, so the whole file is what it adds."
  (let ((entry (diffwalk-test--untracked-entry "a\nb\nc\n")))
    (should (equal (plist-get entry :status) "?"))
    (should (equal (plist-get entry :added) 3))
    (should-not (plist-get entry :binary))))

(ert-deftest diffwalk-test-untracked-entry-counts-an-unterminated-line ()
  "git counts a last line without a newline, and so does this."
  (should (equal (plist-get (diffwalk-test--untracked-entry "a\nb") :added) 2)))

(ert-deftest diffwalk-test-untracked-entry-of-an-empty-file-adds-nothing ()
  "Zero, which a label leaves off: the `?' already says the file is new."
  (should (equal (plist-get (diffwalk-test--untracked-entry "") :added) 0)))

(ert-deftest diffwalk-test-untracked-entry-marks-a-binary-file ()
  "A NUL in its head is git's rule; counting its bytes as lines says nothing."
  (let ((entry (diffwalk-test--untracked-entry "bits\0more\n")))
    (should (plist-get entry :binary))
    (should-not (plist-get entry :added))))

(ert-deftest diffwalk-test-untracked-entry-tolerates-an-unreadable-file ()
  "`git ls-files' lists dangling symlinks and files that are already gone."
  (let ((entry (diffwalk-untracked-entry "/diffwalk/does/not/exist.el")))
    (should (equal (plist-get entry :status) "?"))
    (should-not (plist-get entry :added))
    (should-not (plist-get entry :binary))))

;;;; Folding the paths

(defun diffwalk-test--shape (nodes)
  "Return NODES as nested (NAME . CHILDREN) conses, or NAME for a file."
  (mapcar (lambda (node)
            (if (plist-get node :dir)
                (cons (plist-get node :name)
                      (diffwalk-test--shape (plist-get node :children)))
              (plist-get node :name)))
          nodes))

(ert-deftest diffwalk-test-build-nests-files-under-their-directories ()
  "Files sharing a directory are one node's children, not two paths."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "src/a.el") (:file "src/b.el")
                                      (:file "README.md"))
                                    "/tmp/wt"))
                   '("README.md" ("src" "a.el" "b.el"))))))

(ert-deftest diffwalk-test-build-orders-the-hottest-sibling-first ()
  "The lines changed, the most first: what is worth reading is at the top."
  (should (equal (diffwalk-test--shape
                  (diffwalk-build '((:file "cold.el" :added 1 :deleted 0)
                                    (:file "hot.el" :added 40 :deleted 2)
                                    (:file "warm.el" :added 5 :deleted 5))
                                  "/tmp/wt"))
                 '("hot.el" "warm.el" "cold.el"))))

(ert-deftest diffwalk-test-build-orders-a-directory-by-its-whole-subtree ()
  "A directory competes on what is under it, not on nothing."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "a.el" :added 3 :deleted 0)
                                      (:file "src/b.el" :added 9 :deleted 0))
                                    "/tmp/wt"))
                   '(("src" "b.el") "a.el")))))

(ert-deftest diffwalk-test-build-orders-a-file-above-a-directory-it-ties ()
  "Five lines in one file is denser than five files touched once."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "src/a.el" :added 1 :deleted 0)
                                      (:file "src/b.el" :added 1 :deleted 0)
                                      (:file "src/c.el" :added 1 :deleted 0)
                                      (:file "src/d.el" :added 1 :deleted 0)
                                      (:file "src/e.el" :added 1 :deleted 0)
                                      (:file "one.el" :added 5 :deleted 0))
                                    "/tmp/wt"))
                   '("one.el" ("src" "a.el" "b.el" "c.el" "d.el" "e.el"))))))

(ert-deftest diffwalk-test-build-falls-back-to-the-name ()
  "What churn and kind both leave tied is ordered the way it always was."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "z.el") (:file "a.el")
                                      (:file "zz/c.el") (:file "aa/c.el"))
                                    "/tmp/wt"))
                   '("a.el" "z.el" ("aa" "c.el") ("zz" "c.el"))))))

(ert-deftest diffwalk-test-build-orders-every-level ()
  "A directory's own children are ordered, not just the top of the tree."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "src/cold.el" :added 1)
                                      (:file "src/hot.el" :added 9))
                                    "/tmp/wt"))
                   '(("src" "hot.el" "cold.el"))))))

(ert-deftest diffwalk-test-build-keeps-diff-order-without-criteria ()
  "No criteria is the order the diff wrote, which `sort' being stable gives."
  (let ((diffwalk-sort nil)
        (diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "z.el" :added 1)
                                      (:file "src/c.el" :added 9)
                                      (:file "a.el" :added 5))
                                    "/tmp/wt"))
                   '("z.el" ("src" "c.el") "a.el")))))

(ert-deftest diffwalk-test-build-orders-by-the-criteria-it-is-given ()
  "The order is `diffwalk-sort', so naming the name first is name order."
  (let ((diffwalk-sort '(name))
        (diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "z.el" :added 40)
                                      (:file "a.el" :added 1))
                                    "/tmp/wt"))
                   '("a.el" "z.el")))))

(ert-deftest diffwalk-test-build-sinks-a-binary-when-told-to ()
  "`binary-last' ships unused, and says what a binary already does."
  (let ((diffwalk-sort '(binary-last churn name)))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "logo.png" :binary t)
                                      (:file "a.el" :added 1))
                                    "/tmp/wt"))
                   '("a.el" "logo.png")))))

(ert-deftest diffwalk-test-build-takes-a-criterion-of-its-caller-s-own ()
  "A consumer orders by anything a node carries, without a fork."
  (let* ((diffwalk-sort '(deleted-first name))
         (diffwalk-sort-criteria
          (cons (cons 'deleted-first
                      (lambda (a b)
                        (- (if (equal (plist-get a :status) "D") 0 1)
                           (if (equal (plist-get b :status) "D") 0 1))))
                diffwalk-sort-criteria)))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "kept.el" :status "M" :added 40)
                                      (:file "gone.el" :status "D" :deleted 1))
                                    "/tmp/wt"))
                   '("gone.el" "kept.el")))))

(ert-deftest diffwalk-test-build-signals-on-a-criterion-it-does-not-know ()
  "A typo in the option is loud, not a level that silently does nothing."
  (let ((diffwalk-sort '(hotness)))
    (should-error (diffwalk-build '((:file "a.el") (:file "b.el")) "/tmp/wt")
                  :type 'error)))

(ert-deftest diffwalk-test-build-gives-a-file-its-absolute-path ()
  "The node is visited by path, so it is the real file, not the git one."
  (let ((node (car (diffwalk-build '((:file "src/a.el")) "/tmp/wt"))))
    (should (equal (plist-get (car (plist-get node :children)) :path)
                   "/tmp/wt/src/a.el"))))

(ert-deftest diffwalk-test-build-collapses-a-chain-of-single-directories ()
  "Three directories holding nothing but each other are one line."
  (let ((diffwalk-collapse-dirs t))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "nix/pkgs/emacs/a.el")) "/tmp/wt"))
                   '(("nix/pkgs/emacs" "a.el"))))))

(ert-deftest diffwalk-test-build-stops-collapsing-where-a-directory-branches ()
  "A directory with two children is where the chain ends."
  (let ((diffwalk-collapse-dirs t))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "nix/pkgs/a/x.el")
                                      (:file "nix/pkgs/b/y.el"))
                                    "/tmp/wt"))
                   '(("nix/pkgs" ("a" "x.el") ("b" "y.el")))))))

(ert-deftest diffwalk-test-build-leaves-the-chain-alone-when-told-to ()
  "The option off draws every directory on its own line."
  (let ((diffwalk-collapse-dirs nil))
    (should (equal (diffwalk-test--shape
                    (diffwalk-build '((:file "nix/pkgs/a.el")) "/tmp/wt"))
                   '(("nix" ("pkgs" "a.el")))))))

(ert-deftest diffwalk-test-collapsed-node-keeps-the-deepest-path ()
  "The folded line stands for the last directory, so that is its path."
  (let* ((diffwalk-collapse-dirs t)
         (node (car (diffwalk-build '((:file "nix/pkgs/a.el")) "/tmp/wt"))))
    (should (equal (plist-get node :path) "/tmp/wt/nix/pkgs"))))

(ert-deftest diffwalk-test-build-rolls-counts-up-into-a-directory ()
  "A directory carries what its whole subtree changed, at every depth."
  (let* ((diffwalk-collapse-dirs nil)
         (top (car (diffwalk-build
                    '((:file "src/a.el" :added 3 :deleted 1)
                      (:file "src/deep/b.el" :added 5 :deleted 2))
                    "/tmp/wt")))
         (deep (car (plist-get top :children))))
    (should (equal (list (plist-get top :added) (plist-get top :deleted))
                   '(8 3)))
    (should (equal (list (plist-get deep :name)
                         (plist-get deep :added) (plist-get deep :deleted))
                   '("deep" 5 2)))))

(ert-deftest diffwalk-test-build-rolls-counts-into-a-collapsed-directory ()
  "The folded chain stands for the whole chain, so it counts for it."
  (let* ((diffwalk-collapse-dirs t)
         (node (car (diffwalk-build
                     '((:file "nix/pkgs/a.el" :added 4 :deleted 6))
                     "/tmp/wt"))))
    (should (equal (list (plist-get node :name)
                         (plist-get node :added) (plist-get node :deleted))
                   '("nix/pkgs" 4 6)))))

(ert-deftest diffwalk-test-build-counts-an-uncounted-file-as-nothing ()
  "An untracked or binary file under a directory adds no lines to it."
  (let* ((diffwalk-collapse-dirs nil)
         (node (car (diffwalk-build
                     '((:file "src/new.el" :status "?")
                       (:file "src/logo.png" :status "M" :binary t))
                     "/tmp/wt"))))
    (should (equal (list (plist-get node :added) (plist-get node :deleted))
                   '(0 0)))))

(ert-deftest diffwalk-test-totals-add-up-the-counted-files ()
  "An untracked or binary file counts as a file and adds no lines."
  (should (equal (diffwalk-totals '((:file "a.el" :added 3 :deleted 1)
                                    (:file "b.el" :added 2 :deleted 0)
                                    (:file "new.el")))
                 '(3 5 1))))

;;;; The sections of a magit diff

(defun diffwalk-test--section (type value &optional start children end)
  "Return a stand-in for a magit section of TYPE holding VALUE.
A plist read through the stubbed `diffwalk--oref' below: magit's classes are
not here to instantiate, and every slot read goes through that one accessor.
START and END are the section's span, CHILDREN the sections under it."
  (list :type type :value value :start (or start 1) :children children
        :end end))

(defun diffwalk-test--oref-stub ()
  "Return a `diffwalk--oref' stub reading `diffwalk-test--section' plists."
  (lambda (object slot)
    (plist-get object (intern (concat ":" (symbol-name slot))))))

(defmacro diffwalk-test--with-diff (sections &rest body)
  "Run BODY with `buffer' bound to a diff buffer whose root holds SECTIONS."
  (declare (indent 1))
  `(let ((buffer (generate-new-buffer " *diffwalk-test-diff*")))
     (unwind-protect
         (diffwalk-test--with-stubs ((diffwalk--oref (diffwalk-test--oref-stub)))
           (with-current-buffer buffer
             (setq-local magit-root-section
                         (diffwalk-test--section 'diffbuf nil 1 ,sections)))
           ,@body)
       (kill-buffer buffer))))

(defun diffwalk-test--starts (sections)
  "Return the positions SECTIONS start at."
  (mapcar (lambda (section) (plist-get section :start)) sections))

(defun diffwalk-test--sections-of (buffer node)
  "Return the sections of BUFFER's diff that NODE covers."
  (diffwalk-node-sections
   (diffwalk-file-sections buffer) node "/tmp/wt"))

(ert-deftest diffwalk-test-sections-of-a-file-are-the-one-named-by-it ()
  "A file is revealed through the section git wrote for it, and no other."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "src/a.el" 10)
            (diffwalk-test--section 'file "src/b.el" 20))
    (should (equal (diffwalk-test--starts
                    (diffwalk-test--sections-of buffer '(:file "src/b.el")))
                   '(20)))))

(ert-deftest diffwalk-test-sections-of-a-directory-are-its-whole-subtree ()
  "What the diff is narrowed to: the subtree alone, in the order git wrote it."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "docs/x.md" 10)
            (diffwalk-test--section 'file "src/a.el" 20)
            (diffwalk-test--section 'file "src/sub/c.el" 30)
            (diffwalk-test--section 'file "src/b.el" 40))
    (should (equal (diffwalk-test--starts
                    (diffwalk-test--sections-of
                     buffer '(:dir t :path "/tmp/wt/src")))
                   '(20 30 40)))))

(ert-deftest diffwalk-test-sections-of-a-directory-match-whole-names ()
  "`src' is not the directory of `srcfoo/a.el': the prefix ends in a slash."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "srcfoo/a.el" 10))
    (should-not (diffwalk-test--sections-of
                 buffer '(:dir t :path "/tmp/wt/src")))))

(ert-deftest diffwalk-test-sections-ignore-anything-but-a-file ()
  "The diffstat names the same files; its sections are not where they start."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'diffstat "src/a.el" 5)
            (diffwalk-test--section 'file "src/a.el" 40))
    (should (equal (diffwalk-test--starts
                    (diffwalk-test--sections-of buffer '(:file "src/a.el")))
                   '(40)))))

(ert-deftest diffwalk-test-sections-of-a-file-not-in-the-diff-are-none ()
  "A tree read before the last commit lists files the diff no longer has."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "src/a.el" 10))
    (should-not (diffwalk-test--sections-of buffer '(:file "src/gone.el")))))

(ert-deftest diffwalk-test-sections-of-a-subtree-are-one-run ()
  "Which is what narrowing needs: git orders a diff by path."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "docs/x.md" 10)
            (diffwalk-test--section 'file "src/a.el" 20)
            (diffwalk-test--section 'file "src/b.el" 30))
    (let ((node '(:dir t :path "/tmp/wt/src")))
      (should (diffwalk-contiguous-p
               (diffwalk-file-sections buffer)
               (diffwalk-test--sections-of buffer node))))))

(ert-deftest diffwalk-test-sections-split-by-a-foreign-file-are-not ()
  "Rename detection can place a file outside its own directory's run, and
Emacs cannot narrow around the hole that leaves."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "src/a.el" 10)
            (diffwalk-test--section 'file "docs/x.md" 20)
            (diffwalk-test--section 'file "src/b.el" 30))
    (let ((node '(:dir t :path "/tmp/wt/src")))
      (should-not (diffwalk-contiguous-p
                   (diffwalk-file-sections buffer)
                   (diffwalk-test--sections-of buffer node))))))

;;;; Reading the diff back out of a patch

(defun diffwalk-test--washed (value &rest props)
  "Return a stand-in for a washed file section holding VALUE and PROPS.
The slots `diffwalk-diff-changes' reads, which are not the ones the sections
built by `diffwalk-test--section' carry."
  (append (list :type 'file :value value) props))

(defmacro diffwalk-test--with-sections (sections &rest body)
  "Run BODY with SECTIONS standing in for the washed diff's file sections."
  (declare (indent 1))
  `(diffwalk-test--with-stubs
       ((diffwalk--oref (diffwalk-test--oref-stub))
        (diffwalk-file-sections (lambda (_buffer &optional _parent) ,sections)))
     ,@body))

(ert-deftest diffwalk-test-patch-status-reads-the-header ()
  "`new file' and `deleted file' are what the header says instead of a letter."
  (should (equal (diffwalk-patch-status "diff --git a a\nnew file mode 100644\n" nil)
                 "A"))
  (should (equal (diffwalk-patch-status
                  "diff --git a a\ndeleted file mode 100644\n" nil)
                 "D")))

(ert-deftest diffwalk-test-patch-status-of-a-rename-is-its-source ()
  "magit keeps the old name in the section rather than in the header."
  (should (equal (diffwalk-patch-status "diff --git old new\n" "old.el") "R")))

(ert-deftest diffwalk-test-patch-status-of-everything-else-is-modified ()
  "Which is what git's own `--name-status' answers for a mode change too."
  (should (equal (diffwalk-patch-status "diff --git a a\nindex 1..2\n" nil) "M")))

(ert-deftest diffwalk-test-patch-counts-the-changed-lines ()
  "The `+' and `-' lines of the section, and nothing else in it."
  (with-temp-buffer
    (insert "modified   a.el\n"
            "@@ -1,3 +1,4 @@\n"
            " context\n"
            "-gone\n"
            "+new\n"
            "+more\n")
    (should (equal (diffwalk--count-changed (point-min) (point-max))
                   '(2 . 1)))))

(ert-deftest diffwalk-test-patch-counts-nothing-in-an-empty-range ()
  "A binary file has no hunks at all."
  (with-temp-buffer
    (insert "modified   logo.png\n")
    (should (equal (diffwalk--count-changed (point-min) (point-max))
                   '(0 . 0)))))

(ert-deftest diffwalk-test-patch-changes-read-the-diff-back ()
  "The file list, taken out of the sections rather than out of git."
  (with-temp-buffer
    (insert "modified   a.el\n@@ -1 +1 @@\n-old\n+new\n")
    (diffwalk-test--with-sections
        (list (diffwalk-test--washed
               "a.el" :source nil :binary nil :header "diff --git a.el a.el\n"
               :start (point-min) :end (point-max)))
      (should (equal (diffwalk-diff-changes (current-buffer))
                     '((:file "a.el" :status "M" :from nil
                        :added 1 :deleted 1 :binary nil :group nil)))))))

(ert-deftest diffwalk-test-patch-changes-keep-a-renames-source ()
  "The new name is listed, with where it came from beside it."
  (with-temp-buffer
    (diffwalk-test--with-sections
        (list (diffwalk-test--washed
               "new.el" :source "old.el" :binary nil :header "diff --git x y\n"
               :start (point-min) :end (point-max)))
      (let ((change (car (diffwalk-diff-changes (current-buffer)))))
        (should (equal (plist-get change :status) "R"))
        (should (equal (plist-get change :from) "old.el"))))))

(ert-deftest diffwalk-test-patch-changes-count-no-binary ()
  "Counted by neither side, the way git's own numstat leaves it."
  (with-temp-buffer
    (diffwalk-test--with-sections
        (list (diffwalk-test--washed
               "logo.png" :source nil :binary t :header "diff --git x x\n"
               :start (point-min) :end (point-max)))
      (let ((change (car (diffwalk-diff-changes (current-buffer)))))
        (should (plist-get change :binary))
        (should-not (plist-get change :added))
        (should-not (plist-get change :deleted))))))

;;;; The source protocol

(defun diffwalk-test--source (&rest overrides)
  "Return a source with OVERRIDES over answers that are good enough."
  (apply #'diffwalk-make-source
         (append overrides
                 (list :entries (lambda () nil)
                       :diff (lambda () (current-buffer))
                       :label "HEAD"
                       :root "/tmp/wt"))))

(ert-deftest diffwalk-test-source-needs-its-four-required-answers ()
  "A source that forgets one fails where it is built, and says which."
  (dolist (missing '(:entries :diff :label :root))
    (let ((args (list :entries (lambda () nil)
                      :diff (lambda () nil)
                      :label "HEAD"
                      :root "/tmp/wt")))
      (setq args (plist-put (copy-sequence args) missing nil))
      (should-error (apply #'diffwalk-make-source args)))))

(ert-deftest diffwalk-test-source-keeps-its-optional-answers ()
  "Sides, ownership, check-out and visit are read back as given."
  (let* ((check (lambda (&rest _) nil))
         (source (diffwalk-test--source :sides '("a" . "b") :own t
                                        :check-out check)))
    (should (equal (diffwalk-source-sides source) '("a" . "b")))
    (should (diffwalk-source-own source))
    (should (eq (diffwalk-source-check-out source) check))
    (should-not (diffwalk-source-visit source))))

(ert-deftest diffwalk-test-source-files-are-asked-for-not-stored ()
  "The files are read when they are wanted, so a refresh re-reads them."
  (let* ((calls 0)
         (source (diffwalk-test--source
                  :entries (lambda () (setq calls (1+ calls))
                             (list (list :file "a.el"))))))
    (should (equal (diffwalk-source-files source) '((:file "a.el"))))
    (diffwalk-source-files source)
    (should (equal calls 2))))

(ert-deftest diffwalk-test-source-tree-folds-the-files-it-read ()
  "The nodes to draw and the files to count, out of the one reading."
  (let* ((source (diffwalk-test--source
                  :entries (lambda () (list (list :file "src/a.el" :added 2)))))
         (tree (diffwalk-source-tree source)))
    (should (equal (diffwalk-test--shape (car tree)) '(("src" "a.el"))))
    (should (equal (cdr tree) '((:file "src/a.el" :added 2))))))

(ert-deftest diffwalk-test-revision-source-answers-for-the-worktree ()
  "Its label is the revision, and the diff buffer is its own to drive."
  (let ((source (diffwalk-revision-source "/tmp/wt" "origin/master")))
    (should (equal (diffwalk-source-label source) "origin/master"))
    (should (equal (diffwalk-source-root source) "/tmp/wt"))
    (should (diffwalk-source-own source))))

(ert-deftest diffwalk-test-revision-source-passes-the-untracked-flag-on ()
  "Which is the caller's choice, carried as far as `diffwalk-changes'."
  (let (asked)
    (diffwalk-test--with-stubs
        ((diffwalk-changes (lambda (_root _revision &optional untracked)
                             (setq asked untracked) nil)))
      (diffwalk-source-files (diffwalk-revision-source "/tmp/wt" "HEAD" t))
      (should asked)
      (diffwalk-source-files (diffwalk-revision-source "/tmp/wt" "HEAD"))
      (should-not asked))))

(ert-deftest diffwalk-test-revision-source-diff-refuses-an-empty-answer ()
  "Magit returning no buffer is an error here, not a nil the pane carries."
  (diffwalk-test--with-stubs
      ((magit-diff-arguments (lambda (&rest _) nil))
       (magit-diff-range (lambda (&rest _) nil)))
    (should-error
     (diffwalk-source-diff-buffer (diffwalk-revision-source "/tmp/wt" "HEAD")))))

(ert-deftest diffwalk-test-buffer-source-borrows-rather-than-owns ()
  "The buffer belongs to whoever opened it: not the source's to kill."
  (let ((buffer (generate-new-buffer " *diffwalk-test-borrowed*")))
    (unwind-protect
        (let ((source (diffwalk-buffer-source buffer "/tmp/wt")))
          (should-not (diffwalk-source-own source))
          (should (eq (diffwalk-source-diff-buffer source) buffer)))
      (kill-buffer buffer))))

(ert-deftest diffwalk-test-buffer-source-reads-the-files-out-of-the-diff ()
  "Not out of git: the sections are what the buffer actually holds."
  (let ((buffer (generate-new-buffer " *diffwalk-test-borrowed*")))
    (unwind-protect
        (diffwalk-test--with-sections
            (list (diffwalk-test--washed
                   "a.el" :source nil :binary nil :header "diff --git a.el a.el\n"
                   :start 1 :end 1))
          (should (equal (mapcar (lambda (f) (plist-get f :file))
                                 (diffwalk-source-files
                                  (diffwalk-buffer-source buffer "/tmp/wt")))
                         '("a.el"))))
      (kill-buffer buffer))))

(ert-deftest diffwalk-test-buffer-label-prefers-the-range-then-the-revision ()
  "What magit itself recorded the buffer is of, and the name as a last resort."
  (let ((buffer (generate-new-buffer " *diffwalk-test-borrowed*")))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local magit-buffer-range "a..b")
            (setq-local magit-buffer-revision "deadbee"))
          (should (equal (diffwalk-buffer-label buffer) "a..b"))
          (with-current-buffer buffer (setq-local magit-buffer-range nil))
          (should (equal (diffwalk-buffer-label buffer) "deadbee"))
          (with-current-buffer buffer (setq-local magit-buffer-revision nil))
          (should (equal (diffwalk-buffer-label buffer) (buffer-name buffer))))
      (kill-buffer buffer))))

(ert-deftest diffwalk-test-buffer-source-needs-a-repository ()
  "No root given and none to find: there is nothing to key the paths by."
  (let ((buffer (generate-new-buffer " *diffwalk-test-borrowed*")))
    (unwind-protect
        (diffwalk-test--with-stubs ((magit-toplevel (lambda (&rest _) nil)))
          (should-error (diffwalk-buffer-source buffer)))
      (kill-buffer buffer))))

;;;; Groups

(defun diffwalk-test--group (type heading files &optional start)
  "Return a group section of TYPE whose HEADING is at START, holding FILES."
  (diffwalk-test--section type heading (or start 1) files))

(defmacro diffwalk-test--with-groups (text sections &rest body)
  "Run BODY with `buffer' holding TEXT and a root whose children are SECTIONS."
  (declare (indent 2))
  `(let ((buffer (generate-new-buffer " *diffwalk-test-groups*")))
     (unwind-protect
         (diffwalk-test--with-stubs ((diffwalk--oref (diffwalk-test--oref-stub)))
           (with-current-buffer buffer
             (insert ,text)
             (setq-local magit-root-section
                         (diffwalk-test--section 'status nil 1 ,sections)))
           ,@body)
       (kill-buffer buffer))))

(ert-deftest diffwalk-test-file-sections-read-the-parent-they-are-given ()
  "A status buffer keeps its files a level down, under the group sections."
  (let ((files (list (diffwalk-test--section 'file "a.el" 10))))
    (diffwalk-test--with-groups ""
        (list (diffwalk-test--group 'staged "Staged changes (1)" files))
      ;; the root's own children are the groups, not the files
      (should-not (diffwalk-file-sections buffer))
      (should (equal (diffwalk-test--starts
                      (diffwalk-file-sections
                       buffer (cdr (car (diffwalk-group-sections buffer)))))
                     '(10))))))

(ert-deftest diffwalk-test-group-sections-are-the-children-holding-files ()
  "A stash buffer's notes section holds none, so it is not a group."
  (diffwalk-test--with-groups ""
      (list (diffwalk-test--section 'note nil 1 nil)
            (diffwalk-test--group
             'staged "Staged" (list (diffwalk-test--section 'file "a.el" 10))))
    (should (equal (mapcar #'car (diffwalk-group-sections buffer))
                   '("Staged")))))

(ert-deftest diffwalk-test-group-name-is-the-type-where-magit-has-one ()
  "`Unstaged changes (3)' carries a count, and a group name is a node's key."
  (diffwalk-test--with-groups "Unstaged changes (3)\n"
      (list (diffwalk-test--group
             'unstaged "x" (list (diffwalk-test--section 'file "a.el" 10))))
    (should (equal (mapcar #'car (diffwalk-group-sections buffer))
                   '("Unstaged")))))

(ert-deftest diffwalk-test-group-name-of-a-stash-is-its-heading ()
  "A stash groups under `commit' sections, whose heading is the only name."
  (diffwalk-test--with-groups "Untracked files\nsomething else\n"
      (list (diffwalk-test--group
             'commit "stash@{0}^3"
             (list (diffwalk-test--section 'file "new.el" 10))))
    (should (equal (mapcar #'car (diffwalk-group-sections buffer))
                   '("Untracked files")))))

(ert-deftest diffwalk-test-grouped-p-is-false-for-a-diff-buffer ()
  "Its files are the root's own children: there is nothing to group."
  (diffwalk-test--with-diff
      (list (diffwalk-test--section 'file "a.el" 10))
    (should-not (diffwalk-grouped-p buffer))))

(ert-deftest diffwalk-test-grouped-p-is-true-for-a-status-buffer ()
  "Its files are a level down, which is what the group layer is for."
  (diffwalk-test--with-groups ""
      (list (diffwalk-test--group
             'staged "Staged" (list (diffwalk-test--section 'file "a.el" 10))))
    (should (diffwalk-grouped-p buffer))))

(ert-deftest diffwalk-test-group-changes-carry-the-group-they-came-from ()
  "The same path staged and unstaged is two files, not one read twice."
  (diffwalk-test--with-groups ""
      (list (diffwalk-test--group
             'unstaged "x"
             (list (diffwalk-test--washed "a.el" :source nil :binary nil
                                          :header "" :start 1 :end 1)))
            (diffwalk-test--group
             'staged "y"
             (list (diffwalk-test--washed "a.el" :source nil :binary nil
                                          :header "" :start 1 :end 1))))
    (let ((files (diffwalk-group-changes buffer)))
      (should (equal (mapcar (lambda (f) (plist-get f :file)) files)
                     '("a.el" "a.el")))
      (should (equal (mapcar (lambda (f) (plist-get f :group)) files)
                     '("Unstaged" "Staged"))))))

(ert-deftest diffwalk-test-build-groups-in-the-order-magit-wrote-them ()
  "Not the order `seq-group-by' has: the tree reads like the buffer."
  (should (equal (mapcar (lambda (node) (plist-get node :name))
                         (diffwalk-build
                          '((:file "a.el" :group "Unstaged")
                            (:file "b.el" :group "Staged")
                            (:file "c.el" :group "Unstaged"))
                          "/tmp/wt"))
                 '("Unstaged" "Staged"))))

(ert-deftest diffwalk-test-build-groups-hold-their-own-files ()
  "One group's tree is its own files and no others."
  (let ((groups (diffwalk-build '((:file "src/a.el" :group "Unstaged")
                                  (:file "src/b.el" :group "Staged"))
                                "/tmp/wt")))
    (should (equal (diffwalk-test--shape (plist-get (car groups) :children))
                   '(("src" "a.el"))))
    (should (equal (diffwalk-test--shape (plist-get (cadr groups) :children))
                   '(("src" "b.el"))))))

(ert-deftest diffwalk-test-build-groups-carry-their-subtree-counts ()
  "A folded group still says how much is under it."
  (let ((group (car (diffwalk-build
                     '((:file "a.el" :group "Staged" :added 3 :deleted 1)
                       (:file "b.el" :group "Staged" :added 2 :deleted 0))
                     "/tmp/wt"))))
    (should (equal (list (plist-get group :added) (plist-get group :deleted))
                   '(5 1)))))

(ert-deftest diffwalk-test-build-groups-tag-every-node-under-them ()
  "A node's key is its path, and two groups hold the same paths."
  (let* ((diffwalk-collapse-dirs nil)
         (group (car (diffwalk-build '((:file "src/a.el" :group "Staged"))
                                     "/tmp/wt")))
         (dir (car (plist-get group :children)))
         (file (car (plist-get dir :children))))
    (should (equal (plist-get dir :name) "src"))
    (should (equal (plist-get dir :group) "Staged"))
    (should (equal (plist-get file :group) "Staged"))))

(ert-deftest diffwalk-test-build-stays-flat-without-a-group ()
  "A diff buffer's files have none, and grow no group node for it."
  (should (equal (diffwalk-test--shape
                  (diffwalk-build '((:file "a.el" :group nil)) "/tmp/wt"))
                 '("a.el"))))

(ert-deftest diffwalk-test-buffer-source-reads-the-groups-when-there-are-any ()
  "The source answers the same way for either buffer; the shape differs."
  (diffwalk-test--with-groups ""
      (list (diffwalk-test--group
             'staged "x"
             (list (diffwalk-test--washed "a.el" :source nil :binary nil
                                          :header "" :start 1 :end 1))))
    (let ((files (diffwalk-source-files
                  (diffwalk-buffer-source buffer "/tmp/wt"))))
      (should (equal (mapcar (lambda (f) (plist-get f :group)) files)
                     '("Staged"))))))

(ert-deftest diffwalk-core-test-node-side-of-a-deletion-is-the-old-one ()
  "A deleted file is in the base and nowhere else."
  (should (eq (diffwalk-node-side '(:file "a.el" :status "D")) 'old)))

(ert-deftest diffwalk-core-test-node-side-of-everything-else-is-new ()
  "Modified, added, untracked: the version you edit."
  (dolist (status '("M" "A" "R" "?" nil))
    (should (eq (diffwalk-node-side (list :file "a.el" :status status)) 'new))))

(ert-deftest diffwalk-core-test-other-side-flips ()
  "Only two sides, so the other one is the other one."
  (should (eq (diffwalk-other-side 'old) 'new))
  (should (eq (diffwalk-other-side 'new) 'old)))

(provide 'diffwalk-core-test)
;;; diffwalk-core-test.el ends here
