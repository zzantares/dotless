;;; nitpick-test.el --- Tests for nitpick -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic ERT suite: no network, no `gh', no magit, no forge.  Stubs stand in
;; for the process boundary and record what would have been sent, so the tests
;; assert on the GraphQL query and variables rather than on a live PR.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'nitpick)
(require 'nitpick-tree)
(require 'diffwalk-core)
(require 'nitpick-patch)
(require 'nitpick-pr)
(require 'nitpick-org)
(require 'ox-nitpick)
(require 'nitpick-forge)
(require 'nitpick-drift)

;;;; Stub helper

(defun nitpick-test--call-with-stubs (stubs thunk)
  "Install STUBS, an alist of (SYMBOL . FUNCTION), around THUNK.
Symbols that were unbound are made unbound again afterwards, so stubbing
magit or forge does not leave definitions behind."
  (let ((saved (mapcar (lambda (s)
                         (cons (car s)
                               (and (fboundp (car s)) (symbol-function (car s)))))
                       stubs)))
    (unwind-protect
        (progn (dolist (s stubs) (fset (car s) (cdr s)))
               (funcall thunk))
      (dolist (s saved)
        (if (cdr s) (fset (car s) (cdr s)) (fmakunbound (car s)))))))

(defmacro nitpick-test--with-stubs (bindings &rest body)
  "Evaluate BODY with BINDINGS, a list of (SYMBOL FUNCTION), installed."
  (declare (indent 1) (debug ((&rest (symbolp form)) body)))
  `(nitpick-test--call-with-stubs
    (list ,@(mapcar (lambda (b) `(cons ',(car b) ,(cadr b))) bindings))
    (lambda () ,@body)))

(defvar nitpick-test--payload nil
  "Stdin handed to the last stubbed `call-process-region'.")

(defun nitpick-test--stdin-stub (exit json)
  "Return a `call-process-region' stub answering JSON and exiting with EXIT."
  (lambda (beg end _program &optional _delete buffer &rest _args)
    (setq nitpick-test--payload (buffer-substring-no-properties beg end))
    (when (bufferp buffer)
      (with-current-buffer buffer (insert json)))
    exit))

(defun nitpick-test--process-stub (exit json)
  "Return a `call-process' stub answering JSON and exiting with EXIT."
  (lambda (_program &optional _infile destination &rest _args)
    (when (bufferp destination)
      (with-current-buffer destination (insert json)))
    exit))

(defun nitpick-test--messaged (thunk)
  "Return what THUNK reported through `message\=', as one string."
  (let ((inhibit-message t))
    (with-temp-buffer
      (let ((standard-output (current-buffer))
            (message-log-max nil))
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (insert (apply #'format fmt args)))))
          (funcall thunk)))
      (buffer-string))))

(defun nitpick-test--recorder (result)
  "Return a `nitpick--graphql' stub that records into a cons and returns RESULT."
  (let ((cell (cons nil nil)))
    (cons cell (lambda (query variables)
                 (setcar cell query)
                 (setcdr cell variables)
                 result))))

;;;; `gh' resolution

(ert-deftest nitpick-test-gh-absolute-path-must-be-executable ()
  "An absolute `nitpick-gh-executable' is used only when it is executable."
  (let ((exe (make-temp-file "nitpick-gh")))
    (unwind-protect
        (let ((nitpick-gh-executable exe))
          (set-file-modes exe #o755)
          (should (equal (nitpick--gh) exe))
          (set-file-modes exe #o644)
          (should-error (nitpick--gh) :type 'user-error))
      (delete-file exe))))

(ert-deftest nitpick-test-gh-relative-name-goes-through-path ()
  (nitpick-test--with-stubs
      ((executable-find (lambda (n &rest _) (and (equal n "gh") "/usr/bin/gh"))))
    (let ((nitpick-gh-executable "gh"))
      (should (equal (nitpick--gh) "/usr/bin/gh")))))

(ert-deftest nitpick-test-gh-missing-signals-user-error ()
  "A missing CLI is a user error, not a crash inside `call-process'."
  (nitpick-test--with-stubs
      ((executable-find (lambda (&rest _) nil)))
    (let ((nitpick-gh-executable "not-on-path"))
      (should-error (nitpick--gh) :type 'user-error))))

;;;; GraphQL transport

(ert-deftest nitpick-test-graphql-returns-the-data-alist ()
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region
        (nitpick-test--stdin-stub 0 "{\"data\":{\"node\":{\"id\":\"R_1\"}}}")))
    (let ((data (nitpick--graphql "query{}" nil)))
      (should (equal (alist-get 'id (alist-get 'node data)) "R_1")))))

(ert-deftest nitpick-test-graphql-sends-query-and-variables-on-stdin ()
  (setq nitpick-test--payload nil)
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region (nitpick-test--stdin-stub 0 "{\"data\":{}}")))
    (nitpick--graphql "query($x:ID!){ node(id:$x){ id } }" '((x . "PR_1"))))
  (let ((sent (json-parse-string nitpick-test--payload :object-type 'alist)))
    (should (equal (alist-get 'query sent) "query($x:ID!){ node(id:$x){ id } }"))
    (should (equal (alist-get 'x (alist-get 'variables sent)) "PR_1"))))

(ert-deftest nitpick-test-graphql-reports-the-forge-error-message ()
  "A GraphQL `errors' array must surface its message, not the raw buffer."
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region
        (nitpick-test--stdin-stub
         1 "{\"errors\":[{\"message\":\"Could not resolve to a node\"}]}")))
    (let ((err (should-error (nitpick--graphql "q" nil))))
      (should (string-match-p "Could not resolve to a node"
                              (error-message-string err))))))

(ert-deftest nitpick-test-graphql-signals-on-unparseable-output ()
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region (nitpick-test--stdin-stub 1 "gh: command failed")))
    (should-error (nitpick--graphql "q" nil))))

(ert-deftest nitpick-test-graphql-does-not-leak-its-buffer ()
  "The work buffer is killed on the success and the failure path alike."
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region (nitpick-test--stdin-stub 0 "{\"data\":{}}")))
    (nitpick--graphql "q" nil))
  (should-not (get-buffer " *nitpick-graphql*"))
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process-region (nitpick-test--stdin-stub 1 "boom")))
    (ignore-errors (nitpick--graphql "q" nil)))
  (should-not (get-buffer " *nitpick-graphql*")))

;;;; PR context

