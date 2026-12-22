;;; nit-capture-check.el --- e2e for the nit org-capture part -*- lexical-binding: t; -*-

;; Drives `parts/nit.el' through real `org-capture' calls against the real
;; `nit' CLI, with the prompts stubbed, and reads the store back. NITS_FILE is
;; the store, NIT_EL the part under test.

(require 'org)
(require 'org-capture)
(require 'cl-lib)
(require 'subr-x)

;; The Doom macros the part uses. Only the loading, not the behaviour tested.
(defmacro after! (_feature &rest body) `(progn ,@body))
(defmacro map! (&rest _) nil)

(load (expand-file-name (getenv "NIT_EL")) nil t)

(defvar nt-answers nil)
(defun nt-answer (key) (cdr (assoc key nt-answers)))

(defun nt-prompt (prompt)
  (cond ((string-prefix-p "Domain" prompt) (nt-answer 'domain))
        ((string-prefix-p "Nit title" prompt) (nt-answer 'title))
        ((string-prefix-p "Not when" prompt) (or (nt-answer 'notwhen) ""))
        (t (error "unexpected prompt: %s" prompt))))

(defun nt-run (answers body &optional setup kill)
  "File one nit, answering ANSWERS and typing BODY, after SETUP in the source
buffer.  KILL abandons the capture instead of finishing it."
  (let ((nt-answers answers))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt &rest _) (nt-prompt prompt))))
      (cl-letf (((symbol-function 'completing-read-multiple)
                 (lambda (&rest _) (or (nt-answer 'tags) '()))))
        (with-temp-buffer
          (when setup (funcall setup))
          (+nit-capture (and (use-region-p) (region-beginning))
                        (and (use-region-p) (region-end)))
          (insert body)
          (if kill (org-capture-kill) (org-capture-finalize)))))))

(defun nt-store ()
  (with-temp-buffer (insert-file-contents (getenv "NITS_FILE")) (buffer-string)))

(defun nt-count (re s)
  (let ((n 0) (i 0))
    (while (string-match re s i) (setq n (1+ n) i (1+ (match-end 0))))
    n))

(defun nt-should (ok msg)
  (if ok
      (princ (format "ok   %s\n" msg))
    (princ (format "FAIL %s\n%s\n" msg (nt-store)))
    (kill-emacs 1)))

;;;; A plain tip, no region, into a domain the store has never seen

(nt-run '((domain . "Nix")
          (title . "Name overlay packages by callPackage")
          (tags . ("overlay" "flake"))
          (notwhen . "the derivation is a one-line alias"))
        "Inline a derivation and nothing can build it alone.")

(let ((s (nt-store)))
  (nt-should (string-match-p "^\\* Nix$" s) "domain heading created")
  (nt-should (string-match-p "^\\*\\* Name overlay packages by callPackage +:overlay:flake:$" s)
             "tip filed as a child, tags aligned")
  (nt-should (string-match-p "^:ID: n1$" s) "id backfilled by reindex")
  (nt-should (string-match-p "^:ORIGIN: " s) "origin recorded")
  (nt-should (string-match-p "^- Not when: the derivation is a one-line alias$" s)
             "exclusion kept")
  (nt-should (not (string-match-p "begin_src" s)) "no exhibit without a region"))

;;;; A second tip in that same domain, from a region, with neither tags nor
;;;; an exclusion

(nt-run '((domain . "Nix") (title . "Prefer lib.getExe over a bin path"))
        "A path by hand breaks when the output name changes."
        (lambda ()
          (emacs-lisp-mode)
          (insert "(defun f ()\n  * not a heading\n  #+not a keyword\n)\n")
          (set-mark (point-min))
          (goto-char (point-max))
          (activate-mark)))

(let ((s (nt-store)))
  (nt-should (= 1 (nt-count "^\\* Nix$" s)) "still exactly one Nix heading")
  (nt-should (string-match-p "^#\\+begin_src elisp$" s)
             "exhibit uses the mode's org language")
  (nt-should (string-match-p "^  ,\\* not a heading$" s) "a `*' line is escaped")
  (nt-should (string-match-p "^  ,#\\+not a keyword$" s) "a `#+' line is escaped")
  (nt-should (string-match-p "^\\*\\* Prefer lib\\.getExe over a bin path$" s)
             "no trailing space without tags")
  (nt-should (string-match-p "^:ID: n2$" s) "second id")
  (nt-should (not (string-match-p "^- Not when:[ \t]*$" s)) "empty exclusion dropped"))

;;;; An abandoned capture writes nothing

(let ((before (nt-store)))
  (nt-run '((domain . "Rust") (title . "junk")) "nope" nil t)
  (nt-should (equal before (nt-store)) "an abandoned capture writes nothing"))

;;;; A hand-written tip's own bare exclusion is not ours to delete

(when-let* ((b (find-buffer-visiting (getenv "NITS_FILE")))) (kill-buffer b))
(with-temp-buffer
  (insert-file-contents (getenv "NITS_FILE"))
  (goto-char (point-max))
  (insert "\n* Shell\n\n** Quote every expansion\n\n- Not when: \n")
  (write-region (point-min) (point-max) (getenv "NITS_FILE") nil 'quiet))

(nt-run '((domain . "Shell") (title . "Prefer printf to echo"))
        "echo eats backslashes.")

(let ((s (nt-store)))
  (nt-should (= 1 (nt-count "^- Not when: $" s))
             "the other tip's bare exclusion survives, ours is gone")
  (nt-should (string-match-p "^\\*\\* Prefer printf to echo$" s) "the new tip is filed")
  ;; reindex backfills every id-less tip, the hand-written one included
  (nt-should (string-match-p "^:ID: n4$" s)
             "ids keep counting past the hand-written tip"))

;;;; The CLI reads back what Emacs filed - the contract with `ousterhout'

(defun nt-nit (&rest args)
  (with-temp-buffer
    (apply #'process-file "nit" nil t nil args)
    (buffer-string)))

(let ((domains (nt-nit "domains"))
      (nix (nt-nit "list" "--domain" "Nix"))
      (tagged (nt-nit "list" "--tag" "overlay")))
  (nt-should (string-match-p "^Nix$" domains) "nit domains sees the new domain")
  (nt-should (string-match-p "Prefer lib\\.getExe" nix) "nit list returns the tip")
  (nt-should (string-match-p "#\\+begin_src elisp" nix) "the exhibit comes back with it")
  (nt-should (string-match-p "Name overlay packages" tagged) "the org tags filter")
  (nt-should (not (string-match-p "Prefer lib\\.getExe" tagged)) "and only those"))

(princ "\nnit capture: all checks passed\n")
