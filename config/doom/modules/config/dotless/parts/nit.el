;;; parts/nit.el -*- lexical-binding: t; -*-

;; File a "nit" - a durable tip about how code should be written - from the
;; buffer the thought occurred in. The store is the same Org file the `nit' CLI
;; writes and the `ousterhout' skill reads, so a tip typed here reaches every
;; harness.
;;
;; A nit is not a review comment: it carries no line anchor and is never posted.
;; `parts/nitpick.el' is the line-pinned, postable one.

(defvar +nit-executable "nit"
  "The `nit' CLI. It owns the store's path, preamble and ids.")

(defvar +nit-capture-key "i"
  "Key for the nit entry in the `org-capture' menu.")

(defvar +nit-capture-description "Nit - a code taste tip"
  "Description of the nit entry in the `org-capture' menu.")

(defvar +nit--file nil
  "Store the running capture files into, for `+nit--after-finalize'.")

(defvar +nit--filed nil
  "Non-nil once a capture is filed, until its id has been backfilled.")

(defvar +nit--bounds nil
  "Lines to quote, as a cons of positions, or nil for none.
Bound by `+nit-capture' so an explicit range survives into the template
function, where the region may no longer be live.")

(defun +nit--run (&rest args)
  "Run `nit' with ARGS in `default-directory'; return stdout trimmed.
Nil when the CLI is missing or fails, which every caller treats as `no
answer' rather than an error: a machine whose flake predates `nit' should
still get a capture menu."
  (with-temp-buffer
    (let ((code (ignore-errors
                  (apply #'process-file +nit-executable nil t nil args))))
      (and (eq code 0) (string-trim (buffer-string))))))

(defun +nit--domains ()
  "The domain headings the store already uses."
  (split-string (or (+nit--run "domains") "") "\n" t))

(defun +nit--src-lang ()
  "The Org src language for this buffer's major mode.
`org-src-lang-modes' maps the language to the mode, so it is read backwards;
a tree-sitter mode answers for the mode it mirrors."
  (let ((base (string-remove-suffix
               "-ts" (string-remove-suffix "-mode" (symbol-name major-mode)))))
    (or (car (rassq (intern base) org-src-lang-modes)) base)))

(defun +nit--quote (bounds)
  "An Org src block holding the lines BOUNDS spans, or the empty string.
The exhibit the tip is about, not an anchor: a nit outlives the file it was
noticed in, so no path and no line number are recorded with it."
  (if (not bounds)
      ""
    (require 'org-src)
    (let ((text (buffer-substring-no-properties (car bounds) (cdr bounds)))
          (lang (+nit--src-lang)))
      ;; Unescaped, a selected line starting with `*' reads as a heading and
      ;; `org-capture-verify-tree' refuses the whole template.
      (setq text (org-escape-code-in-string text))
      (format "#+begin_src %s\n%s#+end_src\n\n"
              lang (if (string-suffix-p "\n" text) text (concat text "\n"))))))

(defun +nit-capture-template ()
  "Return the capture template for a nit on the region or thought at point.
`org-capture' calls this before the target function, with the original buffer
current and the region still live, so the domain, the origin and the quoted
lines are all worked out here."
  ;; Before the prompts rather than after them: the target function cannot run
  ;; without the CLI either, and by then four answers have been typed.
  (unless (executable-find +nit-executable)
    (user-error "nit: `%s' is not on PATH" +nit-executable))
  (let* ((domains (+nit--domains))
         (domain (completing-read "Domain: " domains))
         (origin (+nit--run "origin"))
         (quoted (+nit--quote (or +nit--bounds
                                  (and (use-region-p)
                                       (cons (region-beginning) (region-end)))))))
    (org-capture-put :nit-domain domain)
    (concat "* %^{Nit title} %^g\n"
            ":PROPERTIES:\n"
            ":ADDED: %<[%Y-%m-%d %a]>\n"
            (when origin (format ":ORIGIN: %s\n" origin))
            ":END:\n\n"
            "%?\n\n"
            quoted
            ;; The case the rule does not cover. Without one a tip fires on code
            ;; it was never about, which is `ousterhout' reporting noise.
            "- Not when: %^{Not when (blank for none)}\n")))

(defun +nit-capture-target ()
  "Visit the nit store and put point on the domain this tip is filed under.
Called after `+nit-capture-template', which is what leaves the domain to
read.  Point is left on the heading, so `org-capture' files the tip as its
last child and sets the level itself."
  (let ((file (or (+nit--run "init")
                  (user-error "nit: cannot run `%s'" +nit-executable)))
        (domain (org-capture-get :nit-domain)))
    (setq +nit--file file)
    (set-buffer (org-capture-target-buffer file))
    (unless (derived-mode-p 'org-mode) (org-mode))
    (widen)
    (goto-char (point-min))
    (unless (re-search-forward
             (format "^\\* %s[ \t]*\\(?::[^ \t]*:[ \t]*\\)?$" (regexp-quote domain))
             nil t)
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "\n* " domain "\n")
      (forward-line -1))
    (beginning-of-line)))

(defun +nit--before-finalize ()
  "Tidy the new entry and save the store.
`org-capture' runs this on the finishing path alone, but it has widened the
buffer by then, so the entry is bounded by the markers delimiting it rather
than searched for: another tip's empty exclusion is not ours to delete.  The
save is here because the template asks `org-capture' not to - it saves an
abandoned capture too."
  (when-let* ((beg (org-capture-get :begin-marker 'local))
              (end (org-capture-get :end-marker 'local)))
    (save-excursion
      (save-restriction
        (narrow-to-region beg end)
        (goto-char (point-min))
        ;; The exclusion is optional, and an unanswered prompt leaves a bare label
        (when (re-search-forward "^[ \t]*- Not when:[ \t]*$" nil t)
          (delete-region (line-beginning-position)
                         (min (point-max) (1+ (line-end-position)))))
        (goto-char (point-min))
        (when (re-search-forward org-outline-regexp-bol nil t)
          (end-of-line)
          (skip-chars-backward " \t")
          (delete-region (point) (line-end-position))
          (org-align-tags)))))
  (save-buffer)
  (setq +nit--filed t))

(defun +nit--after-finalize ()
  "Let the CLI give the new tip its stable id, then show it.
Ids come from a high-water mark in the store's own header, because an id is
never reused; `nit reindex' owns that arithmetic, so it is asked rather than
reimplemented here."
  (when +nit--filed
    (setq +nit--filed nil)
    (+nit--run "reindex")
    (when-let* ((buf (and +nit--file (find-buffer-visiting +nit--file))))
      (with-current-buffer buf
        (unless (buffer-modified-p) (revert-buffer t t t))))))

(defun +nit-capture-entry ()
  "Return the nit `org-capture-templates' entry."
  (list +nit-capture-key
        +nit-capture-description
        'entry
        '(function +nit-capture-target)
        '(function +nit-capture-template)
        :empty-lines 1
        :no-save t
        :before-finalize #'+nit--before-finalize
        :after-finalize #'+nit--after-finalize))

(defun +nit-register-capture-template ()
  "Add the nit template to `org-capture-templates'."
  (interactive)
  (let ((entry (+nit-capture-entry)))
    (setq org-capture-templates
          (append (assoc-delete-all (car entry) (copy-sequence org-capture-templates))
                  (list entry)))))

(defun +nit-capture (&optional beg end)
  "Record a nit about BEG..END, or about nothing in particular.
With a region, those lines go in as the exhibit.  The capture menu is skipped;
`C-c C-c' files the tip and `C-c C-k' abandons it, as in any other capture."
  (interactive (if (use-region-p) (list (region-beginning) (region-end)) nil))
  (let ((org-capture-entry (+nit-capture-entry))
        (+nit--bounds (and beg (cons beg end))))
    (org-capture)))

;; After `parts/org.el': its `setq org-capture-templates' replaces the list
;; wholesale, so registering earlier would be undone.
(after! org
  (+nit-register-capture-template))

(map! :leader :desc "Record a nit" "n i" #'+nit-capture)