(ert-deftest nitpick-test-pr-ctx-parses-gh-json ()
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process
        (nitpick-test--process-stub
         0 (concat "{\"id\":\"PR_1\",\"number\":97,"
                   "\"baseRefName\":\"master\",\"headRefOid\":\"abc123\"}"))))
    (let ((ctx (nitpick--pr-ctx "/tmp")))
      (should (equal (alist-get 'id ctx) "PR_1"))
      (should (equal (alist-get 'number ctx) 97))
      (should (equal (alist-get 'base ctx) "master"))
      (should (equal (alist-get 'head ctx) "abc123")))))

(ert-deftest nitpick-test-pr-ctx-errors-without-an-open-pr ()
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process (nitpick-test--process-stub 1 "no pull requests found")))
    (should-error (nitpick--pr-ctx "/tmp"))))

(ert-deftest nitpick-test-pr-ctx-does-not-leak-its-buffer ()
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (call-process (nitpick-test--process-stub 1 "nope")))
    (ignore-errors (nitpick--pr-ctx "/tmp")))
  (should-not (get-buffer " *nitpick-pr-view*")))

;;;; Pending review discovery

(ert-deftest nitpick-test-pending-review-returns-the-first-node ()
  (nitpick-test--with-stubs
      ((nitpick--graphql
        (lambda (&rest _)
          '((node . ((reviews . ((nodes . (((id . "PRR_1")) ((id . "PRR_2"))))))))))))
    (should (equal (nitpick--pending-review "PR_1") "PRR_1"))))

(ert-deftest nitpick-test-pending-review-nil-when-none ()
  (nitpick-test--with-stubs
      ((nitpick--graphql (lambda (&rest _) '((node . ((reviews . ((nodes . nil))))))))) 
    (should-not (nitpick--pending-review "PR_1"))))

(ert-deftest nitpick-test-ensure-review-reuses-a-pending-review ()
  "Reusing must not issue a mutation: GitHub allows only one pending review."
  (let ((mutations 0))
    (nitpick-test--with-stubs
        ((nitpick--pending-review (lambda (_) "PRR_existing"))
         (nitpick--graphql (lambda (&rest _) (cl-incf mutations) nil)))
      (should (equal (nitpick--ensure-review "PR_1" "sha") "PRR_existing"))
      (should (= mutations 0)))))

(ert-deftest nitpick-test-ensure-review-creates-one-pinned-to-head ()
  (let* ((rec (nitpick-test--recorder
               '((addPullRequestReview . ((pullRequestReview . ((id . "PRR_new"))))))))
         (cell (car rec)))
    (nitpick-test--with-stubs
        ((nitpick--pending-review (lambda (_) nil))
         (nitpick--graphql (cdr rec)))
      (should (equal (nitpick--ensure-review "PR_1" "deadbeef") "PRR_new"))
      (should (string-match-p "addPullRequestReview" (car cell)))
      (should (equal (alist-get 'oid (cdr cell)) "deadbeef")))))

;;;; Draft threads

(ert-deftest nitpick-test-add-thread-single-line-omits-start-line ()
  (let* ((rec (nitpick-test--recorder nil))
         (cell (car rec)))
    (nitpick-test--with-stubs ((nitpick--graphql (cdr rec)))
      (nitpick--add-thread "PRR_1" "a/b.el" 42 nil "hi")
      (should-not (string-match-p "startLine" (car cell)))
      (should (equal (alist-get 'l (cdr cell)) 42))
      (should-not (assq 's (cdr cell))))))

(ert-deftest nitpick-test-add-thread-range-sends-start-line ()
  (let* ((rec (nitpick-test--recorder nil))
         (cell (car rec)))
    (nitpick-test--with-stubs ((nitpick--graphql (cdr rec)))
      (nitpick--add-thread "PRR_1" "a/b.el" 42 40 "hi")
      (should (string-match-p "startLine:\\$s" (car cell)))
      (should (equal (alist-get 's (cdr cell)) 40))
      (should (equal (alist-get 'l (cdr cell)) 42)))))

(ert-deftest nitpick-test-add-thread-collapses-a-degenerate-range ()
  "A one-line region is a single-line comment, not a 42..42 range."
  (let* ((rec (nitpick-test--recorder nil))
         (cell (car rec)))
    (nitpick-test--with-stubs ((nitpick--graphql (cdr rec)))
      (nitpick--add-thread "PRR_1" "a/b.el" 42 42 "hi")
      (should-not (string-match-p "startLine" (car cell)))
      (should-not (assq 's (cdr cell))))))

;;;; Comment composer

(defun nitpick-test--in-file-buffer (fn)
  "Call FN with (DIR FILE) inside a buffer visiting a file under a temp DIR."
  (let* ((dir (make-temp-file "nitpick-repo" t))
         (file (expand-file-name "src/thing.el" dir))
         buf)
    (unwind-protect
        (progn
          (make-directory (file-name-directory file) t)
          (with-temp-file file (insert "line1\nline2\nline3\n"))
          (setq buf (find-file-noselect file))
          (with-current-buffer buf (funcall fn dir file)))
      (when (buffer-live-p buf)
        (with-current-buffer buf (set-buffer-modified-p nil))
        (kill-buffer buf))
      (delete-directory dir t))))

(ert-deftest nitpick-test-comment-targets-the-current-line ()
  (nitpick-test--in-file-buffer
   (lambda (dir _file)
     (nitpick-test--with-stubs
         ((nitpick--gh (lambda () "/bin/true"))
          (magit-toplevel (lambda (&rest _) dir))
          (magit-file-relative-name (lambda (&rest _) "src/thing.el"))
          (pop-to-buffer (lambda (&rest _) nil)))
       (goto-char (point-min))
       (forward-line 1)
       (nitpick-gh-comment (line-beginning-position) (line-end-position))
       (with-current-buffer "*nitpick-comment*"
         (should (equal (alist-get 'path nitpick--comment-ctx) "src/thing.el"))
         (should (equal (alist-get 'line nitpick--comment-ctx) 2))
         (should-not (alist-get 'start-line nitpick--comment-ctx)))))))

(ert-deftest nitpick-test-comment-region-ending-at-bol-drops-the-last-line ()
  "Selecting lines 1-2 leaves point at the start of line 3; that is not line 3."
  (nitpick-test--in-file-buffer
   (lambda (dir _file)
     (nitpick-test--with-stubs
         ((nitpick--gh (lambda () "/bin/true"))
          (magit-toplevel (lambda (&rest _) dir))
          (magit-file-relative-name (lambda (&rest _) "src/thing.el"))
          (pop-to-buffer (lambda (&rest _) nil)))
       (let ((beg (point-min))
             (end (save-excursion (goto-char (point-min)) (forward-line 2) (point))))
         (nitpick-gh-comment beg end))
       (with-current-buffer "*nitpick-comment*"
         (should (equal (alist-get 'start-line nitpick--comment-ctx) 1))
         (should (equal (alist-get 'line nitpick--comment-ctx) 2)))))))

(ert-deftest nitpick-test-comment-refuses-an-unsaved-buffer ()
  "Line numbers are meaningless against the PR head if the buffer is dirty."
  (nitpick-test--in-file-buffer
   (lambda (dir _file)
     (nitpick-test--with-stubs
         ((nitpick--gh (lambda () "/bin/true"))
          (magit-toplevel (lambda (&rest _) dir))
          (magit-file-relative-name (lambda (&rest _) "src/thing.el")))
       (goto-char (point-max))
       (insert "dirty\n")
       (should-error (nitpick-gh-comment (point-min) (point-max)) :type 'user-error)))))

(ert-deftest nitpick-test-comment-refuses-a-non-file-buffer ()
  (nitpick-test--with-stubs ((nitpick--gh (lambda () "/bin/true")))
    (with-temp-buffer
      (should-error (nitpick-gh-comment (point-min) (point-max)) :type 'user-error))))

;;;; Diff-buffer targets

(defun nitpick-test--in-hunk (text from to fn &optional combined)
  "Call FN with a fake hunk section over TEXT, in a buffer holding TEXT.
TEXT is a hunk body, one diff line per line; FROM and TO are its header's
`(START LEN)' ranges.  `nitpick--oref' reads the section as an alist, so the
suite never needs magit's classes.  COMBINED fills the slot of that name."
  (with-temp-buffer
    (insert text)
    (let ((section `((type . hunk)
                     (combined . ,combined)
                     (content . ,(point-min))
                     (end . ,(point-max))
                     (from-range . ,from)
                     (to-range . ,to)
                     (parent . ((value . "src/thing.el"))))))
      (nitpick-test--with-stubs
          ((nitpick--oref (lambda (obj slot) (alist-get slot obj))))
        (funcall fn section)))))

(defconst nitpick-test--hunk
  (concat " keep\n"
          "-gone\n"
          "+added\n"
          "+also added\n"
          " tail\n")
  "A hunk body of @@ -10,3 +10,4 @@: context, a removal, two additions, context.")

(ert-deftest nitpick-test-hunk-body-numbers-both-sides ()
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (should (equal (mapcar #'cdr (nitpick--hunk-body section))
                    '((?\s 10 10) (?- nil 11) (?+ 11 nil) (?+ 12 nil)
                      (?\s 13 12)))))))

(ert-deftest nitpick-test-hunk-body-skips-the-no-newline-marker ()
  "`\\ No newline at end of file' belongs to neither side, so it counts on neither."
  (nitpick-test--in-hunk
   (concat "+added\n\\ No newline at end of file\n+last\n") '(10 0) '(10 2)
   (lambda (section)
     (should (equal (mapcar (lambda (l) (nth 2 l)) (nitpick--hunk-body section))
                    '(10 11))))))

(ert-deftest nitpick-test-hunk-selection-spans-the-added-lines ()
  "The whole hunk, with no region: the additions, not the context around them."
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (should (equal (nitpick--hunk-selection section nil nil) '("RIGHT" 11 12))))))

(ert-deftest nitpick-test-hunk-selection-of-a-removal-is-the-base-side ()
  (nitpick-test--in-hunk
   (concat " keep\n-gone\n-also gone\n") '(10 3) '(10 1)
   (lambda (section)
     (should (equal (nitpick--hunk-selection section nil nil) '("LEFT" 11 12))))))

(ert-deftest nitpick-test-hunk-selection-of-context-only-is-the-pr-side ()
  "A selection with nothing changed in it still has lines the forge knows."
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (let ((beg (point-min))
           (end (save-excursion (goto-char (point-min)) (line-end-position))))
       (should (equal (nitpick--hunk-selection section beg end) '("RIGHT" 10 10)))))))

(ert-deftest nitpick-test-hunk-selection-narrows-to-the-region ()
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (let ((beg (save-excursion (goto-char (point-min)) (forward-line 3) (point)))
           (end (save-excursion (goto-char (point-min)) (forward-line 4) (point))))
       ;; the second addition only: an end at the beginning of a line stops
       ;; before it
       (should (equal (nitpick--hunk-selection section beg end) '("RIGHT" 12 12)))))))

(ert-deftest nitpick-test-hunk-target-carries-the-path-and-the-side ()
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (nitpick-test--with-stubs
         ((magit-toplevel (lambda (&rest _) "/repo"))
          (magit-git-success (lambda (&rest _) t)))
       (let ((target (nitpick--hunk-target section nil nil)))
         (should (equal (alist-get 'path target) "src/thing.el"))
         (should (equal (alist-get 'side target) "RIGHT"))
         (should (equal (alist-get 'start-line target) 11))
         (should (equal (alist-get 'line target) 12)))))))

(ert-deftest nitpick-test-hunk-target-collapses-a-single-line-hunk ()
  (nitpick-test--in-hunk
   "+added\n" '(10 0) '(10 1)
   (lambda (section)
     (nitpick-test--with-stubs
         ((magit-toplevel (lambda (&rest _) "/repo"))
          (magit-git-success (lambda (&rest _) t)))
       (let ((target (nitpick--hunk-target section nil nil)))
         (should (equal (alist-get 'line target) 10))
         (should-not (alist-get 'start-line target)))))))

(ert-deftest nitpick-test-hunk-target-refuses-an-uncommitted-file ()
  "The new side of the diff is the worktree; dirty, its lines are not the PR's."
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (nitpick-test--with-stubs
         ((magit-toplevel (lambda (&rest _) "/repo"))
          (magit-git-success (lambda (&rest _) nil)))
       (should-error (nitpick--hunk-target section nil nil) :type 'user-error)))))

(ert-deftest nitpick-test-hunk-target-refuses-a-combined-diff ()
  (nitpick-test--in-hunk
   nitpick-test--hunk '((10 3) (10 3)) '(10 4)
   (lambda (section)
     (should-error (nitpick--hunk-target section nil nil) :type 'user-error))
   t))

(ert-deftest nitpick-test-hunk-at-point-ignores-the-status-buffer ()
  "A magit status hunk is the worktree's, so it is not a target."
  (nitpick-test--with-stubs ((magit-current-section (lambda () '((type . hunk)))))
    (with-temp-buffer
      (should-not (nitpick--diff-hunk-at-point)))))

(ert-deftest nitpick-test-comment-in-a-diff-buffer-needs-a-hunk ()
  "Point on a file heading is in the diff but on no line of it."
  (nitpick-test--with-stubs
      ((nitpick--gh (lambda () "/bin/true"))
       (nitpick--diff-buffer-p (lambda () t))
       (nitpick--diff-hunk-at-point (lambda () nil)))
    (with-temp-buffer
      (should-error (nitpick-gh-comment) :type 'user-error))))

(ert-deftest nitpick-test-comment-targets-the-hunk-at-point ()
  (nitpick-test--in-hunk
   nitpick-test--hunk '(10 3) '(10 4)
   (lambda (section)
     (nitpick-test--with-stubs
         ((nitpick--gh (lambda () "/bin/true"))
          (nitpick--diff-hunk-at-point (lambda () section))
          (magit-toplevel (lambda (&rest _) "/repo"))
          (magit-git-success (lambda (&rest _) t))
          (pop-to-buffer (lambda (&rest _) nil)))
       (nitpick-gh-comment)
       (with-current-buffer "*nitpick-comment*"
         (should (equal (alist-get 'path nitpick--comment-ctx) "src/thing.el"))
         (should (equal (alist-get 'side nitpick--comment-ctx) "RIGHT"))
         (should (equal (alist-get 'start-line nitpick--comment-ctx) 11))
         (should (equal (alist-get 'line nitpick--comment-ctx) 12)))))))

(ert-deftest nitpick-test-comment-add-sends-the-targets-side ()
  (let* ((rec (nitpick-test--recorder '((node . nil))))
         (cell (car rec)))
    (nitpick-test--with-stubs
        ((nitpick--graphql (cdr rec))
         (nitpick--pr-ctx (lambda (&rest _) '((id . "PR_1") (number . 7)
                                              (head . "deadbeef"))))
         (nitpick--ensure-review (lambda (&rest _) "PRR_1"))
         (shell-command-to-string (lambda (&rest _) "deadbeef\n"))
         (quit-window (lambda (&rest _) nil)))
      (with-temp-buffer
        (setq nitpick--comment-ctx
              (list (cons 'root default-directory) (cons 'path "src/thing.el")
                    (cons 'line 12) (cons 'start-line 11) (cons 'side "LEFT")))
        (insert "on the base side")
        (nitpick-gh--comment-add))
      (should (equal (alist-get 'd (cdr cell)) "LEFT"))
      (should (equal (alist-get 's (cdr cell)) 11)))))

;;;; Submit

(ert-deftest nitpick-test-submit-maps-events-to-the-graphql-enum ()
  (dolist (case '((approve . "APPROVE")
                  (request-changes . "REQUEST_CHANGES")
                  (comment . "COMMENT")
                  (nil . "COMMENT")))
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp"))
         (nitpick--pr-ctx (lambda (&rest _) '((id . "PR_1") (number . 97))))
         (nitpick--pending-review (lambda (_) "PRR_1"))
         (pop-to-buffer (lambda (&rest _) nil)))
      (nitpick-gh-submit (car case))
      (with-current-buffer "*nitpick-submit*"
        (should (equal (alist-get 'event nitpick--submit-ctx) (cdr case)))))))

(ert-deftest nitpick-test-submit-errors-without-a-pending-review ()
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) "/tmp"))
       (nitpick--pr-ctx (lambda (&rest _) '((id . "PR_1") (number . 97))))
       (nitpick--pending-review (lambda (_) nil)))
    (should-error (nitpick-gh-submit 'approve) :type 'user-error)))

(ert-deftest nitpick-test-submit-send-omits-an-empty-body ()
  "GitHub rejects an empty body string; the variable must be absent instead."
  (let* ((rec (nitpick-test--recorder
               '((submitPullRequestReview
                  . ((pullRequestReview . ((url . "https://example/1")
                                           (state . "APPROVED"))))))))
         (cell (car rec)))
    (nitpick-test--with-stubs
        ((nitpick--graphql (cdr rec))
         (quit-window (lambda (&rest _) nil)))
      (with-temp-buffer
        (setq nitpick--submit-ctx
              '((root . "/tmp") (review . "PRR_1") (event . "APPROVE") (number . 97)))
        (insert "   \n  ")
        (nitpick-gh--submit-send))
      (should (equal (alist-get 'e (cdr cell)) "APPROVE"))
      (should (equal (alist-get 'r (cdr cell)) "PRR_1"))
      (should-not (assq 'b (cdr cell))))))

(ert-deftest nitpick-test-submit-send-passes-a-trimmed-body ()
  (let* ((rec (nitpick-test--recorder
               '((submitPullRequestReview
                  . ((pullRequestReview . ((url . "https://example/1")
                                           (state . "COMMENTED"))))))))
         (cell (car rec)))
    (nitpick-test--with-stubs
        ((nitpick--graphql (cdr rec))
         (quit-window (lambda (&rest _) nil)))
      (with-temp-buffer
        (setq nitpick--submit-ctx
              '((root . "/tmp") (review . "PRR_1") (event . "COMMENT") (number . 97)))
        (insert "\n  looks good  \n")
        (nitpick-gh--submit-send))
      (should (equal (alist-get 'b (cdr cell)) "looks good")))))

;;;; Forge integration

(ert-deftest nitpick-test-forge-mode-adds-and-removes-its-advice ()
  (nitpick-test--with-stubs
      ((forge-approve-pullreq (lambda (&rest _) 'native))
       (forge-request-changes (lambda (&rest _) 'native)))
    (unwind-protect
        (progn
          (nitpick-forge-mode 1)
          (should (advice-member-p #'nitpick--forge-approve-advice
                                   'forge-approve-pullreq))
          (should (advice-member-p #'nitpick--forge-request-changes-advice
                                   'forge-request-changes))
          (nitpick-forge-mode -1)
          (should-not (advice-member-p #'nitpick--forge-approve-advice
                                       'forge-approve-pullreq))
          (should-not (advice-member-p #'nitpick--forge-request-changes-advice
                                       'forge-request-changes)))
      (nitpick-forge-mode -1))))

(ert-deftest nitpick-test-forge-falls-back-to-native-without-drafts ()
  "With no pending review, Forge's own body-only review must still work."
  (let (called)
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp"))
         (nitpick--pr-ctx (lambda (&rest _) '((id . "PR_1") (number . 1))))
         (nitpick--pending-review (lambda (_) nil))
         (nitpick-gh-submit (lambda (&rest _) (setq called 'batched))))
      (nitpick--maybe-submit-via-forge
       'approve (lambda (&rest _) (setq called 'native)) nil)
      (should (eq called 'native)))))

(ert-deftest nitpick-test-forge-routes-to-the-batch-submitter-with-drafts ()
  (let (called)
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp"))
         (nitpick--pr-ctx (lambda (&rest _) '((id . "PR_1") (number . 1))))
         (nitpick--pending-review (lambda (_) "PRR_1"))
         (nitpick-gh-submit (lambda (&rest _) (setq called 'batched))))
      (nitpick--maybe-submit-via-forge
       'approve (lambda (&rest _) (setq called 'native)) nil)
      (should (eq called 'batched)))))

(ert-deftest nitpick-test-forge-falls-back-outside-a-repository ()
  (let (called)
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) nil))
         (nitpick-gh-submit (lambda (&rest _) (setq called 'batched))))
      (nitpick--maybe-submit-via-forge
       'approve (lambda (&rest _) (setq called 'native)) nil)
      (should (eq called 'native)))))

;;;; diff-hl whole-line highlighting

;; diff-hl is not in scope at build time: nitpick.el only declares these two
;; variables special, so give them a dynamic binding to fake.
(defvar diff-hl-reference-revision nil)
(defvar diff-hl-highlight-function nil)
(defvar diff-hl-highlight-reference-function nil)

(defmacro nitpick-test--with-diff-hl (&rest body)
  "Run BODY with diff-hl's two highlight slots bound to recording stubs.
diff-hl is not in scope at build time, so the slots and the functions they
hold are faked; the suite asserts on the overlays nitpick produces."
  (declare (indent 0))
  `(let ((diff-hl-highlight-function 'nitpick-test--inner-working)
         (diff-hl-highlight-reference-function 'nitpick-test--inner-reference)
         (nitpick-diff-hl--saved nil)
         (nitpick-diff-hl--pointed nil)
         (nitpick-diff-hl-line-mode nil)
         (nitpick-test--inner-calls nil))
     (nitpick-test--with-stubs
         ((nitpick-test--inner-working
           (lambda (&rest args) (push (cons 'working args) nitpick-test--inner-calls)))
          (nitpick-test--inner-reference
           (lambda (&rest args) (push (cons 'reference args) nitpick-test--inner-calls)))
          (diff-hl-update (lambda () nil)))
       ,@body)))

(defvar nitpick-test--inner-calls nil
  "Calls recorded by the stubbed diff-hl highlight functions.")

(defun nitpick-test--line-overlay (line)
  "Return a zero-width overlay at the start of LINE, as diff-hl makes one."
  (goto-char (point-min))
  (forward-line (1- line))
  (make-overlay (point) (point)))

(defmacro nitpick-test--in-buffer (&rest body)
  "Run BODY in a three-line temp buffer."
  (declare (indent 0))
  `(with-temp-buffer
     (insert "alpha\nbeta\ngamma\n")
     ,@body))

(ert-deftest nitpick-test-diff-hl-paints-the-whole-line ()
  (nitpick-test--in-buffer
    (let ((ovl (nitpick-test--line-overlay 2)))
      (nitpick-diff-hl--paint-line ovl 'insert)
      ;; the span covers "beta" and its newline, so an `:extend' face reaches
      ;; the window edge
      (should (equal (buffer-substring-no-properties
                      (overlay-start ovl) (overlay-end ovl))
                     "beta\n"))
      (should (eq (overlay-get ovl 'face) 'nitpick-diff-hl-line-insert))
      (should (eq (overlay-get ovl 'priority) nitpick-diff-hl-line-priority)))))

(ert-deftest nitpick-test-diff-hl-paints-a-change-with-the-change-face ()
  (nitpick-test--in-buffer
    (let ((ovl (nitpick-test--line-overlay 1)))
      (nitpick-diff-hl--paint-line ovl 'change)
      (should (eq (overlay-get ovl 'face) 'nitpick-diff-hl-line-change)))))

(ert-deftest nitpick-test-diff-hl-leaves-deletions-to-the-fringe ()
  (nitpick-test--in-buffer
    (let ((ovl (nitpick-test--line-overlay 2)))
      ;; nothing was removed from the line the overlay sits on, so it must not
      ;; be painted, and must stay zero-width
      (nitpick-diff-hl--paint-line ovl 'delete)
      (should-not (overlay-get ovl 'face))
      (should (= (overlay-start ovl) (overlay-end ovl))))))

(ert-deftest nitpick-test-diff-hl-clears-a-recycled-overlay ()
  (nitpick-test--in-buffer
    (let ((ovl (nitpick-test--line-overlay 2)))
      (nitpick-diff-hl--paint-line ovl 'insert)
      (nitpick-diff-hl--paint-line ovl 'delete)
      (should-not (overlay-get ovl 'face)))))

(ert-deftest nitpick-test-diff-hl-last-line-without-a-newline ()
  (with-temp-buffer
    (insert "alpha\nomega")
    (let ((ovl (nitpick-test--line-overlay 2)))
      (nitpick-diff-hl--paint-line ovl 'insert)
      (should (= (overlay-end ovl) (point-max))))))

(ert-deftest nitpick-test-diff-hl-line-mode-swaps-both-slots ()
  (nitpick-test--with-diff-hl
    (nitpick-diff-hl-line-mode 1)
    (should (eq diff-hl-highlight-function #'nitpick-diff-hl-highlight-line))
    (should (eq diff-hl-highlight-reference-function
                #'nitpick-diff-hl-highlight-line-flat))))

(ert-deftest nitpick-test-diff-hl-line-mode-restores-both-slots ()
  (nitpick-test--with-diff-hl
    (nitpick-diff-hl-line-mode 1)
    (nitpick-diff-hl-line-mode 1)
    (nitpick-diff-hl-line-mode -1)
    (should (eq diff-hl-highlight-function 'nitpick-test--inner-working))
    (should (eq diff-hl-highlight-reference-function 'nitpick-test--inner-reference))
    (should-not nitpick-diff-hl--saved)))

(ert-deftest nitpick-test-diff-hl-line-mode-keeps-the-inner-highlighting ()
  (nitpick-test--with-diff-hl
    (nitpick-diff-hl-line-mode 1)
    (nitpick-test--in-buffer
      (let ((ovl (nitpick-test--line-overlay 2)))
        (funcall diff-hl-highlight-function ovl 'insert 'single)
        (funcall diff-hl-highlight-reference-function ovl 'insert 'single)
        (should (equal (mapcar #'car nitpick-test--inner-calls)
                       '(reference working)))
        (should (eq (overlay-get ovl 'face) 'nitpick-diff-hl-line-insert))))))

(defvar diff-hl-fringe-flat-bmp)
(defvar diff-hl-fringe-face-function)

(defvar diff-hl-spec-cache)

(ert-deftest nitpick-test-diff-hl-line-mode-forgets-cached-specs ()
  "diff-hl caches a fringe spec per change type and hands the same one back,
so the cache has to go when the bitmap a removal gets changes."
  (let ((diff-hl-spec-cache (make-hash-table :test 'equal)))
    (puthash '(delete nil left) "stale" diff-hl-spec-cache)
    (nitpick-test--with-diff-hl
      (nitpick-diff-hl-line-mode 1)
      (should (zerop (hash-table-count diff-hl-spec-cache)))
      (puthash '(delete nil left) "stale again" diff-hl-spec-cache)
      (nitpick-diff-hl-line-mode -1)
      (should (zerop (hash-table-count diff-hl-spec-cache))))))

(ert-deftest nitpick-test-diff-hl-removals-get-a-visible-bitmap ()
  "A removal has no line background to be seen by, so it needs the fringe."
  (nitpick-test--with-diff-hl
    (let ((diff-hl-fringe-flat-bmp 'diff-hl-bmp-empty)
          (nitpick-diff-hl-delete-bmp 'zz-visible)
          seen)
      (nitpick-test--with-stubs
          ((diff-hl-highlight-on-fringe-flat
            (lambda (&rest _) (push diff-hl-fringe-flat-bmp seen))))
        (nitpick-test--in-buffer
          (let ((ovl (nitpick-test--line-overlay 2)))
            (nitpick-diff-hl-highlight-line-flat ovl 'delete 'single)
            (nitpick-diff-hl-highlight-line-flat ovl 'insert 'single))))
      ;; the removal is drawn with the visible one, the rest stay flat
      (should (equal seen '(diff-hl-bmp-empty zz-visible))))))

(ert-deftest nitpick-test-diff-hl-removals-carry-their-own-colour ()
  "`diff-hl-delete' is colourless in plenty of themes, so the marker brings
its own face rather than inheriting whatever the fringe paints with."
  (nitpick-test--with-diff-hl
    (let (seen)
      (nitpick-test--with-stubs
          ((diff-hl-highlight-on-fringe-flat
            (lambda (&rest _)
              (push (funcall diff-hl-fringe-face-function 'delete nil) seen))))
        (nitpick-test--in-buffer
          (let ((ovl (nitpick-test--line-overlay 2))
                (diff-hl-fringe-face-function #'ignore))
            (nitpick-diff-hl-highlight-line-flat ovl 'delete 'single)
            ;; and a change is left to diff-hl's own face function
            (nitpick-diff-hl-highlight-line-flat ovl 'change 'single))))
      (should (equal seen '(nil nitpick-diff-hl-delete))))))

(defmacro nitpick-test--with-set-base (&rest body)
  "Run BODY with `nitpick-diff-hl-set-base' stubbed down to its own logic.
Magit, diff-hl and the project are faked; `nitpick-diff-hl--bases' starts empty."
  (declare (indent 0))
  `(nitpick-test--with-diff-hl
     (let ((nitpick-diff-hl--bases nil)
           (nitpick-test--pointed-at nil))
       (nitpick-test--with-stubs
           ((magit-toplevel (lambda (&optional _) "/tmp/wt/"))
            (magit-git-string (lambda (&rest _) "cafe1234"))
            (magit-rev-abbrev (lambda (_) "cafe123"))
            (project-current (lambda (&optional _ _) '(transient . "/tmp/wt/")))
            (diff-hl-set-reference-rev-in-project-internal
             (lambda (rev _proj) (setq nitpick-test--pointed-at rev)))
            ;; the revision resolves; what diff-hl is pointed at is the
            ;; revision itself, so this only has to be non-nil
            (magit-rev-verify (lambda (_) "cafe1234")))
         ,@body))))

(defvar nitpick-test--pointed-at nil
  "Reference revision handed to the stubbed diff-hl.")

(defvar nitpick-test--merge-base-args nil
  "Arguments the stubbed `magit-git-string' last saw.")

(ert-deftest nitpick-test-diff-hl-set-base-leaves-the-line-mode-alone ()
  (nitpick-test--with-set-base
    (nitpick-diff-hl-line-mode -1)
    (nitpick-diff-hl-set-base "/tmp/wt/" "master")
    (should-not nitpick-diff-hl-line-mode)
    (nitpick-diff-hl-line-mode 1)
    (nitpick-diff-hl-set-base "/tmp/wt/" "master")
    (should nitpick-diff-hl-line-mode)
    (nitpick-diff-hl-line-mode -1)))

(ert-deftest nitpick-test-diff-hl-set-base-is-a-command ()
  (should (commandp 'nitpick-diff-hl-set-base)))

(ert-deftest nitpick-test-diff-hl-set-base-repaints-the-project ()
  "diff-hl's own update after a reference change paints nothing, so a repaint
of the project is scheduled on top of it."
  (nitpick-test--with-set-base
    (let (repainted)
      (nitpick-test--with-stubs
          ((nitpick-diff-hl--repaint (lambda (proj) (setq repainted (list proj)))))
        (nitpick-diff-hl-set-base "/tmp/wt/" "master")
        (should (equal repainted '((transient . "/tmp/wt/"))))))))

(ert-deftest nitpick-test-diff-hl-repaint-waits-for-the-command-to-return ()
  "The redraw runs from an idle timer, not inside the setting command."
  (let (timer-args)
    (nitpick-test--with-stubs
        ((run-with-idle-timer (lambda (&rest args) (setq timer-args args))))
      (nitpick-diff-hl--repaint nil)
      (should (equal (seq-take timer-args 2) '(0 nil)))
      (should (functionp (nth 2 timer-args))))))

(ert-deftest nitpick-test-diff-hl-repaint-updates-one-buffer-at-a-time ()
  "Synchronously: diff-hl's async diffs share two fixed buffer names, so
concurrent updates overwrite each other's results."
  (let ((painted (generate-new-buffer " *nitpick-test-painted*"))
        (scratch (generate-new-buffer " *nitpick-test-no-file*"))
        timer-fn seen)
    (unwind-protect
        (progn
          (with-current-buffer painted
            (setq buffer-file-name "/tmp/wt/painted.el")
            (setq-local diff-hl-mode t))
          (with-current-buffer scratch (setq-local diff-hl-mode t))
          (nitpick-test--with-stubs
              ((run-with-idle-timer (lambda (_ _ fn) (setq timer-fn fn)))
               (buffer-list (lambda (&optional _) (list painted scratch)))
               (diff-hl-update
                (lambda () (push (cons (buffer-name) diff-hl-update-async) seen))))
            (let ((diff-hl-update-async t))
              (nitpick-diff-hl--repaint nil)
              (funcall timer-fn))))
      (kill-buffer painted)
      (kill-buffer scratch))
    ;; the buffer with a file, with async off; the one without a file skipped
    (should (equal seen '((" *nitpick-test-painted*" . nil))))))

(ert-deftest nitpick-test-diff-hl-set-base-remembers-the-revision ()
  (nitpick-test--with-set-base
    (nitpick-diff-hl-set-base "/tmp/wt" "develop")
    ;; keyed by one spelling, so a root without the trailing slash still hits
    (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt/") "develop"))))

(ert-deftest nitpick-test-diff-hl-set-base-points-at-the-revision-itself ()
  "The default is `git diff REVISION': its tip, as typed, and no merge-base."
  (nitpick-test--with-set-base
    (nitpick-test--with-stubs
        ((magit-git-string
          (lambda (&rest args) (setq nitpick-test--merge-base-args args) "cafe1234")))
      (setq nitpick-test--merge-base-args nil)
      ;; no remote glued on: origin/master and master are different answers
      (nitpick-diff-hl-set-base "/tmp/wt/" "origin/master")
      (should (equal nitpick-test--pointed-at "origin/master"))
      (nitpick-diff-hl-set-base "/tmp/wt/" "master")
      (should (equal nitpick-test--pointed-at "master"))
      ;; and HEAD is just one of the revisions you can pick
      (nitpick-diff-hl-set-base "/tmp/wt/" "HEAD")
      (should (equal nitpick-test--pointed-at "HEAD"))
      ;; git was never asked for a merge-base along the way
      (should-not nitpick-test--merge-base-args))))

(ert-deftest nitpick-test-diff-hl-set-base-takes-three-dots-for-the-merge-base ()
  "The explicit case, spelled as git spells it."
  (nitpick-test--with-set-base
    (nitpick-test--with-stubs
        ((magit-git-string
          (lambda (&rest args) (setq nitpick-test--merge-base-args args) "cafe1234")))
      (nitpick-diff-hl-set-base "/tmp/wt/" "master...")
      (should (equal nitpick-test--merge-base-args '("merge-base" "master" "HEAD")))
      ;; and what diff-hl gets is the fork point, not the branch
      (should (equal nitpick-test--pointed-at "cafe1234")))))

(ert-deftest nitpick-test-diff-hl-set-base-remembers-the-three-dots ()
  "The prompt comes back with the range you asked for, not what it resolved to."
  (nitpick-test--with-set-base
    (nitpick-diff-hl-set-base "/tmp/wt/" "master...")
    (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt/") "master..."))))

;;;; Entry points

(ert-deftest nitpick-test-entry-points-are-commands ()
  (dolist (cmd '(nitpick-comment nitpick-list nitpick-submit
                 nitpick-refresh nitpick-cancel nitpick-browse))
    (should (commandp cmd))))

(ert-deftest nitpick-test-prefix-map-is-bound ()
  (should (eq (lookup-key nitpick-prefix-map "c") #'nitpick-comment))
  (should (eq (lookup-key nitpick-prefix-map "l") #'nitpick-list))
  (should (eq (lookup-key nitpick-prefix-map "s") #'nitpick-submit))
  (should (eq (lookup-key nitpick-prefix-map "f") #'nitpick-refresh))
  (should (eq (lookup-key nitpick-prefix-map "b") #'nitpick-diff-hl-set-base))
  (should (eq (lookup-key nitpick-prefix-map "H") #'nitpick-diff-hl-line-mode))
  (should (eq (lookup-key nitpick-prefix-map "t") #'nitpick-tree))
  (should (eq (lookup-key nitpick-prefix-map "p") #'nitpick-pr))
  (should (eq (lookup-key nitpick-prefix-map "r") #'nitpick-tree-range))
  (should (eq (lookup-key nitpick-prefix-map "d") #'nitpick-diff-buffer-file))
  (should (eq (lookup-key nitpick-prefix-map "o") #'nitpick-browse)))

;;;; Default bindings

(defun nitpick-test--call-with-prefix (prefix thunk)
  "Set `nitpick-keymap-prefix' to PREFIX around THUNK, restoring it after."
  (let ((saved nitpick-keymap-prefix))
    (unwind-protect
        (progn (customize-set-variable 'nitpick-keymap-prefix prefix)
               (funcall thunk))
      (customize-set-variable 'nitpick-keymap-prefix saved))))

(ert-deftest nitpick-test-default-prefix-reaches-the-commands ()
  (should (eq (keymap-lookup nitpick-mode-map "C-c v c") #'nitpick-comment)))

(ert-deftest nitpick-test-changing-the-prefix-moves-the-binding ()
  (nitpick-test--call-with-prefix
   "C-c R"
   (lambda ()
     (should (eq (keymap-lookup nitpick-mode-map "C-c R c") #'nitpick-comment))
     ;; the old prefix is gone rather than left behind alongside the new one.
     ;; Look the prefix itself up: a lookup of the full sequence answers with
     ;; the length of the part that matched, which is not nil.
     (should-not (keymap-lookup nitpick-mode-map "C-c v")))))

(ert-deftest nitpick-test-nil-prefix-binds-nothing ()
  (nitpick-test--call-with-prefix
   nil
   (lambda ()
     (should-not (keymap-lookup nitpick-mode-map "C-c v")))))

(ert-deftest nitpick-test-mode-is-off-until-enabled ()
  (should-not nitpick-mode))

;; `defvar' with no value marks a variable special only inside the file that
;; writes it, so the bindings below need their own declaration to be dynamic.
(defvar vc-git-diff-switches)

(ert-deftest nitpick-test-zero-context-forces-u0 ()
  "The switch diff-hl's parser assumes, which its own binding does not deliver."
  (let ((vc-git-diff-switches '("--histogram" "--stat" "-U5"))
        seen)
    (apply #'nitpick--zero-context
           (lambda (&rest _) (setq seen vc-git-diff-switches))
           '("f" Git))
    ;; -U0 first, the algorithm switch kept, the format ones dropped
    (should (equal seen '("-U0" "--histogram")))))

(ert-deftest nitpick-test-zero-context-survives-an-unset-switch-list ()
  "t and void both mean no list of switches; neither may leak into the call."
  (let ((vc-git-diff-switches t) seen)
    (apply #'nitpick--zero-context
           (lambda (&rest _) (setq seen vc-git-diff-switches))
           '("f" Git))
    (should (equal seen '("-U0")))))

(defun nitpick-test--zero-context-advised ()
  "The diff-hl functions currently carrying the zero-context advice."
  (seq-filter (lambda (entry)
                (advice-member-p #'nitpick--zero-context (cdr entry)))
              nitpick--diff-hl-diff-functions))

(ert-deftest nitpick-test-zero-context-mode-adds-and-removes-its-advice ()
  "Both functions, not just the one flydiff overrides away."
  (nitpick-test--with-stubs ((featurep (lambda (_) t)))
    (nitpick-diff-hl-zero-context-mode 1)
    (should (equal (nitpick-test--zero-context-advised)
                   nitpick--diff-hl-diff-functions))
    (nitpick-diff-hl-zero-context-mode -1)
    (should-not (nitpick-test--zero-context-advised))))

(ert-deftest nitpick-test-zero-context-mode-waits-for-each-feature ()
  "Advice added before a feature loads is listed but never runs, so the mode
defers one wrapping per feature instead."
  (let (deferred)
    (nitpick-test--with-stubs
        ((featurep (lambda (_) nil))
         (eval-after-load (lambda (file fn) (push (cons file fn) deferred))))
      (nitpick-diff-hl-zero-context-mode 1))
    (unwind-protect
        (progn
          (should (equal (sort (mapcar #'car deferred) #'string<)
                         (sort (mapcar #'car nitpick--diff-hl-diff-functions) #'string<)))
          (should-not (nitpick-test--zero-context-advised))
          ;; the loads arrive, and only then is each wrapped
          (dolist (d deferred) (funcall (cdr d)))
          (should (equal (nitpick-test--zero-context-advised)
                         nitpick--diff-hl-diff-functions)))
      (nitpick-diff-hl-zero-context-mode -1))))

(ert-deftest nitpick-test-zero-context-mode-turned-off-before-the-load-stays-off ()
  (let (deferred)
    (nitpick-test--with-stubs
        ((featurep (lambda (_) nil))
         (eval-after-load (lambda (file fn) (push (cons file fn) deferred))))
      (nitpick-diff-hl-zero-context-mode 1))
    (nitpick-diff-hl-zero-context-mode -1)
    (dolist (d deferred) (funcall (cdr d)))
    (should-not (nitpick-test--zero-context-advised))))

;;;; diff-hl: what the prompt suggests

(ert-deftest nitpick-test-suggested-base-prefers-the-remembered-revision ()
  "A revision already picked for this worktree wins, as picked; no forge call."
  (let ((nitpick-diff-hl--bases (list (cons "/tmp/wt/" "release/2.4"))))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) (error "should not reach the forge"))))
      (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt") "release/2.4")))))

(ert-deftest nitpick-test-suggested-base-uses-the-pr-base-when-there-is-one ()
  "A stacked or release-targeting PR gets its base from the forge, as the
remote has it - the forge diffs against the remote's copy, not a local branch."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) '((base . "feature/parent"))))
         (magit-main-branch (lambda () "master")))
      (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt")
                     "origin/feature/parent...")))))

(ert-deftest nitpick-test-suggested-base-of-a-pr-is-the-merge-base ()
  "`...\=', so the pane shows what the branch changed since it left its base -
the forge's own \"Files changed\" - and not what the base gained since."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) '((base . "main"))))
         (magit-main-branch (lambda () "main")))
      (should (string-suffix-p nitpick--merge-base-suffix
                               (nitpick-diff-hl--suggested-base "/tmp/wt"))))))

(ert-deftest nitpick-test-suggested-base-falls-back-to-the-default-branch ()
  "No open PR is not an error: the repository's default branch answers."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) (error "gh pr view failed")))
         ;; the graph has nothing to offer either: that is this test's premise
         (nitpick--nearest-base (lambda (&rest _) nil))
         (magit-main-branch (lambda () "master"))
         (magit-git-string (lambda (&rest _) nil)))
      (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt") "origin/master")))))

(ert-deftest nitpick-test-default-base-reads-the-remote-head ()
  "Without `magit-main-branch', the remote's HEAD answers, remote stripped."
  (nitpick-test--with-stubs
      ((forge--get-remote (lambda (&rest _) "upstream"))
       (magit-main-branch (lambda () nil))
       (magit-git-string (lambda (&rest args)
                           (and (equal (car args) "symbolic-ref")
                                "upstream/trunk"))))
    (should (equal (nitpick-diff-hl--default-base "/tmp/wt") "trunk"))))

(ert-deftest nitpick-test-suggested-base-is-nil-when-nothing-answers ()
  "Nothing to suggest is not an error: the prompt opens with no default."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) (error "gh pr view failed")))
         (nitpick--nearest-base (lambda (&rest _) nil))
         (magit-main-branch (lambda () nil))
         (magit-git-string (lambda (&rest _) nil)))
      (should-not (nitpick-diff-hl--suggested-base "/tmp/wt")))))

;;;; Changed-file tree: reading git
;;
;; The parsing and the folding are diffwalk's, and tested there.  What is left
;; here is the revision nitpick hands it.

(ert-deftest nitpick-test-tree-changes-resolves-a-merge-base-first ()
  "The `...' suffix is nitpick's to resolve: diffwalk is handed a revision."
  (let (asked)
    (nitpick-test--with-stubs
        ((magit-git-string (lambda (&rest _) "abc123"))
         (diffwalk-changes (lambda (_root revision &optional _untracked)
                             (setq asked revision) nil)))
      (nitpick-tree--changes "/tmp/wt" "origin/master...")
      (should (equal asked "abc123")))))

(ert-deftest nitpick-test-tree-changes-refuses-an-unresolvable-base ()
  "No merge base, no file list: the pane would be of nothing."
  (nitpick-test--with-stubs
      ((magit-git-string (lambda (&rest _) nil))
       (diffwalk-changes (lambda (&rest _) (error "should not be called"))))
    (should-error (nitpick-tree--changes "/tmp/wt" "origin/master...")
                  :type 'user-error)))

(ert-deftest nitpick-test-tree-changes-passes-the-untracked-option-on ()
  "`nitpick-tree-show-untracked' stays nitpick's option, diffwalk's argument."
  (let (asked)
    (nitpick-test--with-stubs
        ((diffwalk-changes (lambda (_root _revision &optional untracked)
                             (setq asked untracked) nil)))
      (let ((nitpick-tree-show-untracked nil))
        (nitpick-tree--changes "/tmp/wt" "HEAD")
        (should-not asked))
      (let ((nitpick-tree-show-untracked t))
        (nitpick-tree--changes "/tmp/wt" "HEAD")
        (should asked)))))

;;;; Changed-file tree: what a line says

(ert-deftest nitpick-test-tree-label-omits-the-marker-of-a-modification ()
  "`M' is most of a review; the counts already say it changed."
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "a.el" :status "M" :added 3 :deleted 1)))
                 "a.el +3 -1")))

(ert-deftest nitpick-test-tree-label-marks-anything-other-than-a-modification ()
  "Added, deleted, untracked: one letter, git's own."
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "a.el" :status "A" :added 9 :deleted 0)))
                 "a.el A +9"))
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "new.el" :status "?")))
                 "new.el ?")))

(ert-deftest nitpick-test-tree-label-names-where-a-rename-came-from ()
  "The marker says it moved; only the old path says what it was."
  (should (equal (substring-no-properties
                  (nitpick-tree--label
                   '(:name "new.el" :status "R100" :from "src/old.el"
                     :added 1 :deleted 1)))
                 "new.el R +1 -1 <- src/old.el")))

(ert-deftest nitpick-test-tree-label-says-bin-instead-of-counting-a-binary ()
  "git will not count it, so neither does the pane."
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "logo.png" :status "M" :binary t)))
                 "logo.png bin")))

(ert-deftest nitpick-test-tree-label-of-a-directory-counts-its-subtree ()
  "What a folded directory is hiding, so a collapsed pane still says it."
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "src" :dir t :added 8 :deleted 44)))
                 "src +8 -44")))

(ert-deftest nitpick-test-tree-label-of-a-directory-with-nothing-counted ()
  "A directory of untracked or binary files is its name alone."
  (should (equal (substring-no-properties
                  (nitpick-tree--label '(:name "src" :dir t :added 0 :deleted 0)))
                 "src")))

(ert-deftest nitpick-test-tree-header-names-the-revision-and-the-totals ()
  "What is being compared, said once, where it cannot scroll away."
  (should (equal (substring-no-properties
                  (nitpick-tree--header "origin/master..." '(2 5 1)))
                 " vs origin/master...  2 files +5 -1")))

(ert-deftest nitpick-test-tree-header-says-file-for-one-file ()
  "One file, not one files."
  (should (string-match-p "1 file "
                          (substring-no-properties
                           (nitpick-tree--header "HEAD" '(1 1 0))))))

;;;; Changed-file tree: which window a file opens in

(defmacro nitpick-test--with-windows (names &rest body)
  "Run BODY with a fresh single-window layout and NAMES bound to new buffers."
  (declare (indent 1))
  `(let ,(mapcar (lambda (n) `(,n (generate-new-buffer ,(format "*nitpick-test-%s*" n))))
                 names)
     (unwind-protect
         (save-window-excursion (delete-other-windows) ,@body)
       ,@(mapcar (lambda (n) `(kill-buffer ,n)) names))))

(ert-deftest nitpick-test-tree-visit-reuses-the-window-already-showing-the-file ()
  "Opening a file twice must not put a second copy of it on screen."
  (nitpick-test--with-windows (file)
    (let ((other (split-window)))
      (set-window-buffer other file)
      (should (eq (nitpick-tree--visit-window file) other)))))

(ert-deftest nitpick-test-tree-visit-picks-the-last-used-window ()
  "Not the pane: `display-buffer' cannot use a side window and splits instead."
  (nitpick-test--with-windows (file)
    (let* ((pane (selected-window))
           (work (split-window)))
      (select-window work)
      (select-window pane)
      (should (eq (nitpick-tree--visit-window file) work)))))

(ert-deftest nitpick-test-tree-visit-finds-no-window-when-it-is-alone ()
  "Nothing to reuse, so the caller falls back to `display-buffer'."
  (nitpick-test--with-windows (file)
    (should-not (nitpick-tree--visit-window file))))

;;;; Changed-file tree: stepping back to the pane

(ert-deftest nitpick-test-tree-diff-map-steps-back-on-j ()
  "`j' in the diff is the pane, the way `l' in the pane is the diff."
  (should (eq (lookup-key nitpick-tree-diff-mode-map "j") #'nitpick-tree-back)))

(ert-deftest nitpick-test-tree-back-selects-the-pane ()
  "From the diff beside it, with both on screen."
  (nitpick-test--with-windows (pane diff)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (pane-window (selected-window))
          (diff-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer diff-window diff)
      (select-window diff-window)
      (nitpick-tree-back)
      (should (eq (selected-window) pane-window)))))

(ert-deftest nitpick-test-tree-back-without-a-pane-runs-the-buffers-own-key ()
  "No pane to step back to, so the key is the one the buffer itself binds."
  (nitpick-test--with-windows (pane diff)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (ran nil))
      ;; On screen, not merely current: a keyboard macro runs its commands in
      ;; the buffer of the selected window.
      (set-window-buffer (selected-window) diff)
      (with-current-buffer diff
        (use-local-map (make-sparse-keymap))
        (local-set-key "j" (lambda () (interactive) (setq ran t)))
        (nitpick-tree-diff-mode 1)
        (should (eq (key-binding "j") #'nitpick-tree-back)))
      (execute-kbd-macro "j")
      (should ran))))

(ert-deftest nitpick-test-tree-unclaimed-binding-looks-past-the-mode ()
  "What the key would be is the buffer's answer, not the review's own."
  (with-temp-buffer
    (use-local-map (make-sparse-keymap))
    (local-set-key "j" #'ignore)
    (nitpick-tree-diff-mode 1)
    (should (eq (nitpick-tree--unclaimed-binding "j") #'ignore))))

(ert-deftest nitpick-test-tree-claim-turns-the-mode-on ()
  "Every diff the pane reads gets the key, and gets it once."
  (nitpick-test--with-windows (diff)
    (should (eq (nitpick-tree--claim diff) diff))
    (should (buffer-local-value 'nitpick-tree-diff-mode diff))))

(ert-deftest nitpick-test-tree-claim-normalizes-evil-keymaps ()
  "Evil reads the mode's auxiliary map when it normalizes a buffer, and a
mode turning on is not that: without it the diff keeps magit's `j'."
  (nitpick-test--with-windows (diff)
    (let ((normalized 0))
      (nitpick-test--with-stubs
          ((evil-normalize-keymaps (lambda (&optional _state) (cl-incf normalized))))
        (nitpick-tree--claim diff)
        (should (= normalized 1))))))

(ert-deftest nitpick-test-tree-claim-tolerates-a-dead-buffer ()
  "A diff that was killed is not a reason for the pane to fail."
  (should-not (nitpick-tree--claim nil)))

;;;; Changed-file tree: leaving the review for a file

(ert-deftest nitpick-test-tree-diff-map-closes-on-q ()
  "`q' is the review's own key in both of its halves."
  (should (eq (lookup-key nitpick-tree-diff-mode-map "q") #'nitpick-tree-close)))

(ert-deftest nitpick-test-tree-suspend-takes-the-pane-off-screen ()
  "The window goes, the buffer stays: the review is resumed, not closed."
  (nitpick-test--with-windows (pane file)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (pane-window (selected-window))
          (file-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer file-window file)
      (select-window file-window)
      (nitpick-tree--suspend)
      (should-not (nitpick-tree--window))
      (should (buffer-live-p pane))
      (should (eq (selected-window) file-window)))))

(ert-deftest nitpick-test-tree-suspend-takes-the-diff-off-screen-too ()
  "Both halves leave the frame to the file, not just the pane."
  (nitpick-test--with-windows (diff file)
    (let ((nitpick-tree--diff-buffer diff)
          (diff-window (selected-window))
          (file-window (split-window)))
      (set-window-buffer diff-window diff)
      (set-window-buffer file-window file)
      (select-window file-window)
      (nitpick-tree--suspend)
      (should-not (get-buffer-window diff))
      (should (buffer-live-p diff)))))

(ert-deftest nitpick-test-tree-suspend-keeps-the-last-window ()
  "A file opened into the pane's own window leaves nothing to delete."
  (nitpick-test--with-windows (pane)
    (let ((nitpick-tree-buffer-name (buffer-name pane)))
      (set-window-buffer (selected-window) pane)
      (nitpick-tree--suspend)
      (should (window-live-p (selected-window))))))

(ert-deftest nitpick-test-tree-visit-from-the-pane-diff-leaves-the-review ()
  "`RET' in the diff opens a file, and a file is where the review ends."
  (nitpick-test--with-windows (pane file)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (pane-window (selected-window))
          (file-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer file-window file)
      (select-window file-window)
      (with-current-buffer file
        (nitpick-tree-diff-mode 1)
        (should (eq (nitpick-tree--visit-leaves (lambda () 'visited)) 'visited)))
      (should-not (nitpick-tree--window)))))

(ert-deftest nitpick-test-tree-visit-from-another-diff-leaves-it-alone ()
  "Any other diff in Emacs knows nothing of the pane and must not close it."
  (nitpick-test--with-windows (pane file)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (pane-window (selected-window))
          (file-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer file-window file)
      (select-window file-window)
      (with-current-buffer file
        (nitpick-tree--visit-leaves #'ignore))
      (should (nitpick-tree--window)))))

(ert-deftest nitpick-test-tree-resumes-the-review-it-was-read-with ()
  "Root, revision and patch come off the pane, not off the current buffer."
  (nitpick-test--with-windows (pane)
    (let ((nitpick-tree-buffer-name (buffer-name pane)))
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "origin/master"
                    nitpick-tree--patch '(:label "PR 1")))
      (should (equal (nitpick-tree--suspended-args)
                     '("/tmp/wt" "origin/master" (:label "PR 1")))))))

(ert-deftest nitpick-test-tree-resumes-nothing-while-the-pane-is-up ()
  "On screen the command is a toggle, so there is nothing to put back."
  (nitpick-test--with-windows (pane)
    (let ((nitpick-tree-buffer-name (buffer-name pane)))
      (set-window-buffer (selected-window) pane)
      (should-not (nitpick-tree--suspended-args)))))

(ert-deftest nitpick-test-tree-resumes-nothing-in-another-repository ()
  "The key is for a review of the repository you are in, not yesterday's."
  (nitpick-test--with-windows (pane)
    (let ((nitpick-tree-buffer-name (buffer-name pane)))
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp"))
      (nitpick-test--with-stubs
          ((magit-toplevel (lambda (&rest _) "/usr")))
        (should-not (nitpick-tree--suspended-args)))
      (nitpick-test--with-stubs
          ((magit-toplevel (lambda (&rest _) "/tmp/")))
        (should (nitpick-tree--suspended-args))))))

(ert-deftest nitpick-test-tree-resumes-nothing-without-a-pane ()
  "No review was left anywhere, so the command reads the current repository."
  (let ((nitpick-tree-buffer-name " *nitpick-test-absent*"))
    (should-not (nitpick-tree--suspended-args))))

;;;; diff-hl: inferring the base from the commit graph

(ert-deftest nitpick-test-nearest-branch-takes-the-closest-merge-base ()
  "The branch HEAD left last is the one whose merge base is nearest to it."
  (should (equal (nitpick--nearest-branch '(("master" . 9) ("feat-a" . 2)) "master")
                 "feat-a")))

(ert-deftest nitpick-test-nearest-branch-gives-a-tie-to-the-main-branch ()
  "A fast-forward merge leaves a branch's tip on the fork point, tying with
master; order of listing must not decide it."
  (should (equal (nitpick--nearest-branch
                  '(("emacs-forge-tiling" . 1) ("master" . 1)) "master")
                 "master"))
  ;; and the other way round, so it is the rule deciding and not the order
  (should (equal (nitpick--nearest-branch
                  '(("master" . 1) ("emacs-forge-tiling" . 1)) "master")
                 "master")))

(ert-deftest nitpick-test-nearest-branch-keeps-a-closer-branch-over-main ()
  "A real stack parent is strictly closer, so the tie rule never reaches it."
  (should (equal (nitpick--nearest-branch '(("master" . 2) ("feat-a" . 1)) "master")
                 "feat-a")))

(ert-deftest nitpick-test-nearest-branch-of-nothing-is-nothing ()
  "No candidate is not an error."
  (should-not (nitpick--nearest-branch nil "master")))

(defun nitpick-test--graph-stubs (head graph &optional merged)
  "Return stubs answering for HEAD over GRAPH, an alist of (BRANCH MB DISTANCE).
MERGED is the branches `git branch --merged' would list."
  (list (cons 'magit-get-current-branch (lambda () head))
        (cons 'magit-rev-parse (lambda (&rest _) "headsha"))
        (cons 'magit-list-local-branch-names (lambda () (mapcar #'car graph)))
        (cons 'magit-git-lines (lambda (&rest _) merged))
        (cons 'magit-git-string
              (lambda (&rest args)
                (pcase args
                  (`("merge-base" "HEAD" ,branch) (nth 1 (assoc branch graph)))
                  (`("rev-list" "--count" ,range)
                   (let ((base (car (split-string range "\\.\\."))))
                     (number-to-string
                      (or (nth 2 (seq-find (lambda (g) (equal (nth 1 g) base)) graph))
                          0))))
                  (_ nil))))))

(ert-deftest nitpick-test-base-candidates-drops-branches-merged-into-main ()
  "Finished work is not what this branch was made from."
  (nitpick-test--call-with-stubs
   (nitpick-test--graph-stubs
    "mine"
    '(("master" "forkpoint" 1) ("done" "forkpoint" 1) ("mine" "headsha" 0))
    '("done"))
   (lambda ()
     (should (equal (nitpick--base-candidates "master") '(("master" . 1)))))))

(ert-deftest nitpick-test-base-candidates-drops-a-branch-built-on-this-one ()
  "A branch whose merge base is HEAD itself sits above it, not under it."
  (nitpick-test--call-with-stubs
   (nitpick-test--graph-stubs
    "mine"
    '(("master" "forkpoint" 3) ("child" "headsha" 0) ("mine" "headsha" 0)))
   (lambda ()
     (should (equal (nitpick--base-candidates "master") '(("master" . 3)))))))

(ert-deftest nitpick-test-nearest-base-appends-the-merge-base-suffix ()
  "What the branch changed since it left, not how far its base has moved."
  (nitpick-test--call-with-stubs
   (append
    (nitpick-test--graph-stubs
     "feat-b" '(("master" "forkpoint" 4) ("feat-a" "atip" 1) ("feat-b" "headsha" 0)))
    (list (cons 'nitpick-diff-hl--default-base (lambda (&rest _) "master"))
          (cons 'magit-git-success (lambda (&rest _) nil))))
   (lambda ()
     (should (equal (nitpick--nearest-base "/tmp/wt") "feat-a...")))))

(ert-deftest nitpick-test-nearest-base-is-nil-on-the-main-branch ()
  "master was not made from anything: there is nothing to infer."
  (nitpick-test--call-with-stubs
   (list (cons 'magit-get-current-branch (lambda () "master"))
         (cons 'nitpick-diff-hl--default-base (lambda (&rest _) "master")))
   (lambda () (should-not (nitpick--nearest-base "/tmp/wt")))))

(ert-deftest nitpick-test-nearest-base-of-a-merged-branch-is-main ()
  "Nothing of its own is left, so let the answer be the empty diff it is."
  (nitpick-test--call-with-stubs
   (list (cons 'magit-get-current-branch (lambda () "landed"))
         (cons 'nitpick-diff-hl--default-base (lambda (&rest _) "master"))
         (cons 'magit-git-success (lambda (&rest _) t)))
   (lambda () (should (equal (nitpick--nearest-base "/tmp/wt") "master...")))))

(ert-deftest nitpick-test-suggested-base-prefers-the-forge-over-the-graph ()
  "The forge knows the base; the graph only has evidence for it."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) '((base . "feature/parent"))))
         (nitpick--nearest-base (lambda (&rest _) "guessed..."))
         (magit-main-branch (lambda () "master")))
      (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt")
                     "origin/feature/parent...")))))

(ert-deftest nitpick-test-suggested-base-prefers-the-graph-over-the-remote-head ()
  "A remote-tracking ref is only as current as the last fetch."
  (let ((nitpick-diff-hl--bases nil))
    (nitpick-test--with-stubs
        ((nitpick--pr-ctx (lambda (&rest _) (error "gh pr view failed")))
         (nitpick--nearest-base (lambda (&rest _) "master..."))
         (magit-main-branch (lambda () "master")))
      (should (equal (nitpick-diff-hl--suggested-base "/tmp/wt") "master...")))))

;;;; Changed-file tree: painting what it lists

(ert-deftest nitpick-test-tree-paint-turns-on-the-line-mode ()
  "Opening the pane spares you `nitpick-diff-hl-line-mode' by hand."
  (let ((nitpick-tree-paint-lines t)
        (called nil))
    ;; diff-hl is not in the suite's load path, and `nitpick-tree--paint' is
    ;; right to stop without it: say it is there instead of loading it.
    (nitpick-test--with-stubs
        ((nitpick-tree--diff-hl-available-p (lambda () t))
         (nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (let ((nitpick-diff-hl-line-mode nil))
        (nitpick-tree--paint)
        (should (equal called '(1)))))))

(ert-deftest nitpick-test-tree-paint-does-nothing-without-diff-hl ()
  "The line mode reads diff-hl's highlight slots as it starts, so it cannot
run before diff-hl has defined them."
  (let ((nitpick-tree-paint-lines t)
        (called nil))
    (nitpick-test--with-stubs
        ((nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (let ((nitpick-diff-hl-line-mode nil))
        (nitpick-tree--paint)
        (should-not called)))))

(ert-deftest nitpick-test-tree-paint-leaves-the-line-mode-alone-when-on ()
  "Already painting: nothing to do, and no redraw to pay for."
  (let ((nitpick-tree-paint-lines t)
        (called nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--diff-hl-available-p (lambda () t))
         (nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (let ((nitpick-diff-hl-line-mode t))
        (nitpick-tree--paint)
        (should-not called)))))

(ert-deftest nitpick-test-tree-paint-obeys-its-option ()
  "The option is how you say no to both halves of the painting."
  (let ((nitpick-tree-paint-lines nil)
        (called nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--diff-hl-available-p (lambda () t))
         (nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (let ((nitpick-diff-hl-line-mode nil))
        (nitpick-tree--paint)
        (should-not called)))))

(ert-deftest nitpick-test-tree-paint-buffer-turns-diff-hl-on-locally ()
  "A file with diff-hl off has nothing to show, whatever the line mode does."
  (let ((nitpick-tree-paint-lines t)
        (called nil))
    (nitpick-test--with-stubs
        ((diff-hl-mode (lambda (&rest args) (setq called args))))
      (with-temp-buffer
        (setq buffer-file-name "/tmp/wt/a.el")
        (let ((diff-hl-mode nil))
          (nitpick-tree--paint-buffer)
          (should (equal called '(1))))))))

(ert-deftest nitpick-test-tree-paint-buffer-skips-what-is-not-a-file ()
  "Nothing to diff in a buffer with no file behind it."
  (let ((nitpick-tree-paint-lines t)
        (called nil))
    (nitpick-test--with-stubs
        ((diff-hl-mode (lambda (&rest args) (setq called args))))
      (with-temp-buffer
        (let ((diff-hl-mode nil))
          (nitpick-tree--paint-buffer)
          (should-not called))))))

;;;; Changed-file tree: closing it again

(ert-deftest nitpick-test-tree-unpaint-turns-off-what-the-pane-turned-on ()
  "Closing undoes the pane's own painting."
  (let ((nitpick-tree--painted t)
        (called nil))
    (nitpick-test--with-stubs
        ((nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (nitpick-tree--unpaint)
      (should (equal called '(-1)))
      (should-not nitpick-tree--painted))))

(ert-deftest nitpick-test-tree-unpaint-leaves-the-users-own-painting-alone ()
  "A mode turned on with the command for it is not the pane's to turn off."
  (let ((nitpick-tree--painted nil)
        (called nil))
    (nitpick-test--with-stubs
        ((nitpick-diff-hl-line-mode (lambda (&rest args) (setq called args))))
      (nitpick-tree--unpaint)
      (should-not called))))

(ert-deftest nitpick-test-tree-close-buries-the-buffer-with-the-window ()
  "Buried the way magit buries its own, so the review comes back as it was."
  (let ((nitpick-tree-buffer-name "*nitpick-test-pane*")
        (nitpick-tree--painted nil))
    (unwind-protect
        (progn
          (get-buffer-create nitpick-tree-buffer-name)
          (save-window-excursion
            (delete-other-windows)
            (set-window-buffer (split-window) nitpick-tree-buffer-name)
            (should (nitpick-tree--window))
            (nitpick-tree-close)
            (should-not (nitpick-tree--window))
            (should (buffer-live-p (get-buffer nitpick-tree-buffer-name)))))
      (kill-buffer nitpick-tree-buffer-name))))

(ert-deftest nitpick-test-tree-close-deletes-the-pane-it-was-pressed-in ()
  "`q' is pressed in the pane, so its own window is the one that must go."
  (nitpick-test--with-windows (pane other)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (nitpick-tree--painted nil)
          (nitpick-tree--window-config nil))
      (set-window-buffer (selected-window) other)
      (let ((pane-window (split-window)))
        (set-window-buffer pane-window pane)
        (select-window pane-window)
        (nitpick-tree-close)
        (should-not (nitpick-tree--window))
        (should (buffer-live-p pane))))))

(ert-deftest nitpick-test-tree-close-releases-the-diff ()
  "Off screen the diff is a magit buffer again: no pane, no `j' and no `q'."
  (nitpick-test--with-windows (diff)
    (let ((nitpick-tree-buffer-name "*nitpick-test-absent-pane*")
          (nitpick-tree--diff-buffer diff)
          (nitpick-tree--painted nil))
      (nitpick-tree--claim diff)
      (should (buffer-local-value 'nitpick-tree-diff-mode diff))
      (nitpick-tree-close)
      (should-not (buffer-local-value 'nitpick-tree-diff-mode diff)))))

(ert-deftest nitpick-test-tree-suspend-buries-what-it-takes-off-screen ()
  "Both ways out put the pane at the back of the buffer list."
  (nitpick-test--with-windows (pane file)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (pane-window (selected-window))
          (file-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer file-window file)
      (select-window file-window)
      (switch-to-buffer pane)
      (switch-to-buffer file)
      (nitpick-tree--suspend)
      (should (eq (car (last (buffer-list))) pane)))))

(ert-deftest nitpick-test-tree-suspend-keeps-the-diff-claimed ()
  "A review left for a file is still the pane's: `q' there still closes it."
  (nitpick-test--with-windows (pane diff)
    (let ((nitpick-tree-buffer-name (buffer-name pane))
          (nitpick-tree--diff-buffer diff))
      (nitpick-tree--claim diff)
      (set-window-buffer (selected-window) pane)
      (nitpick-tree--suspend)
      (should (buffer-local-value 'nitpick-tree-diff-mode diff)))))

(ert-deftest nitpick-test-tree-close-is-fine-with-no-pane-at-all ()
  "Nothing open is not an error, so the key is safe to lean on."
  (let ((nitpick-tree-buffer-name "*nitpick-test-absent-pane*")
        (nitpick-tree--painted nil))
    (should-not (nitpick-tree-close))))

(ert-deftest nitpick-test-tree-closes-when-called-with-no-revision ()
  "The interactive form answers (nil nil) for a pane that is already open."
  (let ((closed nil)
        (opened nil))
    (nitpick-test--with-stubs
        ((nitpick-tree-close (lambda () (setq closed t)))
         (nitpick-tree--open (lambda (&rest args) (setq opened args))))
      (nitpick-tree nil nil)
      (should closed)
      (should-not opened))))

(ert-deftest nitpick-test-tree-opens-when-given-a-revision ()
  "And renders rather than closing when it was handed something to show."
  (let ((closed nil)
        (opened nil))
    (nitpick-test--with-stubs
        ((nitpick-tree-close (lambda () (setq closed t)))
         (nitpick-tree--open (lambda (&rest args) (setq opened args))))
      (nitpick-tree "/tmp/wt" "master...")
      (should (equal opened '("/tmp/wt" "master..." nil)))
      (should-not closed))))

(ert-deftest nitpick-test-tree-pane-binds-q-to-its-own-close ()
  "`treemacs-quit' buries the pane and leaves the painting on."
  (should (eq (lookup-key nitpick-tree-mode-map "q") #'nitpick-tree-close)))

;;;; Diffing the file being visited

(ert-deftest nitpick-test-diff-show-passes-only-the-args-half ()
  "`magit-diff-arguments' answers (ARGS FILES); its FILES is the last diff's."
  (let (sent)
    (nitpick-test--with-stubs
        ((magit-diff-arguments (lambda (&rest _) '(("--stat") ("stale.el"))))
         (magit-diff-range (lambda (rev args files) (setq sent (list rev args files)))))
      (nitpick-diff-show "abc123" '("a.el"))
      (should (equal sent '("abc123" ("--stat") ("a.el")))))))

(ert-deftest nitpick-test-diff-buffer-file-diffs-the-visited-file ()
  "The revision this worktree picked, limited to the file in the buffer."
  (let (sent)
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp/wt"))
         (magit-file-relative-name (lambda (&rest _) "src/a.el"))
         (nitpick-diff-hl--suggested-base (lambda (&rest _) "master"))
         (magit-diff-arguments (lambda (&rest _) '(nil nil)))
         (magit-diff-range (lambda (rev _args files) (setq sent (list rev files)))))
      (nitpick-diff-buffer-file)
      (should (equal sent '("master" ("src/a.el")))))))

(ert-deftest nitpick-test-diff-buffer-file-resolves-a-merge-base ()
  "A trailing `...' is the merge base here too, as everywhere in nitpick."
  (let (sent)
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp/wt"))
         (magit-file-relative-name (lambda (&rest _) "a.el"))
         (nitpick-diff-hl--suggested-base (lambda (&rest _) "master..."))
         (magit-git-string (lambda (&rest args)
                             (and (equal (car args) "merge-base") "abc123")))
         (magit-diff-arguments (lambda (&rest _) '(nil nil)))
         (magit-diff-range (lambda (rev _args _files) (setq sent rev))))
      (nitpick-diff-buffer-file)
      (should (equal sent "abc123")))))

(ert-deftest nitpick-test-diff-buffer-file-refuses-a-buffer-with-no-file ()
  "Nothing to limit the diff to, so say so rather than diffing everything."
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) "/tmp/wt"))
       (magit-file-relative-name (lambda (&rest _) nil))
       (magit-diff-range (lambda (&rest _) (error "should not be called"))))
    (should-error (nitpick-diff-buffer-file) :type 'user-error)))

(ert-deftest nitpick-test-diff-buffer-file-refuses-outside-a-repository ()
  "No repository, no base, no diff."
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) nil))
       (magit-diff-range (lambda (&rest _) (error "should not be called"))))
    (should-error (nitpick-diff-buffer-file) :type 'user-error)))

(ert-deftest nitpick-test-prefix-map-binds-d-to-the-file-diff ()
  "`d' is the file's diff wherever it is pressed: the pane, or the file."
  (should (eq (lookup-key nitpick-prefix-map "d") #'nitpick-diff-buffer-file)))

;;;; Changed-file tree: the diff beside the pane

(defun nitpick-test--section (type value &optional start children end)
  "Return a stand-in for a magit section of TYPE holding VALUE.
A plist read through the stubbed `nitpick--oref' below: magit's classes are
not here to instantiate, and every slot the pane reads goes through that one
accessor.  START and END are the section's span, CHILDREN the sections under
it."
  (list :type type :value value :start (or start 1) :children children
        :end end))

(defun nitpick-test--oref-stub ()
  "Return a `nitpick--oref' stub reading `nitpick-test--section' plists."
  (lambda (object slot)
    (plist-get object (intern (concat ":" (symbol-name slot))))))

(ert-deftest nitpick-test-tree-build-diff-asks-for-the-whole-range ()
  "One `git diff' per review, not one per file: no pathspec at all.
The user's diff arguments are kept; the pathspec magit answers with - its
last diff's - is dropped, the way `nitpick-diff-show' drops it."
  (let ((sent nil)
        (noselect nil))
    (nitpick-test--with-stubs
        ((magit-diff-arguments (lambda (&rest _) '(("--stat") ("stale.el"))))
         (magit-diff-range
          (lambda (rev args files)
            (setq sent (list rev args files)
                  noselect magit-display-buffer-noselect)
            (current-buffer))))
      (nitpick-tree--build-diff "/tmp/wt" "origin/master")
      (should (equal sent '("origin/master" ("--stat") nil)))
      ;; The pane keeps the point: magit would select the diff it displays.
      (should noselect))))

(ert-deftest nitpick-test-tree-build-diff-resolves-a-merge-base-revision ()
  "A trailing `...' is the merge base here too, as everywhere in nitpick."
  (let ((sent nil))
    (nitpick-test--with-stubs
        ((magit-diff-arguments (lambda (&rest _) '(nil nil)))
         (magit-git-string (lambda (&rest args)
                             (and (equal (car args) "merge-base") "abc123")))
         (magit-diff-range (lambda (rev &rest _)
                             (setq sent rev)
                             (current-buffer))))
      (nitpick-tree--build-diff "/tmp/wt" "origin/master...")
      (should (equal sent "abc123")))))

(ert-deftest nitpick-test-tree-build-diff-remembers-the-buffer-it-read ()
  "Which is what the next reveal scrolls instead of reading the range again."
  (let ((nitpick-tree--diff-buffer nil))
    (nitpick-test--with-windows (diff)
      (nitpick-test--with-stubs
          ((magit-diff-arguments (lambda (&rest _) '(nil nil)))
           (magit-diff-range (lambda (&rest _) diff)))
        (should (eq (nitpick-tree--build-diff "/tmp/wt" "master") diff))
        (should (eq nitpick-tree--diff-buffer diff))
        ;; And is not read a second time.
        (nitpick-test--with-stubs
            ((magit-diff-range (lambda (&rest _) (error "already read"))))
          (should (eq (nitpick-tree--ensure-diff "/tmp/wt" "master") diff)))))))

(ert-deftest nitpick-test-tree-build-diff-insists-on-a-buffer ()
  "Everything downstream scrolls that buffer; nil would fail line by line."
  (let ((nitpick-tree--diff-buffer nil))
    (nitpick-test--with-stubs
        ((magit-diff-arguments (lambda (&rest _) '(nil nil)))
         (magit-diff-range (lambda (&rest _) nil)))
      (should-error (nitpick-tree--build-diff "/tmp/wt" "master")))))

(ert-deftest nitpick-test-tree-main-window-passes-over-a-side-window ()
  "The pane lives in one, and a side window shows nothing but the pane."
  (nitpick-test--with-windows (side main)
    (set-window-buffer (selected-window) main)
    (display-buffer-in-side-window side '((side . left) (slot . 1)))
    (should (eq (nitpick-tree--main-window) (get-buffer-window main)))))

(ert-deftest nitpick-test-tree-diff-is-on-screen-only-when-a-window-shows-it ()
  "A refresh re-reads the range only when it would land where it already is."
  (nitpick-test--with-windows (other diff)
    (let ((nitpick-tree--diff-buffer diff))
      (set-window-buffer (selected-window) other)
      (should-not (nitpick-tree--diff-on-screen-p))
      (set-window-buffer (selected-window) diff)
      (should (nitpick-tree--diff-on-screen-p)))))

(ert-deftest nitpick-test-tree-reveal-shows-the-section-and-puts-it-on-top ()
  "Expanded first: magit draws a deleted file collapsed, and that is a file
a review has to read."
  (let ((shown nil))
    (nitpick-test--with-windows (pane diff)
      (with-current-buffer diff
        (insert (make-string 400 ?\n)))
      (set-window-buffer (selected-window) diff)
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "master")
        (nitpick-test--with-stubs
            ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
             (magit-section-show (lambda (section) (setq shown section)))
             (nitpick-tree--ensure-diff (lambda (&rest _) diff))
             (diffwalk-file-sections (lambda (&rest _) nil))
             (diffwalk-node-sections
              (lambda (&rest _)
                (list (nitpick-test--section 'file "a.el" 120)))))
          (let ((nitpick-tree-narrow nil))
            (should (nitpick-tree--reveal '(:file "a.el" :status "M"))))
          (should (equal (plist-get shown :value) "a.el"))
          (should (= (with-current-buffer diff (point)) 120))
          (should (= (window-start (get-buffer-window diff)) 120)))))))

(ert-deftest nitpick-test-tree-reveal-keeps-the-point-unless-asked ()
  "Following the point must not take it: the pane is still being navigated."
  (nitpick-test--with-windows (pane diff)
    (let ((pane-window (selected-window))
          (diff-window (split-window)))
      (set-window-buffer pane-window pane)
      (set-window-buffer diff-window diff)
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "master")
        (nitpick-test--with-stubs
            ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
             (magit-section-show #'ignore)
             (nitpick-tree--ensure-diff (lambda (&rest _) diff))
             (diffwalk-file-sections (lambda (&rest _) nil))
             (diffwalk-node-sections
              (lambda (&rest _)
                (list (nitpick-test--section 'file "a.el" 1 nil 1)))))
          (nitpick-tree--reveal '(:file "a.el" :status "M"))
          (should (eq (selected-window) pane-window))
          (nitpick-tree--reveal '(:file "a.el" :status "M") :select)
          (should (eq (selected-window) diff-window)))))))

(ert-deftest nitpick-test-tree-reveal-says-so-when-the-diff-has-no-section ()
  "Silence would read as a diff that has not moved."
  (let ((said nil))
    (nitpick-test--with-windows (pane diff)
      (set-window-buffer (selected-window) diff)
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "master")
        (nitpick-test--with-stubs
            ((nitpick-tree--ensure-diff (lambda (&rest _) diff))
             (diffwalk-file-sections (lambda (&rest _) nil))
             (diffwalk-node-sections (lambda (&rest _) nil))
             (message (lambda (fmt &rest args)
                        (setq said (apply #'format fmt args)))))
          (nitpick-tree--reveal '(:file "gone.el" :status "M"))
          (should (string-match-p "gone.el" said)))))))

(defun nitpick-test--reveal-span (sections node narrow)
  "Reveal NODE over SECTIONS, narrowing when NARROW.
Returns what the diff window then shows, as (POINT-MIN POINT-MAX POINT) in a
buffer of 300 characters."
  (let ((span nil))
    (nitpick-test--with-windows (pane diff)
      (with-current-buffer diff
        (insert (make-string 300 ?x))
        (setq-local magit-root-section
                    (nitpick-test--section 'diffbuf nil 1 sections)))
      (set-window-buffer (selected-window) diff)
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "master")
        (nitpick-test--with-stubs
            ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
             (magit-section-show #'ignore)
             (nitpick-tree--ensure-diff (lambda (&rest _) diff)))
          (let ((nitpick-tree-narrow narrow))
            (nitpick-tree--reveal node))))
      (with-current-buffer diff
        (setq span (list (point-min) (point-max) (point)))))
    span))

(defconst nitpick-test--spans
  (list (nitpick-test--section 'file "src/a.el" 10 nil 100)
        (nitpick-test--section 'file "src/b.el" 100 nil 200)
        (nitpick-test--section 'file "docs/x.md" 200 nil 300))
  "Three file sections of a 300-character diff, in the order git wrote them.")

(ert-deftest nitpick-test-tree-reveal-narrows-a-directory-to-its-subtree ()
  "The point of it: a file outside the subtree is not on screen to read."
  (should (equal (nitpick-test--reveal-span
                  nitpick-test--spans '(:dir t :path "/tmp/wt/src") t)
                 '(10 200 10))))

(ert-deftest nitpick-test-tree-reveal-narrows-a-file-to-its-own-diff ()
  "A leaf narrows too: the diff of that file, not the range it sits in."
  (should (equal (nitpick-test--reveal-span
                  nitpick-test--spans '(:file "src/b.el" :status "M") t)
                 '(100 200 100))))

(ert-deftest nitpick-test-tree-reveal-keeps-the-whole-range-when-widened ()
  "`N' off is the continuous diff: the file before and after a scroll away."
  (should (equal (nitpick-test--reveal-span
                  nitpick-test--spans '(:file "src/b.el" :status "M") nil)
                 '(1 301 100))))

(ert-deftest nitpick-test-tree-reveal-scrolls-to-a-subtree-git-split ()
  "Emacs narrows to one region, and the hole would hide a file to read."
  (should (equal (nitpick-test--reveal-span
                  (list (nitpick-test--section 'file "src/a.el" 10 nil 100)
                        (nitpick-test--section 'file "docs/x.md" 100 nil 200)
                        (nitpick-test--section 'file "src/b.el" 200 nil 300))
                  '(:dir t :path "/tmp/wt/src") t)
                 '(1 301 10))))

(ert-deftest nitpick-test-tree-widen-gives-the-whole-range-back ()
  "What `N' and closing the pane do, so no narrowed diff is left behind."
  (let ((buffer (generate-new-buffer " *nitpick-test-diff*")))
    (unwind-protect
        (let ((nitpick-tree--diff-buffer buffer))
          (with-current-buffer buffer
            (insert (make-string 300 ?x))
            (narrow-to-region 10 20))
          (nitpick-tree--widen)
          (with-current-buffer buffer
            (should (= (point-min) 1))
            (should (= (point-max) 301))))
      (kill-buffer buffer))))

(ert-deftest nitpick-test-tree-toggle-narrow-widens-and-reveals-again ()
  "Widened first: the node is revealed into a diff that holds its range."
  (let ((revealed nil)
        (buffer (generate-new-buffer " *nitpick-test-diff*")))
    (unwind-protect
        (let ((nitpick-tree--diff-buffer buffer)
              (nitpick-tree-narrow t))
          (with-current-buffer buffer
            (insert (make-string 300 ?x))
            (narrow-to-region 10 20))
          (nitpick-test--with-stubs
              ((nitpick-tree--follow
                (lambda ()
                  (setq revealed (with-current-buffer buffer
                                   (list (point-min) (point-max)))))))
            (nitpick-tree-toggle-narrow))
          (should-not nitpick-tree-narrow)
          (should (equal revealed '(1 301))))
      (kill-buffer buffer))))

(ert-deftest nitpick-test-tree-reveal-of-an-untracked-file-diffs-it-alone ()
  "git holds no version of it, so it is in no range diff - show it anyway."
  (let ((args nil))
    (unwind-protect
        (nitpick-test--with-windows (pane other)
          (set-window-buffer (selected-window) other)
          (with-current-buffer pane
            (setq-local nitpick-tree--root "/tmp/wt"
                        nitpick-tree--revision "master")
            (nitpick-test--with-stubs
                ((diffwalk-git-output
                  (lambda (&rest called) (setq args called) "+added\n"))
                 (nitpick-tree--ensure-diff
                  (lambda (&rest _) (error "the range diff has no untracked file"))))
              (should (nitpick-tree--reveal '(:file "new.el" :status "?")))
              (should (equal args '("diff" "--no-index" "--"
                                    "/dev/null" "new.el")))
              (with-current-buffer nitpick-tree-untracked-buffer-name
                (should (derived-mode-p 'diff-mode))
                (should (equal default-directory "/tmp/wt"))
                (should (string-match-p "added" (buffer-string)))))))
      (let ((buffer (get-buffer nitpick-tree-untracked-buffer-name)))
        (when buffer (kill-buffer buffer))))))

(ert-deftest nitpick-test-tree-untracked-diff-says-an-empty-file-is-empty ()
  "`--no-index' prints nothing at all for a file with no lines in it."
  (unwind-protect
      (nitpick-test--with-stubs
          ((diffwalk-git-output (lambda (&rest _) "")))
        (with-current-buffer (nitpick-tree--untracked-diff "new.el" "/tmp/wt")
          (should (string-match-p "new.el is empty" (buffer-string)))))
    (let ((buffer (get-buffer nitpick-tree-untracked-buffer-name)))
      (when buffer (kill-buffer buffer)))))

(ert-deftest nitpick-test-tree-follow-reveals-a-node-once ()
  "Several commands run per keystroke, and one of them moved the point."
  (let ((revealed nil))
    (with-temp-buffer
      (nitpick-test--with-stubs
          ((nitpick-tree--node-at-point
            (lambda () '(:file "a.el" :path "/tmp/wt/a.el")))
           (nitpick-tree--reveal (lambda (node &optional _) (push node revealed))))
        (nitpick-tree--follow)
        (nitpick-tree--follow)
        (should (= (length revealed) 1))))))

(ert-deftest nitpick-test-tree-follow-reveals-the-next-node ()
  (let ((nodes '((:file "a.el" :path "/tmp/wt/a.el")
                 (:file "b.el" :path "/tmp/wt/b.el")))
        (revealed nil))
    (with-temp-buffer
      (nitpick-test--with-stubs
          ((nitpick-tree--node-at-point (lambda () (pop nodes)))
           (nitpick-tree--reveal (lambda (node &optional _) (push node revealed))))
        (nitpick-tree--follow)
        (nitpick-tree--follow)
        (should (= (length revealed) 2))))))

(ert-deftest nitpick-test-tree-follow-obeys-its-option ()
  "Off, the pane is a list of files again."
  (let ((nitpick-tree-follow nil)
        (revealed nil))
    (with-temp-buffer
      (nitpick-test--with-stubs
          ((nitpick-tree--node-at-point (lambda () '(:file "a.el" :path "/a.el")))
           (nitpick-tree--reveal (lambda (&rest _) (setq revealed t))))
        (nitpick-tree--follow)
        (should-not revealed)))))

(ert-deftest nitpick-test-tree-follow-swallows-a-user-error ()
  "It runs on every keystroke in the pane: a refusal must not break them all."
  (with-temp-buffer
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el" :path "/a.el")))
         (nitpick-tree--reveal (lambda (&rest _) (user-error "No diff"))))
      (should-not (nitpick-tree--follow)))))

(ert-deftest nitpick-test-tree-follow-lets-a-real-error-through ()
  "Only a refusal is swallowed; a bug in the reveal is still a bug."
  (with-temp-buffer
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el" :path "/a.el")))
         (nitpick-tree--reveal (lambda (&rest _) (error "Boom"))))
      (should-error (nitpick-tree--follow) :type 'error))))

(defun nitpick-test--hidden-parent (&optional rest)
  "Insert treemacs' invisible variadic parent, and REST after it."
  (insert (propertize "Hidden node" :depth -1 'invisible t) (or rest ""))
  (goto-char (point-min)))

(ert-deftest nitpick-test-tree-skips-the-hidden-parent ()
  "`gg' lands on it, drawn as the first node - and TAB there closes the pane."
  (with-temp-buffer
    (nitpick-test--hidden-parent "\n  a/b\n  c.el\n")
    (nitpick-tree--skip-hidden-parent)
    (should (= (line-number-at-pos) 2))))

(ert-deftest nitpick-test-tree-stays-on-a-closed-panes-one-line ()
  "The pane closed, that line is all there is: nothing else to stand on."
  (with-temp-buffer
    (nitpick-test--hidden-parent)
    (nitpick-tree--skip-hidden-parent)
    (should (= (point) (point-min)))))

(ert-deftest nitpick-test-tree-leaves-a-point-on-a-real-node ()
  "Only that one line is no place to be; every other point is the user's."
  (with-temp-buffer
    (insert "  a/b\n  c.el\n")
    (goto-char (point-min))
    (nitpick-tree--skip-hidden-parent)
    (should (= (point) (point-min)))))

(ert-deftest nitpick-test-tree-post-command-minds-the-point-first ()
  "So the diff follows the node the point ends on, not the hidden parent."
  (let ((followed nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--follow (lambda () (setq followed (line-number-at-pos)))))
      (with-temp-buffer
        (nitpick-test--hidden-parent "\n  a/b\n")
        (nitpick-tree--post-command)
        (should (= followed 2))))))

(ert-deftest nitpick-test-tree-toggle-follow-reveals-what-it-skipped ()
  "Turned on with the point already on a file, that file is what to show."
  (let ((nitpick-tree-follow nil)
        (revealed nil))
    (with-temp-buffer
      (nitpick-test--with-stubs
          ((nitpick-tree--node-at-point (lambda () '(:file "a.el" :path "/a.el")))
           (nitpick-tree--reveal (lambda (&rest _) (setq revealed t)))
           (message #'ignore))
        (nitpick-tree-toggle-follow)
        (should nitpick-tree-follow)
        (should revealed)
        (nitpick-tree-toggle-follow)
        (should-not nitpick-tree-follow)))))

(ert-deftest nitpick-test-tree-visit-diff-hands-the-point-to-the-diff ()
  "`d' is how a diff is asked for when nothing is following the point."
  (let ((select 'unset))
    (with-temp-buffer
      (nitpick-test--with-stubs
          ((nitpick-tree--node-at-point
            (lambda () '(:file "a.el" :path "/tmp/wt/a.el")))
           (nitpick-tree--reveal (lambda (_node &optional arg) (setq select arg))))
        (nitpick-tree-visit-diff)
        (should select)
        ;; And is not revealed again by the hook on the way out.
        (should (equal nitpick-tree--followed "/tmp/wt/a.el"))
        (nitpick-tree-visit-diff :stay)
        (should-not select)))))

(ert-deftest nitpick-test-tree-ret-steps-into-the-diff-of-a-file ()
  "The pane navigates; the diff is where a hunk is read and commented on."
  (let ((stepped nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el")))
         (nitpick-tree-visit-diff (lambda (&rest _) (setq stepped t)))
         (nitpick-tree-visit (lambda (&rest _) (error "`o' opens the file"))))
      (nitpick-tree-ret)
      (should stepped))))

(ert-deftest nitpick-test-tree-ret-folds-a-directory ()
  "As everywhere in treemacs: RET on a directory is not a diff."
  (let ((folded nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:dir t :name "src")))
         (nitpick-tree-visit (lambda (&rest _) (setq folded t)))
         (nitpick-tree-visit-diff (lambda (&rest _) (error "not a file"))))
      (nitpick-tree-ret)
      (should folded))))

(ert-deftest nitpick-test-tree-pane-binds-d-to-the-diff ()
  "`d' is diff in the pane, not `treemacs-delete-file'."
  (should (eq (lookup-key nitpick-tree-mode-map "d") #'nitpick-tree-visit-diff)))

(ert-deftest nitpick-test-tree-pane-refreshes-by-re-reading-the-diff ()
  "`treemacs-refresh' would redraw the same nodes and claim success."
  (should (eq (lookup-key nitpick-tree-mode-map "r") #'nitpick-tree-refresh))
  (should (eq (lookup-key nitpick-tree-mode-map "g") #'nitpick-tree-refresh)))

(ert-deftest nitpick-test-tree-pane-binds-o-to-the-file-itself ()
  "treemacs' own `o' opens a node in a split, which a review has no use for."
  (should (eq (lookup-key nitpick-tree-mode-map "o") #'nitpick-tree-visit)))

(ert-deftest nitpick-test-tree-pane-binds-f-to-the-follow-toggle ()
  (should (eq (lookup-key nitpick-tree-mode-map "f")
              #'nitpick-tree-toggle-follow)))

;;;; Changed-file tree: the pane's width

(defmacro nitpick-test--with-pane-window (&rest body)
  "Run BODY with the pane's buffer in a side window, as a review has it."
  (declare (indent 0))
  `(nitpick-test--with-windows ()
     (let ((buffer (get-buffer-create nitpick-tree-buffer-name))
           (nitpick-tree--width nil))
       (unwind-protect
           (let ((window (nitpick-tree--display buffer))) ,@body)
         (kill-buffer buffer)))))

(ert-deftest nitpick-test-tree-pane-binds-the-width-keys ()
  "treemacs' own `<', `>' and `w' resize the file tree, not the pane."
  (should (eq (lookup-key nitpick-tree-mode-map ">") #'nitpick-tree-increase-width))
  (should (eq (lookup-key nitpick-tree-mode-map "<") #'nitpick-tree-decrease-width))
  (should (eq (lookup-key nitpick-tree-mode-map "w") #'nitpick-tree-fit-width)))

(ert-deftest nitpick-test-tree-pane-width-prefers-the-last-resize ()
  "A width asked for by hand outranks both the option and treemacs'."
  (let ((nitpick-tree-width 50))
    (let ((nitpick-tree--width 62)) (should (= (nitpick-tree--wanted-width) 62)))
    (let ((nitpick-tree--width nil)) (should (= (nitpick-tree--wanted-width) 50)))))

(ert-deftest nitpick-test-tree-pane-resize-records-what-it-did ()
  "Nothing records a resize for us, and the next display needs the number."
  (nitpick-test--with-pane-window
    (let ((before (window-total-width window)))
      (nitpick-tree--resize -8)
      (should (= (window-total-width window) (- before 8)))
      (should (= nitpick-tree--width (- before 8))))))

(ert-deftest nitpick-test-tree-pane-resize-beats-a-locked-width ()
  "`treemacs-mode' locks the width on every render; a resize may not fail."
  (nitpick-test--with-pane-window
    (with-current-buffer buffer (setq window-size-fixed 'width))
    (let ((before (window-total-width window)))
      (nitpick-tree--resize -6)
      (should (= (window-total-width window) (- before 6))))))

(ert-deftest nitpick-test-tree-pane-keeps-its-width-when-re-displayed ()
  "A refresh re-displays the pane, and a reused window is resized again."
  (nitpick-test--with-pane-window
    (nitpick-tree--resize -9)
    (let ((resized (window-total-width window)))
      (should (eq (nitpick-tree--display buffer) window))
      (should (= (window-total-width window) resized)))))

(ert-deftest nitpick-test-tree-pane-fit-width-takes-the-longest-line ()
  "What `w' is for: a name and its counts that run past the pane's edge."
  (nitpick-test--with-pane-window
    (with-current-buffer buffer
      (erase-buffer)
      (insert "a short line\n" (make-string 24 ?x) "\n"))
    (should (= (nitpick-tree--content-width window) 24))
    (nitpick-tree-fit-width)
    (should (= (window-body-width window) 25))))

(ert-deftest nitpick-test-tree-pane-fit-width-stops-at-half-the-frame ()
  "The diff beside it is the half being read; a long path cannot take it."
  (nitpick-test--with-pane-window
    (with-current-buffer buffer
      (erase-buffer)
      (insert (make-string 400 ?x) "\n"))
    (nitpick-tree-fit-width)
    (should (= (window-total-width window) (/ (frame-width) 2)))))

(ert-deftest nitpick-test-tree-pane-resize-without-a-pane-is-an-error ()
  "The commands are the pane's own; elsewhere they have nothing to resize."
  (should-error (nitpick-tree--resize 5) :type 'user-error))

(ert-deftest nitpick-test-tree-takes-the-frame-and-gives-it-back ()
  "A review is a mode of its own; the layout it replaced is not lost."
  (nitpick-test--with-windows (one two)
    (let ((nitpick-tree--window-config nil))
      (set-window-buffer (selected-window) one)
      (set-window-buffer (split-window) two)
      (nitpick-test--with-stubs ((nitpick-tree--window (lambda () nil)))
        (nitpick-tree--take-frame))
      (should (= (length (window-list)) 1))
      (should nitpick-tree--window-config)
      (nitpick-tree--give-frame-back)
      (should (= (length (window-list)) 2))
      (should-not nitpick-tree--window-config))))

(ert-deftest nitpick-test-tree-takes-the-frame-once ()
  "The layout to give back is the one from before the review, not its own."
  (nitpick-test--with-windows (pane)
    (let ((nitpick-tree--window-config 'saved))
      (nitpick-test--with-stubs
          ((nitpick-tree--window (lambda () (selected-window))))
        (nitpick-tree--take-frame))
      (should (eq nitpick-tree--window-config 'saved)))))

(ert-deftest nitpick-test-tree-leaves-the-frame-alone-when-told-to ()
  (nitpick-test--with-windows (one two)
    (let ((nitpick-tree-full-frame nil)
          (nitpick-tree--window-config nil))
      (set-window-buffer (selected-window) one)
      (set-window-buffer (split-window) two)
      (nitpick-test--with-stubs ((nitpick-tree--window (lambda () nil)))
        (nitpick-tree--take-frame))
      (should (= (length (window-list)) 2))
      (should-not nitpick-tree--window-config))))

(ert-deftest nitpick-test-tree-close-keeps-the-diff-it-navigated ()
  "Burying a review keeps both halves: putting it back re-reads this range."
  (nitpick-test--with-windows (diff)
    (let ((nitpick-tree--diff-buffer diff)
          (nitpick-tree--window-config nil))
      (nitpick-tree-close)
      (should (eq nitpick-tree--diff-buffer diff))
      (should (buffer-live-p diff)))))

;;;; Visiting the base's blob from a diff

;; magit's buffer-locals, which the suite runs without magit to set.
(defvar magit-buffer-diff-type nil)
(defvar magit-buffer-diff-range nil)
(defvar magit-buffer-revision nil)
(defvar treemacs--open-node-states nil)

(defmacro nitpick-test--in-diff (type range &rest body)
  "Run BODY as if in a magit diff buffer of TYPE showing RANGE."
  (declare (indent 2))
  `(nitpick-test--with-stubs
       ((derived-mode-p (lambda (&rest modes) (memq 'magit-diff-mode modes)))
        (magit-rev-verify (lambda (rev) (equal rev "abc123"))))
     (let ((magit-buffer-diff-type ,type)
           (magit-buffer-diff-range ,range))
       ,@body)))

(ert-deftest nitpick-test-visit-sides-names-the-revision-and-the-worktree ()
  "`magit-split-range' answers nil for a bare revision, so magit has no sides."
  (nitpick-test--in-diff 'committed "abc123"
    (should (equal (nitpick--diff-visit-sides '((nil "a.el") (nil "a.el")))
                   '(("abc123" "a.el") ("{worktree}" "a.el"))))))

(ert-deftest nitpick-test-visit-sides-keeps-the-old-name-of-a-rename ()
  "The left side is the file as the revision spelled it."
  (nitpick-test--in-diff 'committed "abc123"
    (should (equal (nitpick--diff-visit-sides '((nil "old.el") (nil "new.el")))
                   '(("abc123" "old.el") ("{worktree}" "new.el"))))))

(ert-deftest nitpick-test-visit-sides-leaves-magits-own-answers-alone ()
  "A commit, a stash, staged, unstaged, a two-dot range: magit has the sides."
  (nitpick-test--in-diff 'committed "abc123"
    (dolist (sides '((("HEAD" "a.el") ("{index}" "a.el"))
                     (("{index}" "a.el") ("{worktree}" "a.el"))
                     (("abc123" "a.el") ("def456" "a.el"))))
      (should (equal (nitpick--diff-visit-sides sides) sides)))))

(ert-deftest nitpick-test-visit-sides-needs-a-committed-diff ()
  "`--no-index' and the unresolved types have no revision to name."
  (nitpick-test--in-diff 'undefined "abc123"
    (should (equal (nitpick--diff-visit-sides '((nil "a.el") (nil "a.el")))
                   '((nil "a.el") (nil "a.el"))))))

(ert-deftest nitpick-test-visit-sides-needs-the-range-to-be-a-revision ()
  "A three-dot range whose merge base cannot be worked out also lands here."
  (nitpick-test--in-diff 'committed "origin/gone..."
    (should (equal (nitpick--diff-visit-sides '((nil "a.el") (nil "a.el")))
                   '((nil "a.el") (nil "a.el"))))))

(ert-deftest nitpick-test-visit-sides-stays-out-of-other-buffers ()
  "The two buffer-locals it reads are magit's; elsewhere they say nothing."
  (nitpick-test--with-stubs
      ((derived-mode-p (lambda (&rest _) nil))
       (magit-rev-verify (lambda (&rest _) t)))
    (let ((magit-buffer-diff-type 'committed)
          (magit-buffer-diff-range "abc123"))
      (should (equal (nitpick--diff-visit-sides '((nil "a.el") (nil "a.el")))
                     '((nil "a.el") (nil "a.el")))))))

(ert-deftest nitpick-test-visit-base-mode-adds-and-removes-its-advice ()
  (nitpick-test--with-stubs
      ((magit-diff-visit--sides (lambda (&rest _) '((nil "a.el") (nil "a.el")))))
    (unwind-protect
        (progn
          (nitpick-diff-visit-base-mode 1)
          (should (advice-member-p #'nitpick--diff-visit-sides
                                   'magit-diff-visit--sides))
          (nitpick-diff-visit-base-mode -1)
          (should-not (advice-member-p #'nitpick--diff-visit-sides
                                       'magit-diff-visit--sides)))
      (nitpick-diff-visit-base-mode -1))))

(ert-deftest nitpick-test-visit-base-mode-is-off-until-enabled ()
  (should-not (advice-member-p #'nitpick--diff-visit-sides
                              'magit-diff-visit--sides)))

;;;; Visiting: which side a line belongs to

(defun nitpick-test--hunk (&rest props)
  "Return a stand-in for a magit hunk section carrying PROPS."
  (append props (list :type 'hunk)))

(defmacro nitpick-test--on-line (text line &rest body)
  "Run BODY with point at the start of LINE of TEXT, in a diff-like buffer.
TEXT is a hunk body; the hunk section stands in for magit's, with `content'
at the first line, so the counting functions walk real text."
  (declare (indent 2))
  `(with-temp-buffer
     (insert ,text)
     (goto-char (point-min))
     (forward-line (1- ,line))
     (let ((nitpick-test--content (point-min)))
       (ignore nitpick-test--content)
       ,@body)))

(defvar nitpick-test--content nil)

(ert-deftest nitpick-test-visit-line-side-of-a-plain-hunk ()
  "A line's own marker says which side it is on; context is on both."
  (let ((hunk (nitpick-test--hunk :combined nil)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (nitpick-test--on-line "+added\n-removed\n context\n" 1
        (should (eq (nitpick--visit-line-side) 'new)))
      (nitpick-test--on-line "+added\n-removed\n context\n" 2
        (should (eq (nitpick--visit-line-side) 'old)))
      (nitpick-test--on-line "+added\n-removed\n context\n" 3
        (should (eq (nitpick--visit-line-side) 'both))))))

(ert-deftest nitpick-test-visit-line-side-outside-a-hunk-is-both ()
  "A file heading belongs to no line, so either side may be opened from it."
  (nitpick-test--with-stubs
      ((magit-diff--hunk-section (lambda () nil)))
    (should (eq (nitpick--visit-line-side) 'both))))

(ert-deftest nitpick-test-visit-line-side-of-a-hunk-heading-is-both ()
  "`@@' is not a line of either side."
  (let ((hunk (nitpick-test--hunk :combined nil)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (nitpick-test--on-line "@@ -1,2 +1,3 @@\n+added\n" 1
        (should (eq (nitpick--visit-line-side) 'both))))))

(defconst nitpick-test--conflict-body
  (concat "  top\n"
          "++<<<<<<< HEAD\n"
          " +OURS\n"
          "++|||||||\n"
          "++shared\n"
          "++=======\n"
          "+ THEIRS\n"
          "++>>>>>>>\n"
          "  bottom\n")
  "The body `git diff' prints for a conflicted file, column for column.")

(defun nitpick-test--conflict-hunk ()
  "Return a stand-in for the hunk of that conflict.
Shaped the way magit builds one: the per-parent ranges in `from-range', the
result's in `to-range', and `from-ranges' - which magit's own line counting
reads - left empty."
  (nitpick-test--hunk :combined t
                      :from-range '((1 3) (1 3))
                      :to-range '(1 9)
                      :content 1))

(ert-deftest nitpick-test-visit-line-side-of-a-combined-hunk ()
  "Each column says what the line is to that parent; a space means it has it."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (let ((text nitpick-test--conflict-body))
        ;; In both parents.
        (nitpick-test--on-line text 1
          (should (eq (nitpick--visit-line-side) 'both)))
        ;; A marker: in the result and in neither parent.
        (nitpick-test--on-line text 2
          (should (eq (nitpick--visit-line-side) 'new)))
        ;; Ours has it, theirs does not.
        (nitpick-test--on-line text 3
          (should (equal (nitpick--visit-line-side) '(parent . 1))))
        (nitpick-test--on-line text 7
          (should (equal (nitpick--visit-line-side) '(parent . 2))))
        (nitpick-test--on-line text 9
          (should (eq (nitpick--visit-line-side) 'both)))))))

(ert-deftest nitpick-test-visit-line-side-of-a-merges-removed-line ()
  "A `-' is the other shape: that parent has the line and the result does not."
  (let ((hunk (nitpick-test--hunk :combined t
                                  :from-range '((1 2) (1 2))
                                  :to-range '(1 2)
                                  :content 1)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (nitpick-test--on-line " -only theirs had it\n" 1
        (should (equal (nitpick--visit-line-side) '(parent . 2)))))))

(ert-deftest nitpick-test-visit-complement-is-the-other-side ()
  "What the modifier means, for every side a line can be on."
  (should (eq (nitpick--visit-complement 'old) 'new))
  (should (eq (nitpick--visit-complement 'new) 'old))
  (should (eq (nitpick--visit-complement 'both) 'old))
  ;; The conflicted file is where all of the parents are visible at once.
  (should (eq (nitpick--visit-complement '(parent . 2)) 'new)))

;;;; Visiting: which version that side names

(defmacro nitpick-test--with-sides (old new &rest body)
  "Run BODY with `magit-diff-visit--sides' answering OLD and NEW."
  (declare (indent 2))
  `(nitpick-test--with-stubs
       ((magit-diff-visit--sides (lambda () (list ,old ,new))))
     ,@body))

(ert-deftest nitpick-test-visit-target-takes-the-side-magit-names ()
  (nitpick-test--with-stubs
      ((magit-diff--hunk-section (lambda () nil)))
    (nitpick-test--with-sides '("abc123" "old.el") '("{worktree}" "new.el")
      (should (equal (nitpick--visit-target 'old) '("abc123" "old.el")))
      (should (equal (nitpick--visit-target 'new) '("{worktree}" "new.el")))
      (should (equal (nitpick--visit-target 'both) '("{worktree}" "new.el"))))))

(ert-deftest nitpick-test-visit-target-of-a-conflicts-parent-is-its-stage ()
  "Ours and theirs are stages 2 and 3 of the index.
Read by `nitpick--visit-stage-noselect', not `magit-find-file-noselect',
which answers a stage with an empty buffer."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk))
         (magit--file-index-stages
          (lambda (_) '(("100644" "baseoid" "1\tf.txt")
                        ("100644" "oursoid" "2\tf.txt")
                        ("100644" "theirsoid" "3\tf.txt")))))
      (nitpick-test--with-sides '("{worktree}" "f.txt") '("{worktree}" "f.txt")
        (should (equal (nitpick--visit-target '(parent . 1)) '(":2" "f.txt")))
        (should (equal (nitpick--visit-target '(parent . 2)) '(":3" "f.txt")))
        ;; The base has no column of its own, but it is stage 1.
        (should (equal (nitpick--visit-target 'old) '(":1" "f.txt")))))))

(ert-deftest nitpick-test-visit-target-of-a-merge-commits-parent ()
  "No index to read, so the parents are named off the commit itself."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk))
         (magit--file-index-stages (lambda (_) nil))
         (magit-git-string (lambda (&rest args)
                             (and (equal (car args) "merge-base") "base99"))))
      (let ((magit-buffer-revision "merge7"))
        (nitpick-test--with-sides '("{worktree}" "a.el") '("{worktree}" "a.el")
          (should (equal (nitpick--visit-target '(parent . 2))
                         '("merge7^2" "a.el")))
          (should (equal (nitpick--visit-target 'old) '("base99" "a.el"))))))))

(ert-deftest nitpick-test-visit-exists-p-asks-the-right-thing-per-rev ()
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) "/tmp/wt/"))
       (magit-rev-verify (lambda (rev) (equal rev "abc123:a.el")))
       (magit--file-index-stages (lambda (_) '(("1"))))
       (file-exists-p (lambda (f) (equal f "/tmp/wt/live.el"))))
    (should (nitpick--visit-exists-p "{worktree}" "live.el"))
    (should-not (nitpick--visit-exists-p "{worktree}" "gone.el"))
    (should (nitpick--visit-exists-p "abc123" "a.el"))
    (should-not (nitpick--visit-exists-p "abc123" "added.el"))
    (should (nitpick--visit-exists-p "{index}" "a.el"))
    (should-not (nitpick--visit-exists-p nil "a.el"))))

(ert-deftest nitpick-test-visit-stage-is-read-into-its-own-buffer ()
  "magit answers a stage with an empty buffer, so the contents are read here."
  (let ((buffer nil))
    (unwind-protect
        (nitpick-test--with-stubs
            ((magit-toplevel (lambda (&rest _) "/tmp/wt/"))
             (magit-git-insert (lambda (&rest args)
                                 (should (equal args '("cat-file" "-p" ":2:f.txt")))
                                 (insert "ours\n"))))
          (setq buffer (nitpick--visit-stage-noselect 2 "f.txt"))
          (with-current-buffer buffer
            (should (equal (buffer-string) "ours\n"))
            (should buffer-read-only)
            ;; Not visiting the worktree file: saving this must not be possible.
            (should-not buffer-file-name)
            (should (equal (buffer-name) "f.txt.~:2~"))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest nitpick-test-visit-stage-spec-is-recognised ()
  (should (= (nitpick--visit-stage ":2") 2))
  (should-not (nitpick--visit-stage "abc123"))
  (should-not (nitpick--visit-stage "{worktree}"))
  (should-not (nitpick--visit-stage nil)))

(ert-deftest nitpick-test-visit-exists-p-of-a-stage-asks-the-index ()
  (nitpick-test--with-stubs
      ((magit--file-index-stages
        (lambda (_) '(("100644" "oid1" "1\tf.txt") ("100644" "oid2" "2\tf.txt")))))
    (should (nitpick--visit-exists-p ":1" "f.txt"))
    (should (nitpick--visit-exists-p ":2" "f.txt"))
    ;; A conflict where our side deleted the file has no stage 3.
    (should-not (nitpick--visit-exists-p ":3" "f.txt"))))

;;;; Visiting: which line

(ert-deftest nitpick-test-visit-line-asks-magit-for-the-sides-own-count ()
  "Both plain sides are counted for any line, which is what closes the gap."
  (let ((hunk (nitpick-test--hunk :combined nil))
        (asked nil))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk))
         (magit-diff-hunk-line (lambda (_section goto-from)
                                 (setq asked goto-from)
                                 (if goto-from 11 22))))
      (should (= (nitpick--visit-line 'old) 11))
      (should asked)
      (should (= (nitpick--visit-line 'new) 22))
      (should-not asked)
      (should (= (nitpick--visit-line 'both) 22)))))

(ert-deftest nitpick-test-visit-line-counts-a-combined-parents-own-column ()
  "Each side is counted in its own numbering: the parents by their column,
the result by every line no parent is missing."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (let ((text nitpick-test--conflict-body))
        ;; Ours is top/OURS/bottom.
        (nitpick-test--on-line text 1
          (should (= (nitpick--visit-line '(parent . 1)) 1)))
        (nitpick-test--on-line text 3
          (should (= (nitpick--visit-line '(parent . 1)) 2)))
        (nitpick-test--on-line text 9
          (should (= (nitpick--visit-line '(parent . 1)) 3)))
        ;; Theirs is top/THEIRS/bottom.
        (nitpick-test--on-line text 7
          (should (= (nitpick--visit-line '(parent . 2)) 2)))
        ;; The conflicted file itself holds all nine lines.
        (nitpick-test--on-line text 3
          (should (= (nitpick--visit-line 'new) 3)))
        (nitpick-test--on-line text 7
          (should (= (nitpick--visit-line 'new) 7)))))))

(ert-deftest nitpick-test-visit-line-of-a-conflicts-base-is-nothing ()
  "A combined diff draws no base column, so there is no line to map to."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk)))
      (should-not (nitpick--visit-line 'old)))))

(ert-deftest nitpick-test-visit-line-outside-a-hunk-is-nothing ()
  (nitpick-test--with-stubs
      ((magit-diff--hunk-section (lambda () nil)))
    (should-not (nitpick--visit-line 'new))))

;;;; Visiting: the missing side opens the one that exists

(defmacro nitpick-test--visiting (&rest body)
  "Run BODY with the machinery a visit needs stubbed out, recording the opens.
`nitpick-test--opened' collects every (REV FILE) that was visited."
  (declare (indent 0))
  `(let ((nitpick-test--opened nil)
         (nitpick-test--said nil))
     (nitpick-test--with-stubs
         ((magit-find-file-noselect
           (lambda (rev file &rest _)
             (push (list rev file) nitpick-test--opened)
             (get-buffer-create " *nitpick-test-visited*")))
          (magit-diff-visit-file--setup (lambda (&rest _) nil))
          (pop-to-buffer-same-window (lambda (buffer &rest _) buffer))
          (message (lambda (fmt &rest args)
                     (setq nitpick-test--said (apply #'format fmt args))))
          (magit-diff--hunk-section (lambda () nil))
          (magit-toplevel (lambda (&rest _) "/tmp/wt/")))
       ,@body)))

(defvar nitpick-test--opened nil)
(defvar nitpick-test--said nil)

(ert-deftest nitpick-test-visit-opens-the-side-that-was-asked-for ()
  (nitpick-test--visiting
    (nitpick-test--with-stubs
        ((derived-mode-p (lambda (&rest modes) (memq 'magit-diff-mode modes)))
         (nitpick--visit-exists-p (lambda (&rest _) t)))
      (nitpick-test--with-sides '("abc123" "a.el") '("{worktree}" "a.el")
        (nitpick--visit-side 'old)
        (should (equal (car nitpick-test--opened) '("abc123" "a.el")))
        (nitpick--visit-side 'new)
        (should (equal (car nitpick-test--opened) '("{worktree}" "a.el")))
        (should-not nitpick-test--said)))))

(ert-deftest nitpick-test-visit-of-an-added-file-falls-back-to-the-worktree ()
  "Nothing in the base to open, so the key opens what there is, and says so."
  (nitpick-test--visiting
    (nitpick-test--with-stubs
        ((derived-mode-p (lambda (&rest modes) (memq 'magit-diff-mode modes)))
         (nitpick--visit-exists-p
          (lambda (rev &rest _) (equal rev "{worktree}"))))
      (nitpick-test--with-sides '("abc123" "new.el") '("{worktree}" "new.el")
        (nitpick--visit-side 'old)
        (should (equal (car nitpick-test--opened) '("{worktree}" "new.el")))
        (should (string-match-p "not in the base" nitpick-test--said))))))

(ert-deftest nitpick-test-visit-of-a-deleted-file-falls-back-to-the-base ()
  (nitpick-test--visiting
    (nitpick-test--with-stubs
        ((derived-mode-p (lambda (&rest modes) (memq 'magit-diff-mode modes)))
          (nitpick--visit-exists-p
           (lambda (rev &rest _) (not (equal rev "{worktree}")))))
      (nitpick-test--with-sides '("abc123" "gone.el") '("{worktree}" "gone.el")
        (nitpick--visit-side 'new)
        (should (equal (car nitpick-test--opened) '("abc123" "gone.el")))
        (should (string-match-p "not in the worktree" nitpick-test--said))))))

(ert-deftest nitpick-test-visit-refuses-when-neither-side-has-a-version ()
  (nitpick-test--visiting
    (nitpick-test--with-stubs
        ((derived-mode-p (lambda (&rest modes) (memq 'magit-diff-mode modes)))
         (nitpick--visit-exists-p (lambda (&rest _) nil)))
      (nitpick-test--with-sides '("abc123" "a.el") '("{worktree}" "a.el")
        (should-error (nitpick--visit-side 'new) :type 'user-error)
        (should-not nitpick-test--opened)))))

(ert-deftest nitpick-test-visit-refuses-outside-a-diff ()
  (nitpick-test--with-stubs
      ((derived-mode-p (lambda (&rest _) nil)))
    (should-error (nitpick--visit-side 'new) :type 'user-error)))

;;;; Visiting: the two commands

(ert-deftest nitpick-test-visit-follows-the-line-and-its-other-follows-back ()
  "The keystroke names the side; the line only says which one that is."
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick--visit-line-side (lambda () 'old))
         (nitpick--visit-side (lambda (side &rest _) (setq visited side))))
      (nitpick-visit)
      (should (eq visited 'old))
      (nitpick-visit-other)
      (should (eq visited 'new)))))

(ert-deftest nitpick-test-visit-commands-take-a-prefix-to-the-picker ()
  (let ((picked 0))
    (nitpick-test--with-stubs
        ((nitpick-visit-pick (lambda () (setq picked (1+ picked))))
         (nitpick--visit-side (lambda (&rest _) (error "should have picked"))))
      (nitpick-visit t)
      (nitpick-visit-other t)
      (should (= picked 2)))))

(ert-deftest nitpick-test-visit-candidates-list-only-what-exists ()
  "The picker offers versions, not names of versions that are not there."
  (let ((hunk (nitpick-test--conflict-hunk)))
    (nitpick-test--with-stubs
        ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
         (magit-diff--hunk-section (lambda () hunk))
         (magit--file-index-stages
          (lambda (_) '(("100644" "baseoid" "1\tf.txt")
                        ("100644" "oursoid" "2\tf.txt")
                        ("100644" "theirsoid" "3\tf.txt"))))
         (nitpick--visit-exists-p (lambda (rev _file)
                                    (not (equal rev ":3")))))
      (nitpick-test--with-sides '("{worktree}" "a.el") '("{worktree}" "a.el")
        (let ((labels (mapcar #'car (nitpick--visit-candidates))))
          (should (member "worktree" labels))
          (should (member "base" labels))
          (should (member "parent 1 (ours)" labels))
          ;; stage 3 is missing, so theirs is not offered
          (should-not (member "parent 2 (theirs)" labels)))))))

(ert-deftest nitpick-test-visit-pick-opens-what-was-named ()
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick--visit-candidates (lambda () '(("worktree" . new)
                                                 ("base" . old))))
         (completing-read (lambda (&rest _) "base"))
         (nitpick--visit-side (lambda (side &rest _) (setq visited side))))
      (nitpick-visit-pick)
      (should (eq visited 'old)))))

;;;; The pane's own half of the rule

(ert-deftest nitpick-test-tree-node-side-is-the-one-the-file-is-in ()
  (should (eq (nitpick-tree--node-side '(:file "a.el" :status "M")) 'new))
  (should (eq (nitpick-tree--node-side '(:file "new.el" :status "A")) 'new))
  (should (eq (nitpick-tree--node-side '(:file "u.el" :status "?")) 'new))
  ;; A deleted file is in the base and nowhere else.
  (should (eq (nitpick-tree--node-side '(:file "gone.el" :status "D")) 'old)))

(ert-deftest nitpick-test-tree-node-target-names-the-side ()
  (with-temp-buffer
    (setq-local nitpick-tree--revision "origin/master")
    (should (equal (nitpick-tree--node-target '(:file "a.el") 'new)
                   '("{worktree}" "a.el")))
    (should (equal (nitpick-tree--node-target '(:file "a.el") 'old)
                   '("origin/master" "a.el")))
    ;; A rename is asked for by the name the side itself used.
    (should (equal (nitpick-tree--node-target
                    '(:file "new.el" :from "old.el") 'old)
                   '("origin/master" "old.el")))))

(ert-deftest nitpick-test-tree-node-line-is-read-off-the-diff ()
  "The pane already holds the diff, so opening the base runs no second one -
and it asks the same mapper the diff keys use, from the file's heading."
  (nitpick-test--with-windows (diff)
    (let ((nitpick-tree--diff-buffer diff)
          (asked nil)
          (where nil))
      (with-current-buffer diff (insert "diff\n"))
      (nitpick-test--with-stubs
          ((nitpick--oref (nitpick-test--oref-stub))
         (diffwalk--oref (nitpick-test--oref-stub))
           (diffwalk-file-sections
            (lambda (&rest _)
              (list (nitpick-test--section 'file "a.el" 1))))
           (nitpick--visit-line (lambda (side)
                                  (setq asked side
                                        where (current-buffer))
                                  7)))
        (with-temp-buffer
          (setq-local nitpick-tree--root "/tmp/wt")
          (should (= (nitpick-tree--node-line '(:file "a.el") 'old) 7))
          (should (eq asked 'old))
          (should (eq where diff))
          ;; And the new side when that is the one being opened.
          (should (= (nitpick-tree--node-line '(:file "a.el") 'new) 7))
          (should (eq asked 'new)))))))

(ert-deftest nitpick-test-tree-visit-reads-the-line-from-the-pane ()
  "The revision, the root and the diff are pane locals, so the line has to be
worked out before another buffer is switched to - which is where it lands."
  (nitpick-test--with-windows (pane file)
    (let ((asked-in nil))
      (set-window-buffer (selected-window) pane)
      (with-current-buffer file (insert "one\ntwo\nthree\nfour\n"))
      (with-current-buffer pane
        (setq-local nitpick-tree--root "/tmp/wt"
                    nitpick-tree--revision "master")
        (nitpick-test--with-stubs
            ((nitpick-tree--node-line (lambda (&rest _)
                                        (setq asked-in (current-buffer))
                                        3))
             (nitpick--visit-exists-p (lambda (&rest _) t))
             (nitpick--base-revision (lambda (rev) rev))
             (magit-find-file-noselect (lambda (&rest _) file)))
          (nitpick-tree--visit-node '(:file "a.el" :status "D") 'old)
          (should (eq asked-in pane))
          (with-current-buffer file
            (should (= (line-number-at-pos) 3))))))))

(ert-deftest nitpick-test-tree-visit-opens-the-nodes-own-side ()
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el" :status "M")))
         (nitpick-tree--visit-node (lambda (_node side) (setq visited side))))
      (nitpick-tree-visit)
      (should (eq visited 'new))
      (nitpick-tree-visit-other)
      (should (eq visited 'old)))))

(ert-deftest nitpick-test-tree-visit-of-a-deleted-node-opens-the-base ()
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "gone.el" :status "D")))
         (nitpick-tree--visit-node (lambda (_node side) (setq visited side))))
      (nitpick-tree-visit)
      (should (eq visited 'old))
      (nitpick-tree-visit-other)
      (should (eq visited 'new)))))

(ert-deftest nitpick-test-tree-visit-still-folds-a-directory ()
  "A directory has no version to open, so the key keeps its treemacs meaning."
  (let ((folded nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:dir t :name "src")))
         (treemacs-node-at-point (lambda () (point)))
         (treemacs-expand-extension-node (lambda (&rest _) (setq folded 'open)))
         (nitpick-tree--visit-node (lambda (&rest _) (error "nothing to open"))))
      (with-temp-buffer
        (insert "src")
        (nitpick-tree-visit)
        (should (eq folded 'open))))))

(ert-deftest nitpick-test-tree-visit-other-ignores-a-directory ()
  (nitpick-test--with-stubs
      ((nitpick-tree--node-at-point (lambda () '(:dir t :name "src")))
       (nitpick-tree--visit-node (lambda (&rest _) (error "nothing to open"))))
    (should-not (nitpick-tree-visit-other))))

(ert-deftest nitpick-test-tree-pane-binds-the-two-visit-keys ()
  (should (eq (lookup-key nitpick-tree-mode-map "o") #'nitpick-tree-visit))
  (should (eq (lookup-key nitpick-tree-mode-map "O")
              #'nitpick-tree-visit-other)))

(ert-deftest nitpick-test-tree-untracked-preview-opens-the-file-either-way ()
  "git holds no other version of it, so both keys can only mean the file."
  (should (eq (lookup-key nitpick-tree-untracked-mode-map (kbd "RET"))
              #'nitpick-tree-untracked-visit))
  (should (eq (lookup-key nitpick-tree-untracked-mode-map (kbd "S-<return>"))
              #'nitpick-tree-untracked-visit))
  (unwind-protect
      (let ((opened nil))
        (nitpick-test--with-stubs
            ((diffwalk-git-output (lambda (&rest _) "+added\n"))
             (find-file-noselect (lambda (f &rest _)
                                   (setq opened f)
                                   (current-buffer)))
             (pop-to-buffer-same-window (lambda (buffer &rest _) buffer)))
          (with-current-buffer (nitpick-tree--untracked-diff "new.el" "/tmp/wt")
            (nitpick-tree-untracked-visit)
            (should (equal opened "/tmp/wt/new.el")))))
    (let ((buffer (get-buffer nitpick-tree-untracked-buffer-name)))
      (when buffer (kill-buffer buffer)))))

;;;; Reading the diff out of a patch

(ert-deftest nitpick-test-patch-header-names-the-patch ()
  "And does not say `vs': what the forge diffed it against is not here."
  (let ((header (substring-no-properties
                 (nitpick-tree--header nil '(2 3 1) '(:label "o/r#7")))))
    (should (string-prefix-p " o/r#7" header))
    (should-not (string-match-p " vs " header))
    (should (string-match-p "2 files" header))))

(ert-deftest nitpick-test-patch-open-file-checks-out-first ()
  "A patch has no files: `o' is what asks for them."
  (let ((asked nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--check-out (lambda (node) (setq asked node)))
         (nitpick-tree--visit-node (lambda (&rest _) (error "Visited a patch"))))
      (let ((nitpick-tree--patch '(:label "o/r#7")))
        (nitpick-tree--open-file '(:file "a.el") 'new)
        (should (equal asked '(:file "a.el")))))))

(ert-deftest nitpick-test-patch-open-file-visits-a-checkout ()
  "With git as the source there is nothing to check out."
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--visit-node (lambda (node side) (setq visited (list node side)))))
      (let ((nitpick-tree--patch nil))
        (nitpick-tree--open-file '(:file "a.el") 'old)
        (should (equal visited '((:file "a.el") old)))))))

(ert-deftest nitpick-test-patch-visit-pick-checks-out-too ()
  "Both sides arrive with the checkout, so there is nothing to pick from."
  (let ((asked nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el")))
         (nitpick-tree--check-out (lambda (node) (setq asked node)))
         (completing-read (lambda (&rest _) (error "Asked which side"))))
      (let ((nitpick-tree--patch '(:label "o/r#7")))
        (nitpick-tree-visit-pick)
        (should (equal asked '(:file "a.el")))))))

(ert-deftest nitpick-test-range-target-names-both-revisions ()
  "Neither side is the worktree: the pane compares two revisions."
  (with-temp-buffer
    (setq-local nitpick-tree--patch '(:label "a..b" :sides ("rev-a" . "rev-b")))
    (should (equal (nitpick-tree--node-target '(:file "a.el") 'new)
                   '("rev-b" "a.el")))
    (should (equal (nitpick-tree--node-target '(:file "a.el") 'old)
                   '("rev-a" "a.el")))
    ;; A rename is still asked for by the name the side itself used.
    (should (equal (nitpick-tree--node-target
                    '(:file "new.el" :from "old.el") 'old)
                   '("rev-a" "old.el")))))

(ert-deftest nitpick-test-range-opens-blobs-rather-than-checking-out ()
  "git holds both sides already, so there is nothing to fetch."
  (let ((visited nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--visit-node (lambda (node side) (setq visited (list node side))))
         (nitpick-tree--check-out (lambda (&rest _) (error "Checked a range out"))))
      (let ((nitpick-tree--patch '(:label "a..b" :sides ("rev-a" . "rev-b"))))
        (nitpick-tree--open-file '(:file "a.el") 'new)
        (should (equal visited '((:file "a.el") new)))))))

(ert-deftest nitpick-test-range-visit-pick-offers-the-two-revisions ()
  "Not `worktree' and `base': the pane has neither."
  (let ((offered nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--node-at-point (lambda () '(:file "a.el")))
         (nitpick--visit-exists-p (lambda (&rest _) t))
         (nitpick-tree--visit-node #'ignore)
         (completing-read (lambda (_prompt candidates &rest _)
                            (setq offered (mapcar #'car candidates))
                            "rev-a")))
      (let ((nitpick-tree--patch '(:label "a..b" :sides ("rev-a" . "rev-b"))))
        (with-temp-buffer
          (setq-local nitpick-tree--root "/tmp/wt")
          (nitpick-tree-visit-pick)
          (should (equal offered '("rev-b" "rev-a"))))))))

(ert-deftest nitpick-test-range-source-carries-the-sides-and-the-diff ()
  "What the pane drives a range with: a label, the two sides, one diff."
  (let ((asked nil))
    (nitpick-test--with-stubs
        ((nitpick-tree--range-diff (lambda (root range)
                                     (setq asked (list root range))
                                     'buffer)))
      (let ((source (nitpick-tree--range-source
                     "/tmp/wt" "a...b" '("base" . "b"))))
        (should (equal (plist-get source :label) "a...b"))
        (should (equal (plist-get source :sides) '("base" . "b")))
        (should-not (plist-get source :check-out))
        (should (eq (funcall (plist-get source :diff)) 'buffer))
        (should (equal asked '("/tmp/wt" "a...b")))))))

(ert-deftest nitpick-test-range-command-opens-the-pane-on-a-range ()
  "A three-dot range keeps its own spelling; the sides are resolved once."
  (let ((opened nil))
    (nitpick-test--with-stubs
        ((magit-split-range (lambda (&rest _) '("merge-base" . "theirs")))
         (nitpick-tree (lambda (root revision &optional patch)
                         (setq opened (list root revision patch)))))
      (nitpick-tree-range "/tmp/wt" "ours...theirs")
      (should (equal (nth 0 opened) "/tmp/wt"))
      (should-not (nth 1 opened))
      (should (equal (plist-get (nth 2 opened) :label) "ours...theirs"))
      (should (equal (plist-get (nth 2 opened) :sides)
                     '("merge-base" . "theirs"))))))

(ert-deftest nitpick-test-range-command-of-a-bare-revision-is-the-review ()
  "One revision means the worktree is the other side after all."
  (let ((opened nil))
    (nitpick-test--with-stubs
        ((magit-split-range (lambda (&rest _) nil))
         (nitpick-tree (lambda (root revision &optional patch)
                         (setq opened (list root revision patch)))))
      (nitpick-tree-range "/tmp/wt" "origin/master")
      (should (equal opened '("/tmp/wt" "origin/master" nil))))))

(ert-deftest nitpick-test-patch-check-out-runs-what-the-patch-carries ()
  "The patch owns how it is materialised; the pane only asks."
  (let ((callback nil))
    (let ((nitpick-tree--patch
           (list :check-out (lambda (file cb)
                              (should (equal file "dir/a.el"))
                              (setq callback cb)))))
      (nitpick-tree--check-out '(:file "dir/a.el"))
      (should (functionp callback))
      (nitpick-test--with-stubs
          ((nitpick-tree--adopt (lambda (root file) (list root file))))
        (should (equal (funcall callback "/tmp/wt") '("/tmp/wt" "dir/a.el")))))))

(ert-deftest nitpick-test-patch-check-out-needs-a-file ()
  "A directory, or the space between nodes, is not something to check out for."
  (let ((nitpick-tree--patch (list :check-out (lambda (&rest _) nil))))
    (should-error (nitpick-tree--check-out nil) :type 'user-error)))

(ert-deftest nitpick-test-patch-goto-file-finds-the-pane-line ()
  "The pane is drawn expanded, so the line for a file is there to be found."
  (nitpick-test--with-stubs
      ((treemacs-node-at-point (lambda () (point))))
    (with-temp-buffer
      (insert (propertize "a.el\n" :nitpick-node '(:file "a.el")))
      (insert (propertize "b.el\n" :nitpick-node '(:file "dir/b.el")))
      (should (nitpick-tree--goto-file "dir/b.el"))
      (should (equal (line-number-at-pos) 2))
      (should-not (nitpick-tree--goto-file "nowhere.el")))))

(ert-deftest nitpick-test-tree-goto-node-skips-the-line-above-the-first ()
  "treemacs owns the top line, and the diff cannot follow a point with no node."
  (nitpick-test--with-stubs
      ((treemacs-node-at-point (lambda () (point))))
    (with-temp-buffer
      (insert "\n" (propertize "a.el\n" :nitpick-node '(:file "a.el")))
      (goto-char (point-min))
      (nitpick-tree--goto-node)
      (should (equal (line-number-at-pos) 2)))))

(ert-deftest nitpick-test-tree-goto-node-stays-where-a-node-is ()
  "A refresh puts the point back on the line being read; it must stay there."
  (nitpick-test--with-stubs
      ((treemacs-node-at-point (lambda () (point))))
    (with-temp-buffer
      (insert (propertize "a.el\n" :nitpick-node '(:file "a.el"))
              (propertize "b.el\n" :nitpick-node '(:file "b.el")))
      (goto-char (point-min))
      (forward-line 1)
      (nitpick-tree--goto-node)
      (should (equal (line-number-at-pos) 2)))))

(ert-deftest nitpick-test-patch-adopt-re-reads-from-git ()
  "The worktree is a checkout like any other, so the pane it gets is git's."
  (let ((opened nil)
        (visited nil))
    (nitpick-test--with-stubs
        ((nitpick-diff-hl--suggested-base (lambda (_root) "origin/master"))
         (nitpick-tree--open (lambda (&rest args) (setq opened args)))
         (nitpick-tree--goto-file (lambda (_file) t))
         (nitpick-tree-visit (lambda (&rest _) (setq visited t))))
      (let ((pane (get-buffer-create nitpick-tree-buffer-name))
            (nitpick-tree--diff-buffer (current-buffer)))
        (unwind-protect
            (progn
              (nitpick-tree--adopt "/tmp/wt" "a.el")
              (should (equal opened '("/tmp/wt" "origin/master")))
              (should visited)
              ;; The patch's diff is not the checkout's: the next reveal
              ;; reads one.
              (should-not nitpick-tree--diff-buffer))
          (kill-buffer pane))))))

;;;; A patch Emacs is handed

(defvar nitpick-test--patch
  "diff --git a/a.el b/a.el\nindex 1..2 100644\n--- a/a.el\n+++ b/a.el\n@@ -1 +1 @@\n-old\n+new\n"
  "A one-file patch, as git writes one.")

(defun nitpick-test--patch-file (&optional text)
  "Write TEXT, or a one-file patch, to a temporary file and return its name."
  (let ((file (make-temp-file "nitpick-test-" nil ".diff"
                              (or text nitpick-test--patch))))
    file))

(ert-deftest nitpick-test-patch-label-is-the-patch-file-name ()
  "What the pane and the header line call a patch nobody named."
  (should (equal (nitpick-patch--label "/tmp/nitpick/dotless.diff") "dotless.diff")))

(ert-deftest nitpick-test-patch-header-line-keeps-a-note ()
  "No leading space, and the note only when the source has one."
  (should (equal (nitpick-patch--header-line '(:label "o/r#7" :note "not checked out"))
                 "o/r#7  not checked out"))
  (should (equal (nitpick-patch--header-line '(:label "dotless.diff")) "dotless.diff")))

(ert-deftest nitpick-test-patch-is-a-diff-when-it-names-a-file ()
  "What magit's washer would find a file in, and what it would not."
  (let ((diff (nitpick-test--patch-file))
        (prose (nitpick-test--patch-file "Reviewed the patch, looks fine\n")))
    (unwind-protect
        (progn (should (nitpick-patch--diff-p diff))
               (should-not (nitpick-patch--diff-p prose)))
      (delete-file diff)
      (delete-file prose))))

(ert-deftest nitpick-test-patch-of-a-worktree-opens-the-files-on-disk ()
  "The new side of a piped diff is the worktree it was piped out of."
  (let ((source (nitpick-patch--source "/tmp/p.diff" "/src/project/")))
    (should (equal (plist-get source :sides) '(nil . "{worktree}")))
    (should (functionp (plist-get source :visit)))
    ;; Never checked out: the files are already there, and `nitpick-tree' reads
    ;; `:check-out' before it reads anything else.
    (should-not (plist-get source :check-out))
    (should-not (plist-get source :note))))

(ert-deftest nitpick-test-patch-with-no-worktree-opens-nothing ()
  "A patch on its own is the whole review: it reads, and nothing opens."
  (let ((source (nitpick-patch--source "/tmp/p.diff" nil)))
    (should (equal (plist-get source :sides) '(nil . nil)))
    (should-not (plist-get source :visit))
    (should (equal (plist-get source :note) "no worktree"))))

(ert-deftest nitpick-test-patch-base-side-never-opens ()
  "A patch does not say which revision it was taken against."
  (should-not (car (plist-get (nitpick-patch--source "/tmp/p.diff" "/src/p/") :sides))))

(ert-deftest nitpick-test-patch-pane-root-is-the-worktree ()
  "So the pane's nodes key by the same paths the patch names."
  (should (equal (nitpick-patch--pane-root "/tmp/p.diff" "/src/project")
                 "/src/project/")))

(ert-deftest nitpick-test-patch-pane-root-without-one-is-named-after-the-patch ()
  "Nothing is written there; the pane only needs an absolute prefix."
  (let ((nitpick-patch-directory "/tmp/nitpick-test"))
    (should (equal (nitpick-patch--pane-root "/elsewhere/p.diff" nil)
                   "/tmp/nitpick-test/p.diff/"))))

(ert-deftest nitpick-test-patch-visit-asks-the-source-for-the-file ()
  "RET in a patch buffer: the file at point, at the line its new side has."
  (let ((asked nil))
    (with-temp-buffer
      (setq-local nitpick-patch--source
                  (list :visit (lambda (file line) (setq asked (list file line)))))
      (nitpick-test--with-stubs
          ((magit-file-at-point (lambda (&rest _) "a.el"))
           (nitpick--visit-line (lambda (_side) 12)))
        (nitpick-patch-visit)
        (should (equal asked '("a.el" 12)))))))

(ert-deftest nitpick-test-patch-visit-says-when-there-is-nothing-to-open ()
  "A patch with no worktree and no pull request behind it."
  (with-temp-buffer
    (setq-local nitpick-patch--source '(:label "p.diff"))
    (nitpick-test--with-stubs
        ((magit-file-at-point (lambda (&rest _) "a.el")))
      (should-error (nitpick-patch-visit) :type 'user-error))))

(ert-deftest nitpick-test-patch-comment-says-what-the-source-says ()
  "A pull request explains how to get one; a bare patch says there is none."
  (with-temp-buffer
    (setq-local nitpick-patch--source '(:comment "Not checked out yet"))
    (should (equal (cadr (should-error (nitpick-patch-comment) :type 'user-error))
                   "Not checked out yet")))
  (with-temp-buffer
    (setq-local nitpick-patch--source '(:label "p.diff"))
    (should (string-match-p "pull request"
                            (cadr (should-error (nitpick-patch-comment)
                                                :type 'user-error))))))

(ert-deftest nitpick-test-patch-command-opens-the-pane-on-the-patch ()
  "The pane is keyed by the worktree, and driven by the patch's own source."
  (let ((file (nitpick-test--patch-file))
        (opened nil))
    (unwind-protect
        (nitpick-test--with-stubs
            ((nitpick-patch--root (lambda (_dir) "/src/project/"))
             (nitpick-patch--buffer (lambda (&rest _) (current-buffer)))
             (nitpick-tree (lambda (root revision source)
                             (setq opened (list root revision source)))))
          (nitpick-patch file "/src/project/sub")
          (should (equal (nth 0 opened) "/src/project/"))
          (should-not (nth 1 opened))
          (should (equal (plist-get (nth 2 opened) :file) file)))
      (delete-file file))))

(ert-deftest nitpick-test-patch-command-refuses-what-holds-no-diff ()
  "Rather than opening a pane with nothing in it."
  (let ((file (nitpick-test--patch-file "no diff here\n")))
    (unwind-protect
        (nitpick-test--with-stubs
            ((nitpick-tree (lambda (&rest _) (error "Opened a pane"))))
          (should-error (nitpick-patch file nil) :type 'user-error))
      (delete-file file))))

(ert-deftest nitpick-test-patch-command-refuses-what-it-cannot-read ()
  "The shell front end spools to a file; a missing one is a failed spool."
  (nitpick-test--with-stubs
      ((nitpick-tree (lambda (&rest _) (error "Opened a pane"))))
    (should-error (nitpick-patch "/tmp/nitpick-test-missing.diff" nil)
                  :type 'user-error)))

(ert-deftest nitpick-test-patch-worktree-visit-refuses-a-file-that-is-gone ()
  "A patch can name a file the worktree no longer has."
  (should-error (nitpick-patch--worktree-visit "/src/project/" "gone.el" 1)
                :type 'user-error))

;;;; Naming a pull request

(ert-deftest nitpick-test-pr-parses-a-github-url ()
  "Handed to both tools as it stands: it names its own repository."
  (nitpick-test--with-stubs ((magit-toplevel (lambda (&rest _) "/tmp/wt/")))
    (let ((pr (nitpick-pr--parse "https://github.com/o/r/pull/42")))
      (should (equal (plist-get pr :label) "o/r#42"))
      (should (equal (plist-get pr :args) '("https://github.com/o/r/pull/42")))
      (should (equal (plist-get pr :ref) "https://github.com/o/r/pull/42")))))

(ert-deftest nitpick-test-pr-parses-a-forgejo-url ()
  "Forgejo, Gitea and Codeberg spell the path `pulls'."
  (nitpick-test--with-stubs ((magit-toplevel (lambda (&rest _) "/tmp/wt/")))
    (should (equal (plist-get (nitpick-pr--parse "https://codeberg.org/o/r/pulls/7")
                              :label)
                   "o/r#7"))))

(ert-deftest nitpick-test-pr-parses-the-gh-dash-spelling ()
  "owner/repo#number, which is what the review keys are given."
  (nitpick-test--with-stubs ((magit-toplevel (lambda (&rest _) "/tmp/wt/")))
    (let ((pr (nitpick-pr--parse "dlvhdr/gh-dash#447")))
      (should (equal (plist-get pr :args) '("--repo" "dlvhdr/gh-dash" "447")))
      (should (equal (plist-get pr :ref)
                     "https://github.com/dlvhdr/gh-dash/pull/447")))))

(ert-deftest nitpick-test-pr-parses-a-bare-number-against-the-repo-at-hand ()
  "The only spelling that needs one, so it is the only one that asks."
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) "/tmp/wt/")))
    (let ((pr (nitpick-pr--parse "#42")))
      (should (equal (plist-get pr :label) "#42"))
      (should (equal (plist-get pr :args) '("42")))
      (should (equal (plist-get pr :ref) "42"))
      (should (equal (plist-get pr :dir) "/tmp/wt/")))))

(ert-deftest nitpick-test-pr-bare-number-needs-a-repository ()
  "Nothing resolves `#42' on its own."
  (nitpick-test--with-stubs
      ((magit-toplevel (lambda (&rest _) nil)))
    (should-error (nitpick-pr--parse "42") :type 'user-error)))

(ert-deftest nitpick-test-pr-refuses-what-is-not-a-pull-request ()
  "A branch name is not one, and must not be read as a number either."
  (should-error (nitpick-pr--parse "origin/master") :type 'user-error))

(ert-deftest nitpick-test-pr-source-carries-the-checkout-and-the-caveats ()
  "What a pull request adds to a patch: the files, and why it has none yet."
  (let ((source (nitpick-pr--source '(:label "o/r#7" :ref "u" :dir "/d") "/tmp/p.diff")))
    (should (equal (plist-get source :label) "o/r#7"))
    (should (equal (plist-get source :note) "not checked out"))
    (should (functionp (plist-get source :check-out)))
    (should (functionp (plist-get source :visit)))
    (should (string-match-p "RET on a hunk" (plist-get source :comment)))
    ;; No `:sides': a patch holds neither side, so `o' checks the PR out.
    (should-not (plist-get source :sides))))

(ert-deftest nitpick-test-pr-source-hands-the-file-to-the-checkout ()
  "Both ways in: the pane's `:check-out', and `:visit' from the diff buffer.
`git pr' is told what is being opened, so a joined job can say so."
  (let ((pr '(:label "o/r#7" :ref "u" :dir "/d"))
        (asked nil))
    (nitpick-test--with-stubs
        ((nitpick-pr--check-out (lambda (pr file callback)
                                  (setq asked (list (plist-get pr :label) file))
                                  (funcall callback "/tmp/wt")))
         (nitpick-tree--adopt (lambda (root file) (list root file))))
      (let ((source (nitpick-pr--source pr "/tmp/p.diff")))
        (should (equal (funcall (plist-get source :check-out) "a.el" #'identity)
                       "/tmp/wt"))
        (should (equal asked '("o/r#7" "a.el")))
        (should (equal (funcall (plist-get source :visit) "b.el" 3)
                       '("/tmp/wt" "b.el")))
        (should (equal asked '("o/r#7" "b.el")))))))

(ert-deftest nitpick-test-pr-patch-file-is-named-after-the-label ()
  "One file per pull request, and nothing in the name that needs quoting."
  (let ((nitpick-patch-directory "/tmp/nitpick-test"))
    (should (equal (file-name-nondirectory
                    (nitpick-pr--patch-file '(:label "o/r#42")))
                   "o-r-42.diff"))))

;;;; A patch as magit's own sections

(defun nitpick-test--stripped (patch)
  "Return PATCH with the a/ and b/ prefixes taken out of its headers."
  (with-temp-buffer
    (insert patch)
    (nitpick-patch--strip-prefixes)
    (buffer-string)))

(ert-deftest nitpick-test-patch-strips-the-path-prefixes ()
  "magit's washer reads what `--no-prefix' writes; a forge serves prefixes."
  (should (equal (nitpick-test--stripped
                  "diff --git a/src/a.el b/src/a.el\nindex 1..2 100644\n--- a/src/a.el\n+++ b/src/a.el\n@@ -1 +1 @@\n-old\n+new\n")
                 "diff --git src/a.el src/a.el\nindex 1..2 100644\n--- src/a.el\n+++ src/a.el\n@@ -1 +1 @@\n-old\n+new\n")))

(ert-deftest nitpick-test-patch-strips-a-path-with-a-space-in-it ()
  "git quotes the unusual characters but not a space, so the names are equal."
  (should (equal (nitpick-test--stripped "diff --git a/with space.el b/with space.el\n")
                 "diff --git with space.el with space.el\n")))

(ert-deftest nitpick-test-patch-keeps-dev-null ()
  "The side an added or deleted file does not have is not a path."
  (should (equal (nitpick-test--stripped
                  "diff --git a/new.el b/new.el\nnew file mode 100644\n--- /dev/null\n+++ b/new.el\n")
                 "diff --git new.el new.el\nnew file mode 100644\n--- /dev/null\n+++ new.el\n")))

(ert-deftest nitpick-test-patch-keeps-both-names-of-a-rename ()
  "The two names differ, so only the ones git writes unprefixed stand."
  (should (equal (nitpick-test--stripped
                  "diff --git a/old.el b/new.el\nrename from old.el\nrename to new.el\n--- a/old.el\n+++ b/new.el\n")
                 "diff --git a/old.el b/new.el\nrename from old.el\nrename to new.el\n--- old.el\n+++ new.el\n")))

(ert-deftest nitpick-test-patch-strips-a-binary-header ()
  "A binary file has no `---' lines, so this header is the only name magit gets."
  (should (equal (nitpick-test--stripped
                  "diff --git a/logo.png b/logo.png\nindex 1..2 100644\nBinary files a/logo.png and b/logo.png differ\n")
                 "diff --git logo.png logo.png\nindex 1..2 100644\nBinary files logo.png and logo.png differ\n")))

(ert-deftest nitpick-test-patch-leaves-a-patch-of-a-patch-alone ()
  "Inside a hunk, a line that looks like a header is content."
  (let ((patch (concat "diff --git a/p.diff b/p.diff\n"
                       "--- a/p.diff\n"
                       "+++ b/p.diff\n"
                       "@@ -1,2 +1,2 @@\n"
                       "-diff --git a/x b/x\n"
                       "+--- a/y\n")))
    (should (equal (nitpick-test--stripped patch)
                   (concat "diff --git p.diff p.diff\n"
                           "--- p.diff\n"
                           "+++ p.diff\n"
                           "@@ -1,2 +1,2 @@\n"
                           "-diff --git a/x b/x\n"
                           "+--- a/y\n")))))

(ert-deftest nitpick-test-patch-buffer-remaps-the-visit-keys ()
  "RET on a hunk is bound in magit's section maps, which outrank a mode map."
  (should (eq (lookup-key nitpick-patch-mode-map [remap nitpick-visit])
              #'nitpick-patch-visit))
  (should (eq (lookup-key nitpick-patch-mode-map [remap nitpick-visit-other])
              #'nitpick-patch-visit))
  (should (eq (lookup-key nitpick-patch-mode-map [remap nitpick-comment])
              #'nitpick-patch-comment)))

;;;; Checking a pull request out

(defmacro nitpick-test--with-errors (text &rest body)
  "Run BODY with `buffer' bound to a stderr buffer holding TEXT."
  (declare (indent 1))
  `(let ((buffer (generate-new-buffer " *nitpick-test-errors*")))
     (unwind-protect
         (progn (with-current-buffer buffer (insert ,text)) ,@body)
       (kill-buffer buffer))))

(defun nitpick-test--job (&rest props)
  "Return a job plist with a live-looking process and PROPS."
  (append props (list :process 'live)))

(defmacro nitpick-test--with-jobs (jobs &rest body)
  "Run BODY with JOBS registered and every registered process alive."
  (declare (indent 1))
  `(nitpick-test--with-stubs
       ((process-live-p (lambda (process) (eq process 'live))))
     (let ((nitpick-pr--jobs ,jobs))
       ,@body)))

(ert-deftest nitpick-test-pr-reads-the-worktree-off-the-last-line ()
  "`git pr' prints the path last, and only on stdout."
  (nitpick-test--with-stubs
      ((file-directory-p (lambda (_path) t)))
    (should (equal (nitpick-pr--worktree "reusing session\n/tmp/wt/PROJ-1-feat\n")
                   "/tmp/wt/PROJ-1-feat"))))

(ert-deftest nitpick-test-pr-worktree-must-be-a-directory ()
  "Anything else printed is progress, not a path."
  (nitpick-test--with-stubs
      ((file-directory-p (lambda (_path) nil)))
    (should-not (nitpick-pr--worktree "git pr: reusing session\n"))))

(ert-deftest nitpick-test-pr-complaint-is-the-last-line ()
  "Progress comes first; the reason it stopped is what it said last."
  (nitpick-test--with-errors
      "git pr: fetching refs/pull/7/head\ngit pr: no clone of github.com/o/r\n"
    (should (equal (nitpick-pr--complaint buffer)
                   "git pr: no clone of github.com/o/r"))))

(ert-deftest nitpick-test-pr-complaint-of-an-empty-buffer-is-nothing ()
  "A failure that said nothing must not be reported as an empty line."
  (nitpick-test--with-errors ""
    (should-not (nitpick-pr--complaint buffer))))

(ert-deftest nitpick-test-pr-progress-ignores-what-is-not-progress ()
  "Before git starts counting there is nothing to report but our own line."
  (nitpick-test--with-errors "git pr: cloning git@github.com:o/r.git into /cache/o/r\n"
    (should-not (nitpick-pr--progress buffer))))

(ert-deftest nitpick-test-pr-progress-is-the-last-return-chunk ()
  "Git overwrites one line with `\\r', so the percent is not on a line of its own."
  (nitpick-test--with-errors
      "Cloning into bare repository\nReceiving objects:   1% (1/7540)\rReceiving objects:  43% (3243/7540)\r"
    (should (equal (nitpick-pr--progress buffer)
                   "Receiving objects:  43% (3243/7540)"))))

(ert-deftest nitpick-test-pr-cloned-p-reads-what-git-pr-said ()
  "Nothing is cloned when the repository was already there, and saying so would lie."
  (nitpick-test--with-errors "git pr: cloning github.com/o/r into /cache/o/r\n"
    (should (nitpick-pr--cloned-p buffer)))
  (nitpick-test--with-errors "git pr: reusing existing worktree at /wt/pr-7\n"
    (should-not (nitpick-pr--cloned-p buffer))))

(ert-deftest nitpick-test-pr-clone-flags-per-phase ()
  "A clone job stops at the clone; a checkout job may make one on the way."
  (should (equal (nitpick-pr--flags 'clone) '("--clone-only")))
  (let ((nitpick-pr-clone 'prefetch))
    (should (equal (nitpick-pr--flags 'checkout) '("--clone"))))
  (let ((nitpick-pr-clone 'on-demand))
    (should (equal (nitpick-pr--flags 'checkout) '("--clone"))))
  (let ((nitpick-pr-clone nil))
    (should-not (nitpick-pr--flags 'checkout))))

(ert-deftest nitpick-test-pr-clone-directory-reaches-the-process ()
  "And is absent when unset, so the default stays `git pr's to pick."
  (let ((nitpick-pr-clone-directory "/data/clones"))
    (should (member "GIT_PR_CLONE_ROOT=/data/clones" (nitpick-pr--environment))))
  (let ((nitpick-pr-clone-directory nil))
    (should-not (seq-find (lambda (entry)
                            (string-prefix-p "GIT_PR_CLONE_ROOT=" entry))
                          (nitpick-pr--environment)))))

(ert-deftest nitpick-test-pr-land-opens-what-the-checkout-made ()
  "Which is what the pane re-reads itself from."
  (let ((landed nil))
    (nitpick-test--with-stubs
        ((file-directory-p (lambda (_path) t)))
      (nitpick-test--with-jobs
          (list (cons "o/r#7"
                      (nitpick-test--job
                       :phase 'checkout :file "a.el"
                       :pending (lambda (root) (setq landed root)))))
        (nitpick-pr--land '(:label "o/r#7") 0 "/tmp/wt\n")
        (should (equal landed "/tmp/wt"))
        ;; And the job is forgotten, so the next `o' starts a new one.
        (should-not nitpick-pr--jobs)))))

(ert-deftest nitpick-test-pr-land-failure-opens-nothing-and-says-why ()
  "A fetch that failed must not send the pane at a worktree that is not there."
  (let ((landed nil))
    (nitpick-test--with-errors "fatal: could not read Username\n"
      (nitpick-test--with-jobs
          (list (cons "o/r#7"
                      (nitpick-test--job
                       :phase 'checkout :errors buffer
                       :pending (lambda (root) (setq landed root)))))
        (should (equal (nitpick-test--messaged
                        (lambda () (nitpick-pr--land '(:label "o/r#7") 1 "")))
                       "nitpick-pr: fatal: could not read Username"))
        (should-not landed)))))

(ert-deftest nitpick-test-pr-land-failure-without-a-reason-names-the-buffer ()
  "Nothing on stderr leaves the buffer as the only place left to look."
  (nitpick-test--with-errors ""
    (nitpick-test--with-jobs
        (list (cons "o/r#7" (nitpick-test--job :phase 'checkout :errors buffer)))
      (should (string-match-p "git pr failed for o/r#7"
                              (nitpick-test--messaged
                               (lambda ()
                                 (nitpick-pr--land '(:label "o/r#7") 1 ""))))))))

(ert-deftest nitpick-test-pr-land-of-a-clone-starts-what-waited-for-it ()
  "The visit that asked for the files carries on where it left off."
  (let ((started nil)
        (pending (lambda (_root) nil)))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (_pr phase &optional file callback)
                              (setq started (list phase file callback)))))
      (nitpick-test--with-errors "git pr: cloning github.com/o/r into /cache/o/r\n"
        (nitpick-test--with-jobs
            (list (cons "o/r#7"
                        (nitpick-test--job :phase 'clone :errors buffer
                                           :file "a.el" :pending pending)))
          (nitpick-pr--land '(:label "o/r#7") 0 "/cache/o/r\n")
          (should (equal started (list 'checkout "a.el" pending))))))))

(ert-deftest nitpick-test-pr-land-of-a-prefetch-waits-for-nothing ()
  "A clone nobody asked to visit yet is the end of it."
  (let ((started nil))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (&rest args) (setq started args))))
      (nitpick-test--with-errors "git pr: cloning github.com/o/r into /cache/o/r\n"
        (nitpick-test--with-jobs
            (list (cons "o/r#7" (nitpick-test--job :phase 'clone :errors buffer)))
          (nitpick-pr--land '(:label "o/r#7") 0 "/cache/o/r\n")
          (should-not started))))))

(ert-deftest nitpick-test-pr-check-out-joins-the-job-in-flight ()
  "Two `o's are one `git pr': the second waits on the clone the first started."
  (let ((started nil)
        (callback (lambda (_root) nil)))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (&rest args) (setq started args))))
      (nitpick-test--with-errors "Receiving objects:  43% (3243/7540)\r"
        (let ((job (nitpick-test--job :phase 'clone :errors buffer)))
          (nitpick-test--with-jobs (list (cons "o/r#7" job))
            (should (string-match-p
                     "cloning o/r#7 - Receiving objects:  43% (3243/7540) - will open a\\.el"
                     (nitpick-test--messaged
                      (lambda ()
                        (nitpick-pr--check-out '(:label "o/r#7") "a.el" callback)))))
            (should-not started)
            (should (eq (plist-get job :pending) callback))
            (should (equal (plist-get job :file) "a.el"))))))))

(ert-deftest nitpick-test-pr-check-out-starts-one-when-nothing-runs ()
  "The ordinary case, and the only one under `nitpick-pr-clone' nil."
  (let ((started nil)
        (callback (lambda (_root) nil)))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (_pr phase &optional file cb)
                              (setq started (list phase file cb)))))
      (nitpick-test--with-jobs nil
        (nitpick-pr--check-out '(:label "o/r#7") "a.el" callback)
        (should (equal started (list 'checkout "a.el" callback)))))))

(ert-deftest nitpick-test-pr-prefetch-only-when-asked ()
  "`prefetch' starts the clone as the pane opens; the other two do not."
  (let ((started nil))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (_pr phase &rest _) (push phase started))))
      (nitpick-test--with-jobs nil
        (let ((nitpick-pr-clone 'prefetch))
          (nitpick-pr--prefetch '(:label "o/r#7")))
        (let ((nitpick-pr-clone 'on-demand))
          (nitpick-pr--prefetch '(:label "o/r#7")))
        (let ((nitpick-pr-clone nil))
          (nitpick-pr--prefetch '(:label "o/r#7")))
        (should (equal started '(clone)))))))

(ert-deftest nitpick-test-pr-prefetch-does-not-double-a-job ()
  "Reading the same pull request again joins what is already running."
  (let ((started nil)
        (nitpick-pr-clone 'prefetch))
    (nitpick-test--with-stubs
        ((nitpick-pr--start (lambda (&rest args) (setq started args))))
      (nitpick-test--with-jobs
          (list (cons "o/r#7" (nitpick-test--job :phase 'clone)))
        (nitpick-pr--prefetch '(:label "o/r#7"))
        (should-not started)))))

(ert-deftest nitpick-test-pr-prefetch-survives-a-missing-git-pr ()
  "A tool that is not installed must not stop a pull request from opening."
  (let ((nitpick-pr-clone 'prefetch))
    (nitpick-test--with-stubs
        ((nitpick-pr--git-pr (lambda () (user-error "`git pr' is not available"))))
      (nitpick-test--with-jobs nil
        (should (string-match-p "not prefetching o/r#7"
                                (nitpick-test--messaged
                                 (lambda ()
                                   (nitpick-pr--prefetch '(:label "o/r#7"))))))))))

(ert-deftest nitpick-test-pr-job-forgets-a-process-that-stopped ()
  "Otherwise a job that failed would swallow every `o' after it."
  (nitpick-test--with-stubs
      ((process-live-p (lambda (_process) nil)))
    (let ((nitpick-pr--jobs (list (cons "o/r#7" (list :process 'dead)))))
      (should-not (nitpick-pr--job "o/r#7"))
      (should-not nitpick-pr--jobs))))

;;;; The Org review document

(ert-deftest nitpick-test-org-parses-every-remote-spelling ()
  "Host and repository must come out of all the URL forms git accepts."
  (dolist (case '(("git@github.com:dlvhdr/gh-dash.git" "github.com" "dlvhdr/gh-dash")
                  ("git@github.com:dlvhdr/gh-dash"     "github.com" "dlvhdr/gh-dash")
                  ("https://github.com/dlvhdr/gh-dash.git" "github.com" "dlvhdr/gh-dash")
                  ("https://github.com/dlvhdr/gh-dash/"    "github.com" "dlvhdr/gh-dash")
                  ("ssh://git@git.gutimore.net:22/gutimore/dotless.git"
                   "git.gutimore.net" "gutimore/dotless")
                  ("https://git.gutimore.net/gutimore/dotless"
                   "git.gutimore.net" "gutimore/dotless")
                  ;; a nested GitLab group is still one repository path
                  ("https://gitlab.com/grp/sub/proj.git"
                   "gitlab.com" "grp/sub/proj")))
    (let ((got (nitpick-org--parse-remote (nth 0 case))))
      (should (equal (car got) (nth 1 case)))
      (should (equal (cdr got) (nth 2 case))))))

(ert-deftest nitpick-test-org-refuses-a-remote-with-no-repository ()
  "A bare host names no repository, so it must not be read as one."
  (should-not (nitpick-org--parse-remote "https://github.com"))
  (should-not (nitpick-org--parse-remote "git@github.com:"))
  (should-not (nitpick-org--parse-remote nil)))

(ert-deftest nitpick-test-org-files-a-review-by-host-repo-and-number ()
  (let ((nitpick-org-directory "/tmp/reviews"))
    ;; The branch is in the name so the directory reads as something
    (should (equal (nitpick-org-file '((host . "github.com")
                                       (repo . "dlvhdr/gh-dash")
                                       (number . 447)
                                       (branch . "fix/table-width")))
                   "/tmp/reviews/github.com/dlvhdr/gh-dash/447-fix-table-width.org"))
    ;; and the number alone when there is no branch to name
    (should (equal (nitpick-org-file '((host . "github.com")
                                       (repo . "dlvhdr/gh-dash")
                                       (number . 447)))
                   "/tmp/reviews/github.com/dlvhdr/gh-dash/447.org"))))

(ert-deftest nitpick-test-org-makes-a-branch-into-one-path-component ()
  "A branch carries slashes, and may carry worse."
  (should (equal (nitpick-org--slug "feature/add-thing") "feature-add-thing"))
  (should (equal (nitpick-org--slug "fix/a//b") "fix-a-b"))
  (should (equal (nitpick-org--slug "release-1.2") "release-1.2"))
  (should (equal (nitpick-org--slug "wip:x") "wip-x"))
  ;; nothing may start with a dot, or be nothing at all
  (should (equal (nitpick-org--slug ".hidden") "hidden"))
  (should-not (nitpick-org--slug "---"))
  (should-not (nitpick-org--slug ""))
  (should-not (nitpick-org--slug nil)))

(ert-deftest nitpick-test-org-finds-a-review-by-its-number ()
  "The number identifies a review; the branch in the name is there to read.
A head branch renamed mid-review must not strand the document or start a
second one beside it, and a document written before the name carried a branch
has to keep working."
  (let* ((root (make-temp-file "nitpick-names" t))
         (nitpick-org-directory root)
         (dir (expand-file-name "h.example/o/r" root)))
    (unwind-protect
        (progn
          (make-directory dir t)
          ;; nothing written yet
          (should-not (nitpick-org-existing-file
                       '((host . "h.example") (repo . "o/r") (number . 42))))
          (with-temp-file (expand-file-name "42-feature-add-thing.org" dir)
            (insert "#+NITPICK_PR: 42
"))
          (dolist (branch '("feature/add-thing" "feature/renamed" nil))
            (should (equal (nitpick-org-existing-file
                            `((host . "h.example") (repo . "o/r")
                              (number . 42) (branch . ,branch)))
                           (expand-file-name "42-feature-add-thing.org" dir))))
          ;; the older spelling, by number alone
          (with-temp-file (expand-file-name "7.org" dir) (insert "#+NITPICK_PR: 7
"))
          (should (equal (nitpick-org-existing-file
                          '((host . "h.example") (repo . "o/r") (number . 7)
                            (branch . "whatever")))
                         (expand-file-name "7.org" dir)))
          ;; and a number that only prefixes another is not a match
          (should-not (nitpick-org-existing-file
                       '((host . "h.example") (repo . "o/r") (number . 4)))))
      (delete-directory root t))))

(ert-deftest nitpick-test-org-names-a-src-language-from-the-file-name ()
  ;; Emacs maps .go to the `go-ts-mode-maybe' dispatcher, not to a mode
  (should (equal (nitpick-org--src-lang "ui/table.go") "go"))
  (should (equal (nitpick-org--src-lang "lisp/thing.el") "emacs-lisp"))
  (should (equal (nitpick-org--src-lang "run.sh") "sh"))
  ;; a plain text file has no language worth naming
  (should-not (nitpick-org--src-lang "NOTES.txt")))

(ert-deftest nitpick-test-org-preamble-names-the-forge-and-the-pull-request ()
  "The host is what picks the driver at submit time, so it must be recorded."
  (let ((text (nitpick-org--preamble '((host . "git.gutimore.net")
                                       (repo . "gutimore/dotless")
                                       (number . 99) (base . "master")
                                       (head . "deadbeef") (root . "/tmp/wt")))))
    (should (string-match-p "^#\\+NITPICK_HOST: git\\.gutimore\\.net$" text))
    (should (string-match-p "^#\\+NITPICK_REPO: gutimore/dotless$" text))
    (should (string-match-p "^#\\+NITPICK_PR: 99$" text))
    (should (string-match-p "^#\\+NITPICK_BASE: master$" text))
    (should (string-match-p "^#\\+NITPICK_HEAD: deadbeef$" text))
    ;; The checkout the comments were read in, so drift can be noticed later
    (should (string-match-p "^#\\+NITPICK_WORKTREE: /tmp/wt$" text))
    ;; and the one line of the preamble that can be pasted into a browser
    (should (string-match-p
             "^#\\+NITPICK_URL: https://git\\.gutimore\\.net/gutimore/dotless/pulls/99$"
             text))))

(ert-deftest nitpick-test-org-preamble-omits-a-url-it-cannot-build ()
  "A host no format is known for gets no URL line rather than a wrong one."
  (let ((text (nitpick-org--preamble '((host . "git.example.invalid")
                                       (repo . "o/r") (number . 1)
                                       (base . "main") (head . "abc")
                                       (root . "/tmp/wt")))))
    (should (string-match-p "^#\\+NITPICK_PR: 1$" text))
    (should-not (string-match-p "NITPICK_URL" text))))

(ert-deftest nitpick-test-org-backfills-the-url-into-an-older-document ()
  "A review drafted before the URL keyword existed still answers where it is."
  (let ((ctx '((host . "github.com") (repo . "o/r") (number . 7)
               (base . "main") (head . "abc1234") (root . "/tmp/wt"))))
    (with-temp-buffer
      (insert "#+TITLE: Review of o/r#7\n#+NITPICK_HOST: github.com\n"
              "#+NITPICK_REPO: o/r\n#+NITPICK_PR: 7\n#+NITPICK_BASE: main\n")
      (nitpick-org--ensure-preamble ctx)
      (nitpick-org--ensure-preamble ctx)
      (goto-char (point-min))
      (should (= 1 (count-matches "^#\\+NITPICK_URL:" (point-min) (point-max))))
      (should (string-match-p
               "^#\\+NITPICK_PR: 7\n#\\+NITPICK_URL: https://github\\.com/o/r/pull/7$"
               (buffer-string)))
      ;; nothing else is rewritten
      (should (= 1 (count-matches "^#\\+NITPICK_PR:" (point-min) (point-max)))))))

(ert-deftest nitpick-test-org-seeds-a-preamble-only-once ()
  "Re-capturing into a document must not stack a second preamble on it."
  (let ((ctx '((host . "github.com") (repo . "o/r") (number . 7)
               (base . "main") (head . "abc1234") (root . "/tmp/wt"))))
    (with-temp-buffer
      (nitpick-org--ensure-preamble ctx)
      (nitpick-org--ensure-preamble ctx)
      (goto-char (point-min))
      (should (= 1 (count-matches "^#\\+NITPICK_PR:" (point-min) (point-max)))))))

(ert-deftest nitpick-test-org-entry-records-the-anchor-as-properties ()
  "What the forge is told is these properties, so each one must be written."
  (let ((text (nitpick-org--entry
               '((root . "/tmp/wt") (path . "ui/table.go") (line . 124)
                 (start-line . 120) (side . "RIGHT"))
               '((head . "9f2c1ab") (base . "main")))))
    (should (string-match-p "^\\* ui/table\\.go:120-124$" text))
    (should (string-match-p ":NITPICK_PATH: +ui/table\\.go$" text))
    (should (string-match-p ":NITPICK_START_LINE: +120$" text))
    (should (string-match-p ":NITPICK_LINE: +124$" text))
    (should (string-match-p ":NITPICK_SIDE: +RIGHT$" text))
    (should (string-match-p ":NITPICK_COMMIT: +9f2c1ab$" text))
    ;; capture leaves point where the prose goes, after the quoted lines
    (should (string-suffix-p "%?" text))))

(ert-deftest nitpick-test-org-entry-omits-a-start-line-for-one-line ()
  "A single line is not a range, and a start equal to the end reads as one."
  (let ((text (nitpick-org--entry
               '((root . "/tmp/wt") (path . "a.el") (line . 12)
                 (start-line) (side . "RIGHT"))
               '((head . "abc1234")))))
    (should (string-match-p "^\\* a\\.el:12$" text))
    (should-not (string-match-p "NITPICK_START_LINE" text))))

(ert-deftest nitpick-test-org-quotes-the-lines-under-review ()
  "The quoted lines are what a drifted review is re-anchored from."
  (let* ((dir (make-temp-file "nitpick-org" t))
         (file (expand-file-name "a.el" dir)))
    (unwind-protect
        (progn
          (with-temp-file file (insert "one\ntwo\nthree\nfour\n"))
          (let ((text (nitpick-org--quote
                       `((root . ,dir) (path . "a.el") (line . 3)
                         (start-line . 2) (side . "RIGHT"))
                       '((base . "main")))))
            (should (string-match-p "#\\+begin_src emacs-lisp\n" text))
            (should (string-match-p "two\nthree\n" text))
            (should-not (string-match-p "one" text))
            (should-not (string-match-p "four" text))))
      (delete-directory dir t))))

(ert-deftest nitpick-test-org-quote-is-empty-when-the-lines-are-unreadable ()
  "A missing file must not abort the capture: the prose is the point."
  (should (equal (nitpick-org--quote
                  '((root . "/nonexistent") (path . "a.el") (line . 1)
                    (start-line) (side . "RIGHT"))
                  '((base . "main")))
                 "")))

(ert-deftest nitpick-test-org-believes-a-pane-over-git ()
  "A pane that opened a pull request knows it; git can only guess."
  (let ((nitpick-org-pr-context-functions
         (list (lambda (root) `((root . ,root) (host . "codeberg.org")
                                (repo . "o/r") (number . 3))))))
    (nitpick-test--with-stubs
        ((magit-toplevel (lambda (&rest _) "/tmp/wt"))
         (magit-git-string (lambda (&rest _) (error "git must not be asked"))))
      (should (equal (alist-get 'host (nitpick-org-pr-context)) "codeberg.org"))
      (should (equal (alist-get 'number (nitpick-org-pr-context)) 3)))))

(ert-deftest nitpick-test-org-reads-a-github-pull-request-from-gh ()
  (nitpick-test--with-stubs
      ((nitpick--remote (lambda () "origin"))
       (magit-git-string
        (lambda (&rest args)
          (if (equal args '("remote" "get-url" "origin"))
              "git@github.com:dlvhdr/gh-dash.git"
            "localsha")))
       (nitpick--pr-ctx (lambda (&rest _)
                          '((number . 447) (base . "main") (head . "9f2c1ab")))))
    (let ((ctx (nitpick-org--pr-context-from-git "/tmp/wt")))
      (should (equal (alist-get 'host ctx) "github.com"))
      (should (equal (alist-get 'repo ctx) "dlvhdr/gh-dash"))
      (should (equal (alist-get 'number ctx) 447))
      (should (equal (alist-get 'head ctx) "9f2c1ab")))))

(ert-deftest nitpick-test-org-asks-for-the-number-off-github ()
  "Forgejo has no `gh', and offline neither has GitHub: ask, do not fail."
  (nitpick-test--with-stubs
      ((nitpick--remote (lambda () "origin"))
       (magit-git-string
        (lambda (&rest args)
          (if (equal args '("remote" "get-url" "origin"))
              "ssh://git@git.gutimore.net/gutimore/dotless.git"
            "localsha")))
       (magit-main-branch (lambda () "master"))
       (read-number (lambda (&rest _) 99))
       (nitpick--pr-ctx (lambda (&rest _) (error "gh must not be called"))))
    (let ((ctx (nitpick-org--pr-context-from-git "/tmp/wt")))
      (should (equal (alist-get 'host ctx) "git.gutimore.net"))
      (should (equal (alist-get 'number ctx) 99))
      (should (equal (alist-get 'base ctx) "master"))
      (should (equal (alist-get 'head ctx) "localsha")))))

(ert-deftest nitpick-test-org-capture-entry-targets-nitpick ()
  "Both halves must be nitpick's, or the capture files itself somewhere else."
  (let ((entry (nitpick-org-capture-entry)))
    (should (equal (nth 0 entry) nitpick-org-capture-key))
    (should (eq (nth 2 entry) 'entry))
    (should (equal (nth 3 entry) '(function nitpick-org-capture-target)))
    (should (equal (nth 4 entry) '(function nitpick-org-capture-template)))
    ;; `org-capture' saves the target buffer even when the capture was
    ;; abandoned, so the saving is ours to do on the finishing path alone
    (should (eq (plist-get (nthcdr 5 entry) :no-save) t))
    (should (eq (plist-get (nthcdr 5 entry) :before-finalize)
                #'nitpick-org--finalize))
    ;; and the selection the comment was drafted on is dropped on both paths
    (should (eq (plist-get (nthcdr 5 entry) :after-finalize)
                #'nitpick-org--release-region))))

(defmacro nitpick-test--capturing (&rest body)
  "Run BODY with a real worktree and review tree, `dir' and `doc' bound.
Only magit and the pull request are stood in for: the capture itself is
`org-capture\='s own, which is the only way to tell what a `C-c C-k\=' leaves
behind."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "nitpick-capture" t))
          (src (expand-file-name "a.el" dir))
          (doc (expand-file-name "h.example/o/r/5.org"
                                 (expand-file-name "reviews" dir)))
          (nitpick-org-directory (expand-file-name "reviews" dir))
          (nitpick-org-pr-context-functions
           (list (lambda (root)
                   `((root . ,root) (host . "h.example") (repo . "o/r")
                     (number . 5) (base . "main") (head . "abc1234"))))))
     (unwind-protect
         (nitpick-test--with-stubs
             ((magit-toplevel (lambda (&rest _) dir))
              (magit-file-relative-name
               (lambda (file &rest _) (file-relative-name file dir)))
              (magit-git-success (lambda (&rest _) t)))
           (with-temp-file src (insert "(one)\n(two)\n(three)\n"))
           ,@body)
       (dolist (buf (buffer-list))
         (when (and (buffer-file-name buf)
                    (string-prefix-p dir (buffer-file-name buf)))
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf)))
       (delete-directory dir t))))

(defun nitpick-test--capture-into (src text &optional abort)
  "Capture TEXT against the first line of SRC, abandoning it when ABORT."
  (find-file src)
  (goto-char (point-min))
  (let ((org-capture-entry (nitpick-org-capture-entry)))
    (org-capture))
  (insert text)
  (if abort (org-capture-kill) (org-capture-finalize)))

(ert-deftest nitpick-test-org-abandoning-the-first-capture-writes-nothing ()
  "`C-c C-k' must leave no review document, not one holding only a preamble."
  (nitpick-test--capturing
    (nitpick-test--capture-into src "abandoned" t)
    (should-not (file-exists-p doc))))

(ert-deftest nitpick-test-org-abandoning-a-later-capture-keeps-the-rest ()
  (nitpick-test--capturing
    (nitpick-test--capture-into src "kept comment")
    (nitpick-test--capture-into src "abandoned" t)
    (with-temp-buffer
      (insert-file-contents doc)
      (should (string-match-p "kept comment" (buffer-string)))
      (should-not (string-match-p "abandoned" (buffer-string)))
      (should (= 1 (count-matches "^#\\+NITPICK_PR:" (point-min) (point-max)))))))

(defun nitpick-test--capture-region (src text &optional abort)
  "Capture TEXT against a region over the first two lines of SRC.
Leaves point in the source buffer, so the caller can ask what became of the
selection the comment was drafted on."
  (find-file src)
  (goto-char (point-min))
  ;; Batch Emacs leaves the mark inert, and the capture reads the region
  ;; through `use-region-p' like any interactive caller would.
  (let ((transient-mark-mode t))
    (push-mark (point) t t)
    (forward-line 2)
    (should (use-region-p))
    (let ((org-capture-entry (nitpick-org-capture-entry)))
      (org-capture))
    (insert text)
    (if abort (org-capture-kill) (org-capture-finalize))))

(ert-deftest nitpick-test-org-filing-a-comment-drops-the-selection ()
  "The anchor is in the document; a live region is only the next key's problem."
  (nitpick-test--capturing
    (nitpick-test--capture-region src "on both lines")
    (with-current-buffer (find-buffer-visiting src)
      (should-not mark-active))))

(ert-deftest nitpick-test-org-abandoning-a-comment-drops-the-selection ()
  "`C-c C-k' must leave no more of a selection behind than `C-c C-c' does."
  (nitpick-test--capturing
    (nitpick-test--capture-region src "abandoned" t)
    (with-current-buffer (find-buffer-visiting src)
      (should-not mark-active))))

(ert-deftest nitpick-test-org-release-region-tolerates-a-dead-buffer ()
  "The buffer a comment was drafted in can be gone by the time this runs."
  (let ((org-capture-plist (list :nitpick-source (generate-new-buffer " dead"))))
    (kill-buffer (plist-get org-capture-plist :nitpick-source))
    (should-not (nitpick-org--release-region))))

(ert-deftest nitpick-test-org-release-region-exits-evil-visual-state ()
  "Evil owns the region while visual state is on, so the state has to go too."
  (let (exited)
    (nitpick-test--with-stubs
        ((evil-visual-state-p (lambda (&rest _) t))
         (evil-exit-visual-state (lambda (&rest _) (setq exited t))))
      (with-temp-buffer
        (let ((org-capture-plist (list :nitpick-source (current-buffer))))
          (nitpick-org--release-region)
          (should exited))))))

(ert-deftest nitpick-test-org-files-a-comment-with-its-anchor-and-its-lines ()
  "The whole path, through `org-capture' itself rather than around it."
  (nitpick-test--capturing
    (nitpick-test--capture-into src "the prose")
    (with-temp-buffer
      (insert-file-contents doc)
      (let ((text (buffer-string)))
        (should (string-match-p "^#\\+NITPICK_HOST: h\\.example$" text))
        (should (string-match-p "^\\* a\\.el:1$" text))
        (should (string-match-p ":NITPICK_LINE: +1$" text))
        (should (string-match-p ":NITPICK_COMMIT: +abc1234$" text))
        (should (string-match-p "#\\+begin_src emacs-lisp\n(one)\n#\\+end_src" text))
        (should (string-match-p "the prose" text))))))

(ert-deftest nitpick-test-org-registers-its-template-once ()
  "Registering twice must replace nitpick's entry, not add a second one."
  (let ((org-capture-templates '(("t" "Task" entry (file "t.org") "* %?"))))
    (nitpick-org-register-capture-template)
    (nitpick-org-register-capture-template)
    (should (= 1 (cl-count nitpick-org-capture-key org-capture-templates
                           :key #'car :test #'equal)))
    ;; the user's own templates survive, and keep their place
    (should (equal (car (car org-capture-templates)) "t"))))

;;;; Opening the pull request

(ert-deftest nitpick-test-org-document-url-is-the-one-it-was-written-with ()
  (nitpick-test--in-review
    (should (equal (nitpick-org-document-url)
                   "https://git.gutimore.net/gutimore/dotless/pulls/99"))))

(ert-deftest nitpick-test-org-document-url-rebuilds-an-older-documents ()
  "A document that predates the URL keyword still names its pull request."
  (with-temp-buffer
    (insert (string-replace
             "#+NITPICK_URL: https://git.gutimore.net/gutimore/dotless/pulls/99\n"
             "" nitpick-test--review-doc))
    (org-mode)
    (should (equal (nitpick-org-document-url)
                   "https://git.gutimore.net/gutimore/dotless/pulls/99"))))

(ert-deftest nitpick-test-org-document-url-of-anything-else-is-nothing ()
  "So the command falls through to the repository at point, rather than here."
  (with-temp-buffer
    (insert "not a review\n")
    (should-not (nitpick-org-document-url))
    (org-mode)
    (should-not (nitpick-org-document-url))))

(ert-deftest nitpick-test-org-browse-opens-the-documents-pull-request ()
  (let (opened)
    (nitpick-test--with-stubs
        ((browse-url (lambda (url &rest _) (setq opened url)))
         (nitpick-org-pr-context (lambda (&rest _) (error "the document answers"))))
      (nitpick-test--in-review
        (nitpick-org-browse)
        (should (equal opened
                       "https://git.gutimore.net/gutimore/dotless/pulls/99"))))))

(ert-deftest nitpick-test-org-browse-outside-a-document-asks-the-repository ()
  "Pressed over a diff or a worktree, it opens what a comment would file against."
  (let (opened)
    (nitpick-test--with-stubs
        ((browse-url (lambda (url &rest _) (setq opened url)))
         (nitpick-org-pr-context
          (lambda (&rest _) '((host . "github.com") (repo . "o/r") (number . 7)))))
      (with-temp-buffer
        (nitpick-org-browse)
        (should (equal opened "https://github.com/o/r/pull/7"))))))

(ert-deftest nitpick-test-org-browse-refuses-a-host-it-knows-no-url-for ()
  "Better than opening a guessed path that 404s."
  (nitpick-test--with-stubs
      ((browse-url (lambda (&rest _) (error "nothing to open")))
       (nitpick-org-pr-context
        (lambda (&rest _) '((host . "git.example") (repo . "o/r") (number . 7)))))
    (with-temp-buffer
      (should-error (nitpick-org-browse) :type 'user-error))))

(ert-deftest nitpick-test-browse-routes-to-the-org-document ()
  "The verb is destination-blind: a pull request is read in a browser either way."
  (let (called)
    (nitpick-test--with-stubs
        ((nitpick-org-browse (lambda (&rest _) (setq called t))))
      (dolist (nitpick-draft-destination '(org github))
        (setq called nil)
        (nitpick-browse)
        (should called)))))

(ert-deftest nitpick-test-org-capture-target-needs-a-pull-request ()
  "Picked from the menu outside a review, it must say so, not file a stray."
  (let ((org-capture-plist nil))
    (should-error (nitpick-org-capture-target) :type 'user-error)))

;;;; Destination dispatch

(ert-deftest nitpick-test-comment-routes-by-destination ()
  "The public verb keeps its name, so only where it files may change."
  (let (called)
    (nitpick-test--with-stubs
        ((nitpick-gh-comment (lambda (&rest _) (setq called 'github)))
         (nitpick-org-comment (lambda (&rest _) (setq called 'org))))
      (let ((nitpick-draft-destination 'github))
        (nitpick-comment)
        (should (eq called 'github)))
      (let ((nitpick-draft-destination 'org))
        (nitpick-comment)
        (should (eq called 'org))))))

(ert-deftest nitpick-test-list-routes-by-destination ()
  (let (called)
    (nitpick-test--with-stubs
        ((nitpick-gh-list (lambda (&rest _) (setq called 'github)))
         (nitpick-org-visit (lambda (&rest _) (setq called 'org))))
      (let ((nitpick-draft-destination 'github))
        (nitpick-list)
        (should (eq called 'github)))
      (let ((nitpick-draft-destination 'org))
        (nitpick-list)
        (should (eq called 'org))))))

(ert-deftest nitpick-test-submit-of-an-org-review-points-at-the-document ()
  "An Org review is posted from what you last read, not from a buffer away."
  (let ((nitpick-draft-destination 'org))
    (should-error (nitpick-submit) :type 'user-error)))

(ert-deftest nitpick-test-submit-still-submits-a-github-pending-review ()
  (let (called)
    (nitpick-test--with-stubs
        ((nitpick-gh-submit (lambda (&rest _) (setq called t))))
      (let ((nitpick-draft-destination 'github))
        (nitpick-submit 'approve)
        (should called)))))


;;;; Exporting a review document

(defconst nitpick-test--review-doc
  (concat "#+TITLE: Review of gutimore/dotless#99\n"
          "#+NITPICK_HOST: git.gutimore.net\n"
          "#+NITPICK_REPO: gutimore/dotless\n"
          "#+NITPICK_PR: 99\n"
          "#+NITPICK_URL: https://git.gutimore.net/gutimore/dotless/pulls/99\n"
          "#+NITPICK_BASE: master\n"
          "#+NITPICK_HEAD: 9f2c1ab\n"
          ;; a leftover from when the verdict was a keyword: ignored now
          "#+NITPICK_VERDICT: REQUEST_CHANGES\n\n"
          "* Summary\n\nTwo things to fix.\n\n"
          "* ui/table.go:120-124\n"
          ":PROPERTIES:\n"
          ":NITPICK_PATH:       ui/table.go\n"
          ":NITPICK_START_LINE: 120\n"
          ":NITPICK_LINE:       124\n"
          ":NITPICK_SIDE:       RIGHT\n"
          ":NITPICK_COMMIT:     9f2c1ab\n"
          ":END:\n\n"
          "#+attr_nitpick: :quote t\n"
          "#+begin_src go\nfor _, row := range rows {\n#+end_src\n\n"
          "This ignores the error from =draw()=, which is /always/ wrong.\n\n"
          "#+begin_src go\nif err := draw(row); err != nil {\n#+end_src\n")
  "A review document as `nitpick-org' writes one, plus a hand-written summary.")

(defmacro nitpick-test--in-review (&rest body)
  "Run BODY in an Org buffer holding `nitpick-test--review-doc'."
  (declare (indent 0))
  `(with-temp-buffer
     (insert nitpick-test--review-doc)
     (org-mode)
     ,@body))

(defmacro nitpick-test--answering-worktree (dir &rest body)
  "Run BODY answering DIR when asked which worktree to compare against.
`nitpick-test--review-doc' records none, the way a hand-written document
would; a captured one always carries the checkout it was read in."
  (declare (indent 1))
  `(nitpick-test--with-stubs
       ((read-directory-name (lambda (&rest _) ,dir)))
     ,@body))

(ert-deftest nitpick-test-export-reads-the-forge-off-the-keywords ()
  "The host picks the driver, so it has to survive the round trip."
  (nitpick-test--in-review
    (let ((review (nitpick-export-review)))
      (should (equal (alist-get 'host review) "git.gutimore.net"))
      (should (equal (alist-get 'repo review) "gutimore/dotless"))
      (should (equal (alist-get 'pr review) "99"))
      (should (equal (alist-get 'url review)
                     "https://git.gutimore.net/gutimore/dotless/pulls/99"))
      (should (equal (alist-get 'base review) "master"))
      (should (equal (alist-get 'head review) "9f2c1ab"))
      ;; the document names no verdict any more: a plain comment unless the
      ;; submit key says otherwise, whatever a leftover keyword says
      (should (equal (alist-get 'verdict review) "COMMENT")))))

(ert-deftest nitpick-test-export-separates-the-summary-from-the-comments ()
  "An entry with no anchor is the review's own body, not a comment on a line."
  (nitpick-test--in-review
    (let ((review (nitpick-export-review)))
      (should (equal (alist-get 'summary review) "Two things to fix."))
      (should (= 1 (length (alist-get 'comments review)))))))

(ert-deftest nitpick-test-export-carries-the-anchor-of-each-comment ()
  (nitpick-test--in-review
    (let ((comment (car (alist-get 'comments (nitpick-export-review)))))
      (should (equal (alist-get 'path comment) "ui/table.go"))
      (should (equal (alist-get 'start-line comment) 120))
      (should (equal (alist-get 'line comment) 124))
      (should (equal (alist-get 'side comment) "RIGHT"))
      (should (equal (alist-get 'commit comment) "9f2c1ab")))))

(ert-deftest nitpick-test-export-posts-the-prose-and-not-the-record ()
  "The quoted lines are nitpick's record; the forge shows the diff itself."
  (nitpick-test--in-review
    (let ((body (alist-get 'body (car (alist-get 'comments (nitpick-export-review))))))
      (should (string-match-p "This ignores the error" body))
      ;; Org markup became Markdown: verbatim to code, emphasis to emphasis
      (should (string-match-p "`draw()`" body))
      (should (string-match-p "\\*always\\*" body))
      ;; the attributed block is gone, the reviewer's own block is not
      (should-not (string-match-p "for _, row := range rows" body))
      (should (string-match-p "```go\nif err := draw(row); err != nil {\n```" body))
      ;; and nothing of the drawer leaks into what gets posted
      (should-not (string-match-p "NITPICK_" body)))))

(ert-deftest nitpick-test-export-unfills-the-prose-it-posts ()
  "A forge reads a newline inside a comment as a line break, so prose filled
at 80 columns arrives broken at every fill column.  The document keeps its
fill; what is posted does not."
  (with-temp-buffer
    (insert "#+NITPICK_HOST: github.com\n#+NITPICK_REPO: o/r\n#+NITPICK_PR: 7\n\n"
            "* Summary\n\n"
            "The first sentence runs on\nover three source lines\nand is one paragraph.\n\n"
            "A second paragraph, also\nfilled.\n\n"
            "- a bullet that wraps\n  onto a second line\n\n"
            "#+begin_src go\nfoo()\nbar()\n#+end_src\n\n"
            "A line ending in a break\\\\\nkeeps it.\n")
    (org-mode)
    (let ((summary (alist-get 'summary (nitpick-export-review))))
      (should (string-match-p
               "^The first sentence runs on over three source lines and is one paragraph\\.$"
               summary))
      ;; a blank line is still a paragraph, not one run-on comment
      (should (string-match-p "paragraph\\.\n\nA second paragraph, also filled\\." summary))
      (should (string-match-p "^- +a bullet that wraps onto a second line$" summary))
      ;; a fenced block is not prose and keeps every line it had
      (should (string-match-p "```go\nfoo()\nbar()\n```" summary))
      ;; and an explicit Org line break is a break the reviewer asked for
      (should (string-match-p "A line ending in a break  \nkeeps it\\." summary)))))

(ert-deftest nitpick-test-export-refuses-a-document-naming-no-forge ()
  "Posting half a review to a guessed forge is worse than refusing to post."
  (dolist (kw '("#+NITPICK_HOST: git.gutimore.net\n"
                "#+NITPICK_REPO: gutimore/dotless\n"
                "#+NITPICK_PR: 99\n"))
    (with-temp-buffer
      (insert (string-replace kw "" nitpick-test--review-doc))
      (org-mode)
      (should-error (nitpick-export--check (nitpick-export-review))
                    :type 'user-error))))

(ert-deftest nitpick-test-export-refuses-a-verdict-no-forge-knows ()
  "Only a caller of its own can get this wrong now, and it still is refused."
  (nitpick-test--in-review
    (let ((review (nitpick-export-review)))
      (setf (alist-get 'verdict review) "LGTM")
      (should-error (nitpick-export--check review) :type 'user-error))))

(ert-deftest nitpick-test-export-reads-a-review-as-a-comment ()
  "A review is a comment unless the submit key says otherwise."
  (with-temp-buffer
    (insert (string-replace "#+NITPICK_VERDICT: REQUEST_CHANGES\n" ""
                            nitpick-test--review-doc))
    (org-mode)
    (should (equal (alist-get 'verdict (nitpick-export-review)) "COMMENT"))))

(ert-deftest nitpick-test-export-preview-sends-nothing-asynchronously ()
  "Async export runs in another process, where posting has no business."
  (nitpick-test--in-review
    (should-error (nitpick-export-preview t) :type 'user-error)))

(ert-deftest nitpick-test-export-refuses-a-buffer-that-is-not-a-document ()
  (with-temp-buffer
    (insert "not org at all\n")
    (fundamental-mode)
    (should-error (nitpick-export-review) :type 'user-error)))

(ert-deftest nitpick-test-export-reads-what-the-capture-wrote ()
  "The two halves meet here: what `nitpick-org' files, `ox-nitpick' must read."
  (nitpick-test--capturing
    (nitpick-test--capture-into src "the prose")
    (find-file doc)
    (let* ((review (nitpick-export-review))
           (comment (car (alist-get 'comments review))))
      (should (equal (alist-get 'host review) "h.example"))
      (should (equal (alist-get 'pr review) "5"))
      (should (equal (alist-get 'path comment) "a.el"))
      (should (equal (alist-get 'line comment) 1))
      (should (equal (alist-get 'commit comment) "abc1234"))
      ;; the captured quote must not come back out as part of the comment
      (should (equal (alist-get 'body comment) "the prose")))))


;;;; Posting a review to a forge

(ert-deftest nitpick-test-forge-has-no-driver-for-an-unknown-host ()
  "Guessing an API from a host nobody registered would post nowhere good."
  (should-error (nitpick-forge-driver "git.example.invalid") :type 'user-error)
  (should (eq (nitpick-forge-driver "github.com") #'nitpick-forge-github-submit)))

(ert-deftest nitpick-test-forge-needs-an-owner-and-a-name ()
  (should (equal (nitpick-forge--split-repo "o/r") '("o" . "r")))
  (should-error (nitpick-forge--split-repo "justaname") :type 'user-error)
  (should-error (nitpick-forge--split-repo "a/b/c") :type 'user-error))

(ert-deftest nitpick-test-forge-refuses-an-empty-review ()
  "An empty review is a misfire, and GitHub rejects it anyway."
  (should-error (nitpick-forge--postable '((summary . "") (comments . nil)))
                :type 'user-error)
  ;; a summary with no comments is a real review, and so is the reverse
  (should (nitpick-forge--postable '((summary . "lgtm") (comments . nil))))
  (should (nitpick-forge--postable '((summary . "") (comments . (((path . "a"))))))))

(ert-deftest nitpick-test-forge-shapes-a-range-thread-on-one-side ()
  "GitHub needs startSide with startLine, and a range cannot straddle sides."
  (let ((thread (nitpick-forge-github--thread
                 '((path . "a.go") (body . "b") (line . 12)
                   (start-line . 10) (side . "RIGHT")))))
    (should (equal (alist-get 'startLine thread) 10))
    (should (equal (alist-get 'startSide thread) "RIGHT"))
    (should (equal (alist-get 'line thread) 12))
    (should (equal (alist-get 'side thread) "RIGHT"))))

(ert-deftest nitpick-test-forge-shapes-a-single-line-thread-without-a-start ()
  "A start equal to the end is not a range, and GitHub rejects it as one."
  (dolist (target '(((path . "a.go") (body . "b") (line . 4) (start-line) (side . "LEFT"))
                    ((path . "a.go") (body . "b") (line . 4) (start-line . 4) (side . "LEFT"))))
    (let ((thread (nitpick-forge-github--thread target)))
      (should-not (assq 'startLine thread))
      (should (equal (alist-get 'side thread) "LEFT")))))

(defmacro nitpick-test--with-forge (&rest body)
  "Run BODY with GraphQL stubbed, collecting calls into `nitpick-test--sent'.
The stubbed forge is on `nitpick-test--forge-head', which defaults to the head
`nitpick-test--review-doc' names: a forge on another commit is exactly what
`nitpick-forge--require-current' refuses."
  (declare (indent 0))
  `(let ((nitpick-test--sent nil))
     (nitpick-test--with-stubs
         ((nitpick--graphql
           (lambda (query variables)
             (push (cons query variables) nitpick-test--sent)
             (if (string-match-p "repository(owner" query)
                 `((repository . ((pullRequest . ((id . "PR_1")
                                                  (headRefOid . ,nitpick-test--forge-head))))))
               '((addPullRequestReview
                  . ((pullRequestReview . ((url . "https://example/r/1") (state . "COMMENTED"))))))))))
       ,@body)))

(defvar nitpick-test--forge-head "9f2c1ab"
  "The commit the stubbed forge has its pull request on.")

(defvar nitpick-test--sent nil
  "GraphQL (QUERY . VARIABLES) pairs the stubbed backend was handed.")

(defun nitpick-test--mutation ()
  "Return the variables of the review mutation that was sent."
  (cdr (seq-find (lambda (call) (string-match-p "addPullRequestReview" (car call)))
                 nitpick-test--sent)))

(ert-deftest nitpick-test-forge-github-posts-the-whole-batch-at-once ()
  "One mutation, so a review lands whole or not at all."
  (nitpick-test--with-forge
    (let ((url (nitpick-forge-github-submit
                '((host . "github.com") (repo . "o/r") (pr . "9")
                  (head . "9f2c1ab") (verdict . "REQUEST_CHANGES")
                  (summary . "Needs work.")
                  (comments . (((path . "a.go") (line . 12) (start-line . 10)
                                (side . "RIGHT") (body . "Range comment."))
                               ((path . "a.go") (line . 4) (start-line)
                                (side . "LEFT") (body . "Removed-line comment."))))))))
      (should (equal url "https://example/r/1"))
      (let* ((vars (nitpick-test--mutation))
             (threads (alist-get 'threads vars)))
        (should (equal (alist-get 'pr vars) "PR_1"))
        ;; the head read from the forge, which `--require-current' has already
        ;; made sure is the one the review was anchored on
        (should (equal (alist-get 'oid vars) "9f2c1ab"))
        (should (equal (alist-get 'event vars) "REQUEST_CHANGES"))
        (should (equal (alist-get 'body vars) "Needs work."))
        ;; a vector, because `json-encode' would read a list of alists as one
        ;; object rather than as an array
        (should (vectorp threads))
        (should (= 2 (length threads)))
        (should (equal (alist-get 'body (aref threads 0)) "Range comment."))))))

(ert-deftest nitpick-test-forge-github-omits-an-empty-summary ()
  "GitHub takes a null body; an empty string is not the same thing."
  (nitpick-test--with-forge
    (nitpick-forge-github-submit
     `((host . "github.com") (repo . "o/r") (pr . "9") (verdict . "APPROVE")
       (head . ,nitpick-test--forge-head)
       (summary . "") (comments . (((path . "a") (line . 1) (side . "RIGHT")
                                    (body . "b"))))))
    (should-not (assq 'body (nitpick-test--mutation)))))

(ert-deftest nitpick-test-forge-github-reports-a-pull-request-that-is-not-there ()
  (nitpick-test--with-stubs
      ((nitpick--graphql (lambda (&rest _) '((repository . ((pullRequest . nil)))))))
    (should-error (nitpick-forge-github--pull-request "o" "r" 9) :type 'user-error)))

(ert-deftest nitpick-test-export-submit-asks-before-publishing ()
  "A published review is not something the forge lets you take back."
  (nitpick-test--in-review
    (nitpick-test--answering-worktree temporary-file-directory
      (nitpick-test--with-forge
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) nil)))
          (should-error (nitpick-export-submit) :type 'user-error)
          (should-not (nitpick-test--mutation)))))))

(ert-deftest nitpick-test-export-submit-will-not-post-the-same-review-twice ()
  "Reading a finished review must not republish it."
  (with-temp-buffer
    (insert (string-replace "#+NITPICK_VERDICT: REQUEST_CHANGES\n"
                            "#+NITPICK_VERDICT: REQUEST_CHANGES\n#+NITPICK_SUBMITTED: [2026-12-19 Sat] https://example/r/1\n"
                            nitpick-test--review-doc))
    (org-mode)
    (nitpick-test--answering-worktree temporary-file-directory
      (nitpick-test--with-forge
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) t)))
          (should-error (nitpick-export-submit) :type 'user-error)
          (should-not (nitpick-test--mutation)))))))

(ert-deftest nitpick-test-export-menu-has-a-key-per-verdict ()
  "The verdict is chosen where the review is sent, not by editing a keyword."
  (let ((keys (nth 2 (org-export-backend-menu
                      (org-export-get-backend 'nitpick)))))
    (should (eq (nth 2 (assq ?p keys)) 'nitpick-export-preview))
    (should (eq (nth 2 (assq ?s keys)) 'nitpick-export-submit))
    (should (eq (nth 2 (assq ?a keys)) 'nitpick-export-submit-approve))
    (should (eq (nth 2 (assq ?r keys)) 'nitpick-export-submit-request-changes))))

(ert-deftest nitpick-test-export-submit-keys-send-nothing-asynchronously ()
  (nitpick-test--in-review
    (dolist (command '(nitpick-export-submit-approve
                       nitpick-export-submit-request-changes))
      (should-error (funcall command t) :type 'user-error))))

;; The review document names a Forgejo host; the stubbed forge speaks GraphQL,
;; so these point its driver at GitHub's rather than at a live instance.
(defmacro nitpick-test--publishing (&rest body)
  "Run BODY submitting `nitpick-test--review-doc' to the stubbed forge."
  (declare (indent 0))
  `(let ((nitpick-forge-drivers
          '(("git.gutimore.net" . nitpick-forge-github-submit))))
     (nitpick-test--in-review
       (nitpick-test--answering-worktree temporary-file-directory
         (nitpick-test--with-forge
           (nitpick-test--with-stubs
               ((yes-or-no-p (lambda (&rest _) t))
                (save-buffer (lambda (&rest _) nil)))
             ,@body))))))

(ert-deftest nitpick-test-export-approving-overrides-the-document ()
  "Comments that block nothing are posted with an approval, from the one key.
The document says REQUEST_CHANGES; the key says otherwise and wins."
  (nitpick-test--publishing
    (should (equal (nitpick-export-submit-approve) "https://example/r/1"))
    (should (equal (alist-get 'event (nitpick-test--mutation)) "APPROVE"))
    ;; and the comments went with it: one request carries verdict and threads
    (should (= 1 (length (alist-get 'threads (nitpick-test--mutation)))))))

(ert-deftest nitpick-test-export-submit-posts-a-comment ()
  "Plain submit is a comment, even over a document left with a verdict line."
  (nitpick-test--publishing
    (nitpick-export-submit)
    (should (equal (alist-get 'event (nitpick-test--mutation)) "COMMENT"))))

(ert-deftest nitpick-test-export-records-the-verdict-it-posted ()
  "The document names no verdict, so the record line is what says which key sent
it."
  (nitpick-test--capturing
    (nitpick-test--capture-into src "the prose")
    (find-file doc)
    (let ((nitpick-forge-drivers '(("h.example" . nitpick-forge-github-submit)))
          (nitpick-test--forge-head "abc1234"))
      (nitpick-test--with-forge
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) t)))
          (nitpick-export-submit-approve))))
    (with-temp-buffer
      (insert-file-contents doc)
      (should (string-match-p
               "^#\\+NITPICK_SUBMITTED: \\[.*\\] APPROVE https://example/r/1$"
               (buffer-string)))
      ;; and no verdict keyword is grown back into the preamble
      (should-not (string-match-p "NITPICK_VERDICT" (buffer-string))))))

(ert-deftest nitpick-test-export-submit-records-what-it-posted ()
  "The record is what makes the refusal above possible, so it must be written."
  (nitpick-test--capturing
    (nitpick-test--capture-into src "the prose")
    (find-file doc)
    ;; the capture files under h.example, which has no driver of its own
    (let ((nitpick-forge-drivers '(("h.example" . nitpick-forge-github-submit)))
          (nitpick-test--forge-head "abc1234"))
      (nitpick-test--with-forge
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) t)))
          (should (equal (nitpick-export-submit) "https://example/r/1")))))
    (with-temp-buffer
      (insert-file-contents doc)
      (should (string-match-p
               "^#\\+NITPICK_SUBMITTED: \\[.*\\] COMMENT https://example/r/1$"
               (buffer-string)))
      ;; in the preamble, where the other keywords are - not after the
      ;; first entry, where Org would stop reading it as one
      (goto-char (point-min))
      (let ((submitted (re-search-forward "^#\\+NITPICK_SUBMITTED:" nil t)))
        (goto-char (point-min))
        (should (< submitted (re-search-forward "^\\* " nil t)))))))

(ert-deftest nitpick-test-export-says-what-the-forge-now-shows ()
  "The question after a submit is whether anything is left to do."
  (let ((review '((repo . "o/r") (pr . "7") (verdict . "APPROVE"))))
    (should (string-prefix-p "Done - o/r#7 is now approved: https://example/r/1"
                             (nitpick-export--published-message
                              review "https://example/r/1"))))
  (should (string-prefix-p
           "Done - o/r#7 now has changes requested"
           (nitpick-export--published-message
            '((repo . "o/r") (pr . "7") (verdict . "REQUEST_CHANGES")) nil)))
  (should (string-prefix-p
           "Done - your comments are now on o/r#7"
           (nitpick-export--published-message
            '((repo . "o/r") (pr . "7") (verdict . "COMMENT")) nil))))

(ert-deftest nitpick-test-export-names-the-key-that-opens-the-pull-request ()
  "What a submit says is the only place the browse key is advertised."
  (let (said)
    (nitpick-test--publishing
      (nitpick-test--with-stubs
          ((message (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
        (nitpick-export-submit-approve)))
    (should (string-match-p "is now approved: https://example/r/1" said))
    ;; read from the binding, so a moved prefix still prints the truth
    (should (string-match-p
             (regexp-quote (substitute-command-keys "\\[nitpick-browse]"))
             said))
    (should (string-suffix-p "opens it in the browser" said))))

(ert-deftest nitpick-test-export-submit-sends-nothing-asynchronously ()
  (nitpick-test--in-review
    (should-error (nitpick-export-submit t) :type 'user-error)))


;;;; Forgejo and Gitea

(ert-deftest nitpick-test-forge-gitea-names-the-verdicts-gitea-uses ()
  "Gitea agrees with GitHub on two of the three and calls the other APPROVED."
  (should (equal (nitpick-forge-gitea--event "APPROVE") "APPROVED"))
  (should (equal (nitpick-forge-gitea--event "COMMENT") "COMMENT"))
  (should (equal (nitpick-forge-gitea--event "REQUEST_CHANGES") "REQUEST_CHANGES"))
  (should-error (nitpick-forge-gitea--event "LGTM") :type 'user-error))

(ert-deftest nitpick-test-forge-gitea-anchors-a-comment-on-one-side ()
  "Gitea has a position per side, and zero is how it is told to ignore one."
  (let ((new (nitpick-forge-gitea--comment
              '((path . "a.go") (body . "b") (line . 12) (side . "RIGHT")))))
    (should (equal (alist-get 'new_position new) 12))
    (should (equal (alist-get 'old_position new) 0)))
  (let ((old (nitpick-forge-gitea--comment
              '((path . "a.go") (body . "b") (line . 4) (side . "LEFT")))))
    (should (equal (alist-get 'old_position old) 4))
    (should (equal (alist-get 'new_position old) 0))))

(ert-deftest nitpick-test-forge-gitea-takes-the-token-from-the-environment ()
  (nitpick-test--with-stubs
      ((getenv (lambda (name)
                 (and (equal name "FORGEJO_ACCESS_TOKEN") "tok-abc"))))
    (should (equal (nitpick-forge-gitea--token "git.gutimore.net") "tok-abc"))))

(ert-deftest nitpick-test-forge-gitea-falls-back-to-auth-source ()
  "A token in ~/.authinfo.gpg is the Emacs-native place to keep one."
  (nitpick-test--with-stubs
      ((getenv (lambda (&rest _) nil))
       (auth-source-search (lambda (&rest _) (list (list :secret (lambda () "tok-xyz"))))))
    (should (equal (nitpick-forge-gitea--token "git.gutimore.net") "tok-xyz"))))

(ert-deftest nitpick-test-forge-gitea-says-so-when-there-is-no-token ()
  (nitpick-test--with-stubs
      ((getenv (lambda (&rest _) nil))
       (auth-source-search (lambda (&rest _) nil)))
    (should-error (nitpick-forge-gitea--token "git.gutimore.net") :type 'user-error)))

(ert-deftest nitpick-test-forge-gitea-posts-the-batch-to-the-review-endpoint ()
  (let (sent)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitea--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitea--request
          (lambda (url _token payload &optional method)
            (if (equal method "GET")
                '((head . ((sha . "aaaaaaa1111"))))
              (setq sent (list url payload))
              '((html_url . "https://forge.test/o/r/pulls/9#issuecomment-3"))))))
      (let ((url (nitpick-forge-gitea-submit
                  '((host . "git.gutimore.net") (repo . "gutimore/dotless")
                    (pr . "9") (head . "aaaaaaa1111")
                    (verdict . "APPROVE") (summary . "Nice.")
                    (comments . (((path . "a.go") (line . 12) (start-line . 10)
                                  (side . "RIGHT") (body . "c"))))))))
        (should (equal url "https://forge.test/o/r/pulls/9#issuecomment-3")))
      (should (equal (nth 0 sent)
                     "https://git.gutimore.net/api/v1/repos/gutimore/dotless/pulls/9/reviews"))
      (let ((payload (nth 1 sent)))
        (should (equal (alist-get 'event payload) "APPROVED"))
        (should (equal (alist-get 'body payload) "Nice."))
        ;; a vector for the same reason GitHub's threads are one
        (should (vectorp (alist-get 'comments payload)))))))

(ert-deftest nitpick-test-forge-gitea-omits-an-empty-summary ()
  (let (payload)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitea--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitea--request
          (lambda (_url _token p &optional method)
            (if (equal method "GET")
                '((head . ((sha . "aaaaaaa1111"))))
              (setq payload p)
              '((html_url . "u"))))))
      (nitpick-forge-gitea-submit
       '((host . "h") (repo . "o/r") (pr . "9") (verdict . "COMMENT")
         (head . "aaaaaaa1111")
         (summary . "") (comments . (((path . "a") (line . 1) (side . "RIGHT")
                                      (body . "b"))))))
      (should-not (assq 'body payload)))))

(defun nitpick-test--http (status body)
  "Return a `url-retrieve-synchronously' stub answering STATUS and BODY."
  (lambda (&rest _)
    (let ((buffer (generate-new-buffer " *nitpick-test-http*")))
      (with-current-buffer buffer
        (insert (format "HTTP/1.1 %d Something\nContent-Type: application/json\n\n%s"
                        status body))
        (goto-char (point-min))
        (search-forward "\n\n")
        (setq-local url-http-end-of-headers (- (point) 1)))
      buffer)))

(ert-deftest nitpick-test-forge-gitea-parses-a-successful-answer ()
  (nitpick-test--with-stubs
      ((url-retrieve-synchronously (nitpick-test--http 200 "{\"html_url\":\"https://u\"}")))
    (should (equal (alist-get 'html_url
                              (nitpick-forge-gitea--request "https://x" "tok" '((a . 1))))
                   "https://u"))))

(ert-deftest nitpick-test-forge-gitea-refuses-to-call-a-rejection-a-review ()
  "A 404 reported as success would leave you believing you had reviewed."
  (nitpick-test--with-stubs
      ((url-retrieve-synchronously
        (nitpick-test--http 404 "{\"message\":\"pull request not found\"}")))
    (let ((err (should-error (nitpick-forge-gitea--request "https://x" "tok" '((a . 1))))))
      (should (string-match-p "404" (error-message-string err)))
      (should (string-match-p "not found" (error-message-string err))))))

(ert-deftest nitpick-test-forge-gitea-is-the-driver-for-a-forgejo-host ()
  (should (eq (nitpick-forge-driver "codeberg.org") #'nitpick-forge-gitea-submit))
  (should (eq (nitpick-forge-driver "git.gutimore.net") #'nitpick-forge-gitea-submit)))


;;;; Drift: re-anchoring after the author pushes

(defvar nitpick-test--repo nil
  "The scripted repository, as (ROOT OLD NEW), built once and then reused.")

(defun nitpick-test--build-repo ()
  "Build the scripted two-commit repository and return it as (ROOT OLD NEW).
Real git, because what is under test is line arithmetic over real history: a
stubbed git would only be testing the stub.

Between OLD and NEW: shifted.txt gains two lines above an untouched range,
rewritten.txt has its second line rewritten, moved.txt becomes renamed.txt,
and gone.txt is deleted.

Signing, hooks and the user\='s own configuration are all shut out.  A developer
whose git signs commits otherwise pays seconds per call, and the suite builds
this repository once rather than per test for the same reason."
  (let* ((root (make-temp-file "nitpick-repo" t))
         (git (lambda (&rest args)
                (let ((default-directory root)
                      (process-environment
                       (append '("GIT_CONFIG_NOSYSTEM=1" "GIT_CONFIG_GLOBAL=/dev/null"
                                 "GIT_AUTHOR_NAME=t" "GIT_AUTHOR_EMAIL=t@example"
                                 "GIT_COMMITTER_NAME=t" "GIT_COMMITTER_EMAIL=t@example")
                               process-environment)))
                  (apply #'call-process nitpick-drift-git-executable nil nil nil
                         (append '("-c" "commit.gpgsign=false"
                                   "-c" "tag.gpgsign=false"
                                   "-c" "core.hooksPath=/dev/null")
                                 args)))))
         (write (lambda (name text)
                  (with-temp-file (expand-file-name name root) (insert text))))
         old new)
    (funcall git "init" "-q" ".")
    (funcall write "shifted.txt" "a\nb\nc\nd\ne\n")
    (funcall write "rewritten.txt" "keep\nrewrite-me\n")
    (funcall write "moved.txt" "stable\n")
    (funcall write "gone.txt" "doomed\n")
    (funcall git "add" ".")
    (funcall git "commit" "-qm" "one")
    (setq old (nitpick-drift--head root))
    (funcall write "shifted.txt" "x\ny\na\nb\nc\nd\ne\n")
    (funcall write "rewritten.txt" "keep\nREWRITTEN\n")
    (funcall git "mv" "moved.txt" "renamed.txt")
    (funcall git "rm" "-q" "gone.txt")
    (funcall git "commit" "-qam" "two")
    (setq new (nitpick-drift--head root))
    (list root old new)))

(defmacro nitpick-test--with-repo (&rest body)
  "Run BODY with `root', `old' and `new' bound to the scripted repository.
Shared across tests, so BODY must read its history and never rewrite it.  A
review document belongs in `nitpick-test--document\=', outside the repository,
for the same reason."
  (declare (indent 0))
  `(let* ((nitpick-test--repo (or nitpick-test--repo
                                  (setq nitpick-test--repo
                                        (nitpick-test--build-repo))))
          (root (nth 0 nitpick-test--repo))
          (old (nth 1 nitpick-test--repo))
          (new (nth 2 nitpick-test--repo)))
     ,@body))

(defmacro nitpick-test--document (text &rest body)
  "Run BODY visiting a review document holding TEXT, with `doc\=' bound to it.
Written outside the scripted repository, which tests share and must not
change."
  (declare (indent 1))
  `(let ((doc (make-temp-file "nitpick-doc" nil ".org" ,text)))
     (unwind-protect
         (progn (find-file doc) ,@body)
       (when (get-file-buffer doc)
         (with-current-buffer (get-file-buffer doc)
           (set-buffer-modified-p nil)
           (kill-buffer)))
       (delete-file doc))))

(ert-deftest nitpick-test-drift-reads-renames-over-the-whole-tree ()
  "A pathspec hides the destination, and git then calls a rename a delete."
  (nitpick-test--with-repo
    (let ((renames (nitpick-drift--renames root old new)))
      (should (equal (assoc "moved.txt" renames) '("moved.txt" . "renamed.txt")))
      (should (equal (assoc "gone.txt" renames) '("gone.txt")))
      ;; a file that only changed did not move
      (should-not (assoc "shifted.txt" renames)))))

(ert-deftest nitpick-test-drift-looks-a-path-up-in-the-renames ()
  "No entry means unmoved; an entry with no destination means deleted."
  (let ((renames '(("moved.txt" . "renamed.txt") ("gone.txt"))))
    (should (equal (nitpick-drift--renamed renames "moved.txt") "renamed.txt"))
    (should-not (nitpick-drift--renamed renames "gone.txt"))
    (should (equal (nitpick-drift--renamed renames "other.txt") "other.txt"))))

(ert-deftest nitpick-test-drift-maps-a-range-forward ()
  "Two lines inserted above lines 3-4 put them at 5-6."
  (nitpick-test--with-repo
    (let ((mapped (nitpick-drift--blame root old new "shifted.txt" 3 4)))
      (should (equal (mapcar #'car mapped) '(3 4)))
      (should (equal (mapcar #'cadr mapped) '(5 6)))
      ;; both lines still exist at NEW, which is what blame names here
      (should (seq-every-p (lambda (m) (equal (nth 2 m) new)) mapped)))))

(ert-deftest nitpick-test-drift-remaps-lines-that-only-moved ()
  (nitpick-test--with-repo
    (let ((remapped (nitpick-drift--remap
                     root old new
                     '((path . "shifted.txt") (line . 4) (start-line . 3)
                       (side . "RIGHT"))
                     (nitpick-drift--renames root old new))))
      (should (equal (alist-get 'path remapped) "shifted.txt"))
      (should (equal (alist-get 'start-line remapped) 5))
      (should (equal (alist-get 'line remapped) 6))
      ;; anything else about the comment is carried through untouched
      (should (equal (alist-get 'side remapped) "RIGHT")))))

(ert-deftest nitpick-test-drift-follows-a-rename ()
  (nitpick-test--with-repo
    (let ((remapped (nitpick-drift--remap
                     root old new
                     '((path . "moved.txt") (line . 1) (start-line) (side . "RIGHT"))
                     (nitpick-drift--renames root old new))))
      (should (equal (alist-get 'path remapped) "renamed.txt"))
      (should (equal (alist-get 'line remapped) 1))
      ;; a single line stays a single line, not a one-long range
      (should-not (alist-get 'start-line remapped)))))

(ert-deftest nitpick-test-drift-leaves-judgement-alone ()
  "A rewritten line and a deleted file are questions about what the comment
says, not about line numbers, so neither is remapped."
  (nitpick-test--with-repo
    (let ((renames (nitpick-drift--renames root old new)))
      (should-not (nitpick-drift--remap
                   root old new
                   '((path . "rewritten.txt") (line . 2) (start-line) (side . "RIGHT"))
                   renames))
      (should-not (nitpick-drift--remap
                   root old new
                   '((path . "gone.txt") (line . 1) (start-line) (side . "RIGHT"))
                   renames)))))

(defun nitpick-test--review-document (root old)
  "Return a review document of ROOT anchored at OLD, as text."
  (concat "#+TITLE: Review of o/r#1\n#+NITPICK_HOST: github.com\n"
          "#+NITPICK_REPO: o/r\n#+NITPICK_PR: 1\n#+NITPICK_BASE: main\n"
          (format "#+NITPICK_HEAD: %s\n" old)
          (format "#+NITPICK_WORKTREE: %s\n" root)
          "#+NITPICK_VERDICT: COMMENT\n\n"
          "* shifted.txt:3-4\n:PROPERTIES:\n:NITPICK_PATH: shifted.txt\n"
          ":NITPICK_START_LINE: 3\n:NITPICK_LINE: 4\n:NITPICK_SIDE: RIGHT\n"
          (format ":NITPICK_COMMIT: %s\n:END:\n\nMoved.\n\n" old)
          "* rewritten.txt:2\n:PROPERTIES:\n:NITPICK_PATH: rewritten.txt\n"
          ":NITPICK_LINE: 2\n:NITPICK_SIDE: RIGHT\n"
          (format ":NITPICK_COMMIT: %s\n:END:\n\nRewritten.\n" old)))

(ert-deftest nitpick-test-drift-rebase-rewrites-the-document ()
  "What moved is re-anchored and re-pinned; what did not is marked stale."
  (nitpick-test--with-repo
    (nitpick-test--document (nitpick-test--review-document root old)
      (nitpick-rebase)
      (let ((text (buffer-string)))
        (should (string-match-p (format "#\\+NITPICK_HEAD: %s" new) text))
        (should (string-match-p "^\\* shifted\\.txt:5-6$" text))
        ;; the stale one keeps the anchor and the commit it was written on
        (should (string-match-p "^\\* rewritten\\.txt:2$" text))
        (should (string-match-p ":NITPICK_DRIFT: +stale" text))
        (should (string-match-p (format ":NITPICK_COMMIT: +%s" old) text))))))

(ert-deftest nitpick-test-drift-rebase-says-when-there-is-nothing-to-do ()
  (nitpick-test--with-repo
    (nitpick-test--document (nitpick-test--review-document root new)
      (should-error (nitpick-rebase) :type 'user-error))))

(defmacro nitpick-test--closed-document (text &rest body)
  "Run BODY with `doc' bound to a review document holding TEXT, unvisited.
`nitpick-rebase-file' is the entry point for a caller with no buffers at all,
so what it is handed here is a path and nothing else."
  (declare (indent 1))
  `(let ((doc (make-temp-file "nitpick-doc" nil ".org" ,text)))
     (unwind-protect (progn ,@body)
       (when (get-file-buffer doc)
         (with-current-buffer (get-file-buffer doc)
           (set-buffer-modified-p nil)
           (kill-buffer)))
       (delete-file doc))))

(ert-deftest nitpick-test-rebase-file-works-on-a-document-nobody-has-open ()
  "And leaves no buffer behind: the caller asked to re-anchor, not to read."
  (nitpick-test--with-repo
    (nitpick-test--closed-document (nitpick-test--review-document root old)
      (should (string-match-p "moved" (nitpick-rebase-file doc)))
      (should-not (find-buffer-visiting doc))
      (should (string-match-p (format "#\\+NITPICK_HEAD: %s" new)
                              (with-temp-buffer (insert-file-contents doc)
                                                (buffer-string)))))))

(ert-deftest nitpick-test-rebase-file-answers-rather-than-signals-when-current ()
  "Nothing to do is the usual answer, not a failure for a caller to parse."
  (nitpick-test--with-repo
    (nitpick-test--closed-document (nitpick-test--review-document root new)
      (should (string-match-p "nothing to re-anchor" (nitpick-rebase-file doc))))))

(ert-deftest nitpick-test-rebase-file-stops-at-unsaved-changes ()
  "`nitpick-rebase' saves, and a half-written comment is not ours to commit."
  (nitpick-test--with-repo
    (nitpick-test--closed-document (nitpick-test--review-document root old)
      (find-file doc)
      (goto-char (point-max))
      (insert "a draft\n")
      (should-error (nitpick-rebase-file doc) :type 'user-error)
      ;; the buffer it was handed is still open, and still theirs
      (should (buffer-modified-p (find-buffer-visiting doc))))))

(ert-deftest nitpick-test-rebase-file-never-asks-for-a-worktree ()
  "A prompt in a daemon is a wedged daemon, so a document naming no checkout
is refused instead of asked about."
  (nitpick-test--with-repo
    (nitpick-test--closed-document
        (replace-regexp-in-string "^#\\+NITPICK_WORKTREE:.*\n" ""
                                  (nitpick-test--review-document root old))
      (nitpick-test--with-stubs
          ((read-directory-name (lambda (&rest _) (error "must not be asked"))))
        (should-error (nitpick-rebase-file doc) :type 'user-error)))))

(ert-deftest nitpick-test-drift-check-counts-what-is-stale ()
  (nitpick-test--in-review
    (should (equal (alist-get 'stale (nitpick-drift-check t)) 0))
    (goto-char (point-min))
    (search-forward ":NITPICK_COMMIT:")
    (end-of-line)
    (insert "\n:NITPICK_DRIFT: stale")
    (should (equal (alist-get 'stale (nitpick-drift-check t)) 1))
    (should-error (nitpick-drift-check) :type 'user-error)))

(ert-deftest nitpick-test-drift-check-does-not-block-on-an-addressed-comment ()
  "`addressed' is a note on a finished review; only `stale' is unfinished."
  (nitpick-test--in-review
    (goto-char (point-min))
    (search-forward ":NITPICK_COMMIT:")
    (end-of-line)
    (insert "\n:NITPICK_DRIFT: addressed")
    (should (equal (alist-get 'stale (nitpick-drift-check t)) 0))
    (nitpick-test--answering-worktree temporary-file-directory
      (should (nitpick-drift-check)))))

(ert-deftest nitpick-test-drift-check-refuses-stale-without-touching-git ()
  "The cheap local answer comes first: a review already known to be unfinished
is refused without running git, and without asking which checkout to run it in."
  (nitpick-test--in-review
    (goto-char (point-min))
    (search-forward ":NITPICK_COMMIT:")
    (end-of-line)
    (insert "\n:NITPICK_DRIFT: stale")
    (nitpick-test--with-stubs
        ((read-directory-name (lambda (&rest _) (error "must not be asked")))
         (nitpick-drift--git (lambda (&rest _) (error "must not run git"))))
      (should-error (nitpick-drift-check) :type 'user-error))))

(ert-deftest nitpick-test-export-skips-a-comment-already-addressed ()
  "Its anchor is on lines that no longer exist, and the point is moot."
  (nitpick-test--in-review
    (goto-char (point-min))
    (search-forward ":NITPICK_COMMIT:")
    (end-of-line)
    (insert "\n:NITPICK_DRIFT: addressed")
    (let ((review (nitpick-export-review)))
      (should (null (alist-get 'comments review)))
      (should (equal (alist-get 'skipped review) 1))
      ;; and the summary is still a reason to post at all
      (should (equal (alist-get 'summary review) "Two things to fix.")))))

(ert-deftest nitpick-test-drift-check-needs-a-head-to-compare-against ()
  (with-temp-buffer
    (insert "#+TITLE: no head\n")
    (org-mode)
    (should-error (nitpick-drift-check t) :type 'user-error)))


;;;; Being told the review has drifted

(ert-deftest nitpick-test-drift-sees-a-document-behind-the-worktree ()
  "The whole point: the author pushed and nobody has re-anchored yet."
  (nitpick-test--with-repo
    (nitpick-test--document (nitpick-test--review-document root old)
      (should (equal (nitpick-drift-behind) new))
      (should (equal (alist-get 'behind (nitpick-drift-status)) new)))))

(ert-deftest nitpick-test-drift-is-quiet-about-a-current-document ()
  (nitpick-test--with-repo
    (nitpick-test--document (nitpick-test--review-document root new)
      (should-not (nitpick-drift-behind)))))

(ert-deftest nitpick-test-drift-does-not-ask-for-a-worktree-to-report ()
  "Opening a document must not ambush you with a prompt."
  (nitpick-test--in-review
    (nitpick-test--with-stubs
        ((read-directory-name (lambda (&rest _) (error "must not be asked"))))
      (should-not (nitpick-drift-behind))
      (should-not (alist-get 'behind (nitpick-drift-status))))))

(ert-deftest nitpick-test-submit-refuses-a-document-behind-the-head ()
  "A line still inside the new diff is accepted against the wrong code, so
the forge is no safety net and this has to refuse before it posts."
  (nitpick-test--with-repo
    (let (posted)
      (nitpick-test--document (nitpick-test--review-document root old)
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) t))
             (nitpick-forge-submit (lambda (&rest _) (setq posted t) "https://u")))
          (let ((err (should-error (nitpick-export-submit) :type 'user-error)))
            (should (string-match-p "nitpick-rebase" (error-message-string err))))
          (should-not posted))))))

(ert-deftest nitpick-test-submit-goes-ahead-once-the-document-is-current ()
  (nitpick-test--with-repo
    (let (posted)
      (nitpick-test--document (nitpick-test--review-document root new)
        (nitpick-test--with-stubs
            ((yes-or-no-p (lambda (&rest _) t))
             (nitpick-forge-submit (lambda (&rest _) (setq posted t) "https://u")))
          (should (equal (nitpick-export-submit) "https://u"))
          (should posted))))))

(ert-deftest nitpick-test-drift-report-never-signals ()
  "It runs from `find-file-hook', where an error would break opening a file."
  (with-temp-buffer
    (insert "#+TITLE: not a review at all\n")
    (org-mode)
    (should-not (nitpick-drift-report)))
  (with-temp-buffer
    (fundamental-mode)
    (should-not (nitpick-drift-report))))

(ert-deftest nitpick-test-drift-notify-mode-hooks-opening-a-file ()
  (unwind-protect
      (progn
        (nitpick-drift-notify-mode 1)
        (should (memq #'nitpick-drift--report-on-open find-file-hook))
        (nitpick-drift-notify-mode -1)
        (should-not (memq #'nitpick-drift--report-on-open find-file-hook)))
    (nitpick-drift-notify-mode -1)))

(ert-deftest nitpick-test-drift-describes-what-it-found ()
  (should (string-match-p "\\`On the pull request's head\\'"
                          (nitpick-drift--describe
                           '((stale . 0) (addressed . 0) (behind)))))
  (let ((said (nitpick-drift--describe
               '((stale . 2) (addressed . 1) (behind . "abcdef1234")))))
    (should (string-match-p "Behind abcdef1" said))
    (should (string-match-p "nitpick-rebase" said))
    (should (string-match-p "2 stale" said))
    (should (string-match-p "1 addressed" said))))


;;;; The forge's own head, checked as the review is published

(ert-deftest nitpick-test-forge-requires-the-review-to-be-current ()
  "The local check compares against a worktree, which knows nothing of a push
until it is fetched.  This is the one that sees the pull request itself."
  (let ((review '((repo . "o/r") (pr . "9") (head . "aaaaaaa1111"))))
    ;; Same commit: nothing to say.
    (should (nitpick-forge--require-current review "aaaaaaa1111"))
    ;; Moved on: refused, naming both commits.
    (let ((err (should-error (nitpick-forge--require-current review "bbbbbbb2222")
                             :type 'user-error)))
      (should (string-match-p "bbbbbbb" (error-message-string err)))
      (should (string-match-p "aaaaaaa" (error-message-string err)))
      (should (string-match-p "nitpick-rebase" (error-message-string err))))))

(ert-deftest nitpick-test-forge-asks-when-it-cannot-read-a-head ()
  "Not knowing is not evidence of staleness, so this must not refuse outright.
It is not a check either, so it must not pass in silence: it asks."
  (dolist (case '((nil "bbbbbbb2222") ("" "bbbbbbb2222") ("  " "bbbbbbb2222")
                  ("aaaaaaa1111" nil) ("aaaaaaa1111" "")))
    (let ((asked 0))
      (nitpick-test--with-stubs
          ((yes-or-no-p (lambda (&rest _) (setq asked (1+ asked)) t)))
        (should (nitpick-forge--require-current
                 `((repo . "o/r") (pr . "9") (head . ,(nth 0 case)))
                 (nth 1 case)))
        (should (= asked 1))))))

(ert-deftest nitpick-test-forge-abandons-when-the-answer-is-no ()
  (nitpick-test--with-stubs
      ((yes-or-no-p (lambda (&rest _) nil)))
    (should-error (nitpick-forge--require-current
                   '((repo . "o/r") (pr . "9") (head . "aaaaaaa1111")) nil)
                  :type 'user-error)))

(ert-deftest nitpick-test-forge-says-which-side-it-could-not-read ()
  "The two have different fixes: a missing #+NITPICK_HEAD: is yours to add."
  (let (asked)
    (nitpick-test--with-stubs
        ((yes-or-no-p (lambda (prompt) (setq asked prompt) t)))
      (nitpick-forge--require-current
       '((repo . "o/r") (pr . "9") (head . "aaaaaaa1111")) nil)
      (should (string-match-p "the forge did not say" asked))
      (nitpick-forge--require-current '((repo . "o/r") (pr . "9")) "bbbbbbb2222")
      (should (string-match-p "names no commit" asked)))))

(ert-deftest nitpick-test-forge-asks-nothing-when-both-heads-are-known ()
  "The ordinary case must stay one question, the confirmation, not two."
  (nitpick-test--with-stubs
      ((yes-or-no-p (lambda (&rest _) (error "must not be asked"))))
    (should (nitpick-forge--require-current
             '((repo . "o/r") (pr . "9") (head . "aaaaaaa1111")) "aaaaaaa1111"))
    (should-error (nitpick-forge--require-current
                   '((repo . "o/r") (pr . "9") (head . "aaaaaaa1111")) "bbbbbbb2222")
                  :type 'user-error)))

(ert-deftest nitpick-test-forge-github-refuses-a-review-the-pr-moved-past ()
  "And posts nothing: the guard runs inside the publish path, before the write."
  (let (posted)
    (nitpick-test--with-stubs
        ((nitpick--graphql
          (lambda (query _vars)
            (if (string-match-p "repository(owner" query)
                '((repository . ((pullRequest . ((id . "PR_1")
                                                 (headRefOid . "bbbbbbb2222"))))))
              (setq posted t)
              '((addPullRequestReview . ((pullRequestReview . ((url . "u")))))))))) 
      (should-error (nitpick-forge-github-submit
                     '((host . "github.com") (repo . "o/r") (pr . "9")
                       (head . "aaaaaaa1111") (verdict . "COMMENT")
                       (summary . "s") (comments . nil)))
                    :type 'user-error)
      (should-not posted))))

(ert-deftest nitpick-test-forge-gitea-reads-the-head-before-it-posts ()
  "One GET, and only on the request that publishes."
  (let (calls)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitea--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitea--request
          (lambda (url _token _payload &optional method)
            (push (cons (or method "POST") url) calls)
            (if (equal method "GET")
                '((number . 9) (head . ((sha . "aaaaaaa1111"))))
              '((html_url . "https://forge.test/c3"))))))
      (should (equal (nitpick-forge-gitea-submit
                      '((host . "git.gutimore.net") (repo . "gutimore/dotless")
                        (pr . "9") (head . "aaaaaaa1111") (verdict . "COMMENT")
                        (summary . "s") (comments . nil)))
                     "https://forge.test/c3"))
      (setq calls (nreverse calls))
      ;; the describe-the-pull-request endpoint, then the create-review one
      (should (equal (car (nth 0 calls)) "GET"))
      (should (string-suffix-p "/pulls/9" (cdr (nth 0 calls))))
      (should (equal (car (nth 1 calls)) "POST"))
      (should (string-suffix-p "/pulls/9/reviews" (cdr (nth 1 calls)))))))

(ert-deftest nitpick-test-forge-gitea-refuses-a-review-the-pr-moved-past ()
  (let (posted)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitea--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitea--request
          (lambda (_url _token _payload &optional method)
            (if (equal method "GET")
                '((head . ((sha . "bbbbbbb2222"))))
              (setq posted t)
              '((html_url . "u"))))))
      (should-error (nitpick-forge-gitea-submit
                     '((host . "git.gutimore.net") (repo . "gutimore/dotless")
                       (pr . "9") (head . "aaaaaaa1111") (verdict . "COMMENT")
                       (summary . "s") (comments . nil)))
                    :type 'user-error)
      (should-not posted))))

(ert-deftest nitpick-test-submit-does-not-ask-which-worktree ()
  "The driver's check is the authoritative one, so the local one stays quiet
rather than prompting for a checkout to compare against."
  (nitpick-test--in-review
    (nitpick-test--with-stubs
        ((yes-or-no-p (lambda (&rest _) t))
         (nitpick-forge-submit (lambda (&rest _) "https://example/r/1"))
         ;; This fixture is a buffer with no file behind it, and recording the
         ;; submission saves one.
         (save-buffer (lambda (&rest _) nil))
         (read-directory-name (lambda (&rest _) (error "must not be asked"))))
      (should (equal (nitpick-export-submit) "https://example/r/1")))))


;;;; Finding the pull request for a branch

(ert-deftest nitpick-test-forge-finds-nothing-without-a-branch ()
  "A detached HEAD names no branch, and a finder asked for one would guess."
  (nitpick-test--with-stubs
      ((nitpick-forge-github-find-pr (lambda (&rest _) (error "must not be called"))))
    (should-not (nitpick-forge-find-pr "github.com" "o/r" nil))
    (should-not (nitpick-forge-find-pr "github.com" "o/r" ""))))

(ert-deftest nitpick-test-forge-has-no-finder-for-an-unknown-host ()
  "Not an error: nitpick asks for the number instead."
  (should-not (nitpick-forge-find-pr "git.example.invalid" "o/r" "main")))

(ert-deftest nitpick-test-forge-swallows-a-finder-that-fails ()
  "An unreachable forge must leave drafting possible, so this asks instead."
  (let ((nitpick-forge-pr-finders '(("h.example" . (lambda (&rest _)
                                                     (error "no network"))))))
    (should-not (nitpick-forge-find-pr "h.example" "o/r" "main"))))

(defun nitpick-test--cli-stub (json &optional record)
  "Return a `call-process' stub writing JSON to stdout, exiting zero.
`nitpick-forge--cli-json' asks for the destination (t nil) - stdout here,
stderr discarded - so t means this buffer, not a buffer object.  RECORD is
called with the argument list when given."
  (lambda (_program _infile destination &rest args)
    (when record (funcall record args))
    (let ((out (if (consp destination) (car destination) destination)))
      (with-current-buffer (if (bufferp out) out (current-buffer))
        (insert json)))
    0))

(ert-deftest nitpick-test-forge-github-finds-a-pr-by-repo-and-branch ()
  "`gh pr list' takes both, so it answers from outside that checkout too."
  (let (args)
    (nitpick-test--with-stubs
        ((nitpick--gh (lambda () "gh"))
         (call-process (nitpick-test--cli-stub
                        "[{\"number\":447}]"
                        (lambda (received) (setq args received)))))
      (should (equal (nitpick-forge-github-find-pr
                      "github.com" "dlvhdr/gh-dash" "fix/table")
                     447))
      (should (member "--repo" args))
      (should (member "dlvhdr/gh-dash" args))
      (should (member "--head" args))
      (should (member "fix/table" args)))))

(ert-deftest nitpick-test-forge-gitea-finds-a-pr-by-its-head-branch ()
  "The list endpoint has no dependable head filter, so matching is done here."
  (let (url)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitea--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitea--request
          (lambda (u _token _payload &optional _method)
            (setq url u)
            '(((number . 11) (head . ((ref . "other/branch"))))
              ((number . 42) (head . ((ref . "feature/add-thing"))))))))
      (should (equal (nitpick-forge-gitea-find-pr
                      "git.gutimore.net" "gutimore/dotless" "feature/add-thing")
                     42))
      (should (string-prefix-p
               "https://git.gutimore.net/api/v1/repos/gutimore/dotless/pulls?" url))
      ;; a branch no open pull request comes from is not a match
      (should-not (nitpick-forge-gitea-find-pr
                   "git.gutimore.net" "gutimore/dotless" "nothing/here")))))


;;;; GitLab

(ert-deftest nitpick-test-forge-gitlab-reads-the-iid ()
  "GitLab numbers a merge request per project, and calls that number `iid'."
  (let (url)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitlab--request
          (lambda (u _token _payload &optional _method)
            (setq url u)
            '(((iid . 77) (title . "x"))))))
      (should (equal (nitpick-forge-gitlab-find-pr "gitlab.com" "g/p" "topic") 77))
      ;; the host it was asked about, not one read from a checkout
      (should (string-prefix-p "https://gitlab.com/api/v4/projects/g%2Fp/" url))
      (should (string-match-p "source_branch=topic" url)))))

(ert-deftest nitpick-test-forge-gitlab-takes-a-project-as-one-segment ()
  "A nested group is a path, and GitLab takes the whole of it URL-encoded."
  (should (equal (nitpick-forge-gitlab--project-url "gitlab.com" "grp/sub/proj")
                 "https://gitlab.com/api/v4/projects/grp%2Fsub%2Fproj")))

(ert-deftest nitpick-test-forge-gitlab-names-the-reviewer-states-gitlab-uses ()
  "Approving is a second request, so there is no approving state here."
  (should (equal (nitpick-forge-gitlab--reviewer-state "COMMENT") "reviewed"))
  (should (equal (nitpick-forge-gitlab--reviewer-state "APPROVE") "reviewed"))
  (should (equal (nitpick-forge-gitlab--reviewer-state "REQUEST_CHANGES")
                 "requested_changes"))
  (should-error (nitpick-forge-gitlab--reviewer-state "LGTM") :type 'user-error))

(defconst nitpick-test--gitlab-diff
  (concat "@@ -10,6 +10,7 @@ context\n"
          " kept one\n"
          "-gone\n"
          "+added\n"
          "+added too\n"
          " kept two\n")
  "One hunk with a context line, a removal and two additions.
Old 10 is `kept one', new 10 the same line; old 11 is `gone'; new 11 and 12 are
the additions; old 12 and new 13 are `kept two'.")

(ert-deftest nitpick-test-forge-gitlab-pairs-only-the-lines-both-sides-have ()
  (let* ((pairs (nitpick-forge-gitlab--pairs nitpick-test--gitlab-diff))
         (new->old (car pairs))
         (old->new (cdr pairs)))
    (should (equal (gethash 10 new->old) 10))
    (should (equal (gethash 13 new->old) 12))
    (should (equal (gethash 12 old->new) 13))
    ;; an added line has no old number, and a removed one no new number
    (should-not (gethash 11 new->old))
    (should-not (gethash 12 new->old))
    (should-not (gethash 11 old->new))))

(ert-deftest nitpick-test-forge-gitlab-anchors-an-unchanged-line-on-both-sides ()
  "GitLab wants both numbers for a line neither side changed, and one for a
line only one side has - which is the whole reason the diff is read."
  (let ((files (nitpick-forge-gitlab--files
                `(((old_path . "a.hs") (new_path . "a.hs")
                   (diff . ,nitpick-test--gitlab-diff)))))
        (refs '((base_sha . "base") (start_sha . "start") (head_sha . "head"))))
    (let ((unchanged (nitpick-forge-gitlab--position
                      '((path . "a.hs") (line . 13) (side . "RIGHT")) files refs)))
      (should (equal (alist-get 'new_line unchanged) 13))
      (should (equal (alist-get 'old_line unchanged) 12))
      (should (equal (alist-get 'base_sha unchanged) "base"))
      (should (equal (alist-get 'start_sha unchanged) "start"))
      (should (equal (alist-get 'head_sha unchanged) "head"))
      (should (equal (alist-get 'position_type unchanged) "text")))
    (let ((added (nitpick-forge-gitlab--position
                  '((path . "a.hs") (line . 11) (side . "RIGHT")) files refs)))
      (should (equal (alist-get 'new_line added) 11))
      (should-not (assq 'old_line added)))
    (let ((removed (nitpick-forge-gitlab--position
                    '((path . "a.hs") (line . 11) (side . "LEFT")) files refs)))
      (should (equal (alist-get 'old_line removed) 11))
      (should-not (assq 'new_line removed)))))

(ert-deftest nitpick-test-forge-gitlab-carries-both-paths-of-a-rename ()
  "A renamed file is two paths, and a position asks for both - found by
either, since a comment names only the one it was written against."
  (let ((files (nitpick-forge-gitlab--files
                '(((old_path . "old.hs") (new_path . "new.hs") (diff . ""))))))
    (dolist (path '("new.hs" "old.hs"))
      (let ((position (nitpick-forge-gitlab--position
                       `((path . ,path) (line . 3) (side . "RIGHT")) files nil)))
        (should (equal (alist-get 'old_path position) "old.hs"))
        (should (equal (alist-get 'new_path position) "new.hs"))))))

(ert-deftest nitpick-test-forge-gitlab-posts-a-file-it-knows-nothing-about ()
  "A file GitLab collapsed carries no diff text.  One side and let the API
decide beats refusing to post the review at all."
  (let ((position (nitpick-forge-gitlab--position
                   '((path . "a.hs") (line . 7) (side . "RIGHT")) nil nil)))
    (should (equal (alist-get 'new_line position) 7))
    (should (equal (alist-get 'old_path position) "a.hs"))
    (should (equal (alist-get 'new_path position) "a.hs"))
    (should-not (assq 'old_line position))))

(ert-deftest nitpick-test-forge-gitlab-pages-through-the-diff ()
  "A page short of what was asked for is the last one."
  (let ((pages 0))
    (nitpick-test--with-stubs
        ((nitpick-forge-gitlab--request
          (lambda (&rest _)
            (setq pages (1+ pages))
            (if (= pages 1)
                (make-list 100 '((new_path . "a") (old_path . "a") (diff . "")))
              (list '((new_path . "b") (old_path . "b") (diff . "")))))))
      (should (equal (length (nitpick-forge-gitlab--diffs "h" "o/r" "9" "tok")) 101))
      (should (equal pages 2)))))

(defun nitpick-test--gitlab-submit-stub (record &optional answer)
  "Return a request stub handing each request to RECORD, answering ANSWER.
A merge request answers the GET that reads it; the drafts already on it answer
none, which is the case every test here but one is about."
  (lambda (url _token payload &optional method)
    (funcall record (list (or method "POST") url payload))
    (cond
     ((and (equal method "GET") (string-suffix-p "/draft_notes" url)) nil)
     ((equal method "GET")
      '((sha . "aaaaaaa1111")
        (web_url . "https://gitlab.test/g/p/-/merge_requests/9")
        (diff_refs . ((base_sha . "base") (start_sha . "start")
                      (head_sha . "head")))))
     (t answer))))

(ert-deftest nitpick-test-forge-gitlab-drafts-then-publishes-the-batch ()
  "No one request takes a whole review, so comments go out as drafts and one
publish posts them with the summary and the verdict."
  (let (requests)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitlab--diffs (lambda (&rest _) nil))
         (nitpick-forge-gitlab--request (nitpick-test--gitlab-submit-stub
           (lambda (request) (push request requests)))))
      (let ((url (nitpick-forge-gitlab-submit
                  '((host . "gitlab.test") (repo . "g/p") (pr . "9")
                    (head . "aaaaaaa1111") (verdict . "REQUEST_CHANGES")
                    (summary . "Not yet.")
                    (comments . (((path . "a.hs") (line . 12) (side . "RIGHT")
                                  (body . "one"))
                                 ((path . "b.hs") (line . 3) (side . "RIGHT")
                                  (body . "two"))))))))
        (should (equal url "https://gitlab.test/g/p/-/merge_requests/9")))
      (let* ((sent (nreverse requests))
             (drafts (seq-filter (lambda (r) (string-suffix-p "/draft_notes" (nth 1 r)))
                                 sent))
             (publish (seq-find (lambda (r)
                                  (string-suffix-p "/draft_notes/bulk_publish" (nth 1 r)))
                                sent)))
        ;; one GET for the drafts already there, then one POST per comment
        (should (equal (length (seq-filter (lambda (r) (equal (nth 0 r) "POST")) drafts))
                       2))
        (should (equal (alist-get 'note (nth 2 (nth 1 drafts))) "one"))
        (should (equal (alist-get 'reviewer_state (nth 2 publish)) "requested_changes"))
        (should (equal (alist-get 'note (nth 2 publish)) "Not yet."))
        ;; the publish is last: a draft written after it would not be in the review
        (should (equal (nth 1 (car (last sent))) (nth 1 publish)))))))

(ert-deftest nitpick-test-forge-gitlab-omits-an-empty-summary ()
  (let (requests)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitlab--diffs (lambda (&rest _) nil))
         (nitpick-forge-gitlab--request (nitpick-test--gitlab-submit-stub
           (lambda (request) (push request requests)))))
      (nitpick-forge-gitlab-submit
       '((host . "h") (repo . "o/r") (pr . "9") (head . "aaaaaaa1111")
         (verdict . "COMMENT") (summary . "")
         (comments . (((path . "a") (line . 1) (side . "RIGHT") (body . "b"))))))
      (let ((publish (seq-find (lambda (r)
                                 (string-suffix-p "/draft_notes/bulk_publish" (nth 1 r)))
                               requests)))
        (should-not (assq 'note (nth 2 publish)))))))

(ert-deftest nitpick-test-forge-gitlab-approves-in-a-second-request ()
  "GitLab keeps approval apart from the review, so APPROVE is two requests -
and only APPROVE is."
  (dolist (case '(("APPROVE" . t) ("COMMENT" . nil)))
    (let (requests)
      (nitpick-test--with-stubs
          ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
           (nitpick-forge-gitlab--diffs (lambda (&rest _) nil))
           (nitpick-forge-gitlab--request (nitpick-test--gitlab-submit-stub
           (lambda (request) (push request requests)))))
        (nitpick-forge-gitlab-submit
         `((host . "h") (repo . "o/r") (pr . "9") (head . "aaaaaaa1111")
           (verdict . ,(car case)) (summary . "ok") (comments . nil)))
        (should (eq (and (seq-find (lambda (r) (string-suffix-p "/approve" (nth 1 r)))
                                   requests)
                         t)
                    (cdr case)))))))

(ert-deftest nitpick-test-forge-gitlab-publishes-even-when-approving-fails ()
  "Approval needs an API the instance may not have licensed.  By then the
review is posted, so this is a message about an approval, not an error."
  (let (messaged)
    (nitpick-test--with-stubs
        ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
         (nitpick-forge-gitlab--diffs (lambda (&rest _) nil))
         (message (lambda (format &rest args)
                    (setq messaged (apply #'format format args))))
         (nitpick-forge-gitlab--request
          (lambda (url _token _payload &optional method)
            (cond
             ((string-suffix-p "/approve" url) (error "403: forbidden"))
             ((and (equal method "GET") (string-suffix-p "/draft_notes" url)) nil)
             ((equal method "GET")
              '((sha . "aaaaaaa1111") (web_url . "https://u")
                (diff_refs . nil)))
             (t nil)))))
      (should (equal (nitpick-forge-gitlab-submit
                      '((host . "h") (repo . "o/r") (pr . "9")
                        (head . "aaaaaaa1111") (verdict . "APPROVE")
                        (summary . "ok") (comments . nil)))
                     "https://u"))
      (should (string-match-p "could not be approved" messaged)))))

(ert-deftest nitpick-test-forge-gitlab-offers-to-discard-drafts-in-the-way ()
  "Drafts already on the merge request would be published by this review, so
they are asked about - and a no stops the submit rather than posting them."
  (let (requests)
    (nitpick-test--with-stubs
        ((yes-or-no-p (lambda (&rest _) t))
         (nitpick-forge-gitlab--request
          (lambda (url _token _payload &optional method)
            (push (list (or method "POST") url) requests)
            (and (equal method "GET") '(((id . 3)) ((id . 7)))))))
      (nitpick-forge-gitlab--clear-drafts "h" "o/r" "9" "tok")
      (should (equal (seq-filter (lambda (r) (equal (nth 0 r) "DELETE"))
                                 (nreverse requests))
                     '(("DELETE" "https://h/api/v4/projects/o%2Fr/merge_requests/9/draft_notes/3")
                       ("DELETE" "https://h/api/v4/projects/o%2Fr/merge_requests/9/draft_notes/7"))))))
  (nitpick-test--with-stubs
      ((yes-or-no-p (lambda (&rest _) nil))
       (nitpick-forge-gitlab--request
        (lambda (_url _token _payload &optional method)
          (if (equal method "DELETE")
              (error "should not delete what it was told to keep")
            '(((id . 3)))))))
    (should-error (nitpick-forge-gitlab--clear-drafts "h" "o/r" "9" "tok")
                  :type 'user-error)))

(ert-deftest nitpick-test-forge-gitlab-refuses-a-review-the-mr-has-moved-past ()
  "The head check lives in the publish path, so no driver can skip it."
  (nitpick-test--with-stubs
      ((nitpick-forge-gitlab--token (lambda (&rest _) "tok"))
       (nitpick-forge-gitlab--request
        (lambda (_url _token _payload &optional method)
          (if (equal method "GET")
              '((sha . "bbbbbbb2222") (web_url . "https://u") (diff_refs . nil))
            (error "should not post against a head the review is not on")))))
    (let ((err (should-error
                (nitpick-forge-gitlab-submit
                 '((host . "h") (repo . "o/r") (pr . "9") (head . "aaaaaaa1111")
                   (verdict . "COMMENT") (summary . "s") (comments . nil)))
                :type 'user-error)))
      (should (string-match-p "nitpick-rebase" (error-message-string err))))))

(ert-deftest nitpick-test-forge-gitlab-takes-the-token-from-the-environment ()
  (nitpick-test--with-stubs
      ((getenv (lambda (name) (and (equal name "GITLAB_TOKEN") "tok-gl"))))
    (should (equal (nitpick-forge-gitlab--token "gitlab.com") "tok-gl"))))

(ert-deftest nitpick-test-forge-gitlab-is-the-driver-for-a-gitlab-host ()
  (should (eq (nitpick-forge-driver "gitlab.com") #'nitpick-forge-gitlab-submit)))

(ert-deftest nitpick-test-forge-cli-json-answers-nil-on-failure ()
  (nitpick-test--with-stubs
      ((call-process (lambda (&rest _) 1)))
    (should-not (nitpick-forge--cli-json "glab" "mr" "list"))))


;;;; Where the pull request is read in a browser

(ert-deftest nitpick-test-forge-pr-url-per-forge ()
  "Every forge spells that path differently, so each is spelled out."
  (should (equal (nitpick-forge-pr-url "github.com" "o/r" 7)
                 "https://github.com/o/r/pull/7"))
  (should (equal (nitpick-forge-pr-url "git.gutimore.net" "gutimore/dotless" 99)
                 "https://git.gutimore.net/gutimore/dotless/pulls/99"))
  (should (equal (nitpick-forge-pr-url "codeberg.org" "o/r" 12)
                 "https://codeberg.org/o/r/pulls/12"))
  (should (equal (nitpick-forge-pr-url "gitlab.com" "g/sub/p" 5)
                 "https://gitlab.com/g/sub/p/-/merge_requests/5"))
  ;; the number arrives as a string from a document and as an integer from git
  (should (equal (nitpick-forge-pr-url "github.com" "o/r" "7")
                 "https://github.com/o/r/pull/7")))

(ert-deftest nitpick-test-forge-pr-url-guesses-nothing ()
  "A guessed path is a link that 404s, so an unknown host gets none."
  (should-not (nitpick-forge-pr-url "git.example.invalid" "o/r" 7))
  (should-not (nitpick-forge-pr-url "github.com" "o/r" nil))
  (should-not (nitpick-forge-pr-url "github.com" nil 7)))

(provide 'nitpick-test)
;;; nitpick-test.el ends here
