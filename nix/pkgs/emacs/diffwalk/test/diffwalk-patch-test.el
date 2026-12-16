;;; diffwalk-patch-test.el --- Tests for diffwalk-patch -*- lexical-binding: t; -*-

;;; Commentary:

;; Hermetic ERT suite: no magit.  Washing is magit's washer and cannot run here,
;; so what is asserted is the text handed to it and the source built around it.

;;; Code:

(require 'ert)
(require 'diffwalk-patch)

(defun diffwalk-patch-test--stripped (text)
  "Return TEXT with its header prefixes stripped, as the washer wants them."
  (with-temp-buffer
    (insert text)
    (diffwalk-patch--strip-prefixes)
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest diffwalk-patch-test-strips-the-a-and-b-prefixes ()
  "magit's washer reads what `git diff --no-prefix' writes."
  (should (equal (diffwalk-patch-test--stripped
                  "diff --git a/src/a.el b/src/a.el\n--- a/src/a.el\n+++ b/src/a.el\n")
                 "diff --git src/a.el src/a.el\n--- src/a.el\n+++ src/a.el\n")))

(ert-deftest diffwalk-patch-test-leaves-a-rename-naming-both-paths ()
  "Only a file renamed to itself is the prefixes talking."
  (should (equal (diffwalk-patch-test--stripped
                  "diff --git a/old.el b/new.el\n--- a/old.el\n+++ b/new.el\n")
                 "diff --git a/old.el b/new.el\n--- old.el\n+++ new.el\n")))

(ert-deftest diffwalk-patch-test-strips-a-binary-notice ()
  "Which names its two paths the same way a header does."
  (should (equal (diffwalk-patch-test--stripped
                  "diff --git a/logo.png b/logo.png\nBinary files a/logo.png and b/logo.png differ\n")
                 "diff --git logo.png logo.png\nBinary files logo.png and logo.png differ\n")))

(ert-deftest diffwalk-patch-test-leaves-hunk-lines-alone ()
  "A patch of a patch has lines inside its hunks that look like headers."
  (let ((text (concat "diff --git a/p.diff b/p.diff\n"
                      "@@ -1,2 +1,2 @@\n"
                      "-diff --git a/x b/x\n"
                      "+--- a/x\n")))
    (should (equal (diffwalk-patch-test--stripped text)
                   (concat "diff --git p.diff p.diff\n"
                           "@@ -1,2 +1,2 @@\n"
                           "-diff --git a/x b/x\n"
                           "+--- a/x\n")))))

(ert-deftest diffwalk-patch-test-recognises-a-diff ()
  "What magit's washer would find a file in, and what it would not."
  (should (diffwalk-patch-diff-p "diff --git a/a.el b/a.el\n"))
  (should (diffwalk-patch-diff-p "--- a/a.el\n+++ b/a.el\n"))
  (should-not (diffwalk-patch-diff-p "Subject: not a patch\n")))

(ert-deftest diffwalk-patch-test-source-refuses-text-with-no-diff-in-it ()
  "Said where the patch is read, not where the tree would come up empty."
  (should-error (diffwalk-patch-source "nothing here\n" "note.txt" "/tmp/wt")
                :type 'user-error))

(ert-deftest diffwalk-patch-test-source-names-no-sides ()
  "No patch says the revision it was taken against."
  (let ((source (diffwalk-patch-source "diff --git a/a.el b/a.el\n"
                                       "p.diff" "/tmp/wt")))
    (should-not (diffwalk-source-sides source))
    (should-not (diffwalk-source-check-out source))
    ;; the washed buffer is the source's own: it made it
    (should (diffwalk-source-own source))
    (should (equal (diffwalk-source-root source) "/tmp/wt"))
    (should (equal (diffwalk-source-label source) "p.diff"))))

(ert-deftest diffwalk-patch-test-buffer-name-says-which-patch ()
  "One per patch, so a re-read finds the buffer it already washed."
  (should (equal (diffwalk-patch-buffer-name "p.diff")
                 "*diffwalk-patch: p.diff*")))

(provide 'diffwalk-patch-test)
;;; diffwalk-patch-test.el ends here
