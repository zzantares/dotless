;;; nitpick-org.el --- Org-backed batched reviews for nitpick -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (magit "4.0"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; A review as an Org document: one file per pull request, drafted offline,
;; fine-tuned as a document, posted later by `ox-nitpick'.  Nothing here talks
;; to a forge, so a whole review can be written with the network down.
;;
;; Drafting is `org-capture', not a composer of our own.  The template is a real
;; entry in `org-capture-templates' - see
;; `nitpick-org-register-capture-template' - so it appears in the capture menu
;; beside everything else, and `C-c C-c', `C-c C-k' and refiling all behave as
;; they do anywhere.
;;
;; Two entry points reach the same template: the capture menu, and
;; `nitpick-org-comment', which binds `org-capture-entry' so no menu appears.
;;
;; Documents live under `nitpick-org-directory', keyed by host, repository and
;; pull request number:
;;
;;     ~/Documents/org/nitpick/github.com/dlvhdr/gh-dash/447.org

;;; Code:

(require 'org)
(require 'org-capture)
(require 'subr-x)

(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function magit-git-string "magit-git" (&rest args))
(declare-function magit-git-insert "magit-git" (&rest args))
(declare-function magit-main-branch "magit-git" ())
(declare-function nitpick--comment-target "nitpick" (beg end))
(declare-function nitpick--pr-ctx "nitpick" (&optional root))
(declare-function nitpick--remote "nitpick" ())
(declare-function nitpick-drift-report "nitpick-drift" ())
(declare-function nitpick-forge-find-pr "nitpick-forge" (host repo branch))
(declare-function nitpick-forge-driver "nitpick-forge" (host))
(declare-function nitpick-forge-pr-url "nitpick-forge" (host repo number))
(declare-function evil-visual-state-p "evil-states" (&optional state))
(declare-function evil-exit-visual-state "evil-states" (&optional buffer message))

(defgroup nitpick-org nil
  "Pull request reviews kept as Org documents."
  :group 'nitpick
  :prefix "nitpick-org-")

(defcustom nitpick-org-directory "~/Documents/org/nitpick"
  "Directory holding the review documents.
A review is filed under <host>/<owner>/<repo>/<number>.org.  The host rather
than a forge name: the kind of forge is derivable from the host, and the host
is never ambiguous."
  :type 'directory
  :group 'nitpick-org)

(defcustom nitpick-org-capture-key "v"
  "Key for nitpick's entry in the `org-capture' menu.
Matches `nitpick-keymap-prefix' (C-c v) by default."
  :type 'string
  :group 'nitpick-org)

(defcustom nitpick-org-capture-description "Nitpick review comment"
  "Description of nitpick's entry in the `org-capture' menu."
  :type 'string
  :group 'nitpick-org)

(defvar nitpick-org-pr-context-functions nil
  "Functions called with a repository root to name the pull request there.
Each is called until one answers non-nil with a context alist - see
`nitpick-org-pr-context' for the keys.  This is how a review pane that already
knows which pull request it opened answers for it, without nitpick-org having
to know the pane exists.")

(defvar nitpick-org--bounds nil
  "Region to anchor on, as a cons of positions, or nil for the line at point.
Bound by `nitpick-org-comment' so an explicit range survives into the capture
template function, where the region may no longer be live.")

;;;; Naming the document

(defconst nitpick-org--remote-re
  (concat "\\`\\(?:[a-zA-Z][a-zA-Z0-9+.-]*://\\)?" ; scheme
          "\\(?:[^@/]+@\\)?"                       ; user@
          "\\([^/:]+\\)"                           ; host
          "\\(?::[0-9]+\\)?"                       ; :port
          "[/:]"
          ;; Every segment non-empty, and at least two of them, so a bare host
          ;; cannot be read as one by backtracking past the scheme: without
          ;; this, "https://github.com" parses as host "https".  Two or more
          ;; also covers a nested GitLab group.
          "\\([^/:]+\\(?:/[^/:]+\\)+\\)\\'")
  "A git remote URL, in any of the spellings git accepts.
Group 1 is the host, group 2 the path to the repository.  Matched against a
URL whose `.git' suffix and trailing slashes are already gone.")

(defun nitpick-org--parse-remote (url)
  "Return (HOST . OWNER/REPO) for the git remote URL, or nil.
Nil when URL names no repository path, which a bare host does not."
  (when (stringp url)
    (let* ((url (string-trim url))
           (url (replace-regexp-in-string "/+\\'" "" url))
           (url (replace-regexp-in-string "\\.git\\'" "" url)))
      (when (string-match nitpick-org--remote-re url)
        (cons (match-string 1 url) (match-string 2 url))))))

(defun nitpick-org--slug (branch)
  "Return BRANCH as one path component, or nil when there is nothing left.
A branch name carries slashes, and may carry worse: anything outside letters,
digits, dot, underscore and hyphen becomes a hyphen, runs collapse, and the
ends are trimmed so no document starts with a dot."
  (when (and branch (stringp branch))
    (let* ((slug (replace-regexp-in-string "[^A-Za-z0-9._-]+" "-" branch))
           (slug (replace-regexp-in-string "-\\{2,\\}" "-" slug))
           (slug (replace-regexp-in-string "\\`[.-]+\\|[.-]+\\'" "" slug)))
      (unless (string-empty-p slug) slug))))

(defun nitpick-org-directory-for (ctx)
  "Return the directory holding the reviews of the repository CTX names."
  (expand-file-name (format "%s/%s" (alist-get 'host ctx) (alist-get 'repo ctx))
                    (expand-file-name nitpick-org-directory)))

(defun nitpick-org-file (ctx)
  "Return the review document naming the pull request CTX.
Named <number>-<branch>.org, so the directory reads as something rather than
as a column of numbers.  Without a branch to name, the number alone."
  (let ((slug (nitpick-org--slug (alist-get 'branch ctx))))
    (expand-file-name
     (if slug
         (format "%s-%s.org" (alist-get 'number ctx) slug)
       (format "%s.org" (alist-get 'number ctx)))
     (nitpick-org-directory-for ctx))))

(defun nitpick-org-existing-file (ctx)
  "Return the review document already written for the pull request CTX, or nil.
Found by number, because the number is what identifies a review and the branch
in the name is only there to read: a branch renamed mid-review must not strand
the document, or start a second one beside it."
  (let* ((dir (nitpick-org-directory-for ctx))
         (number (alist-get 'number ctx))
         (wanted (nitpick-org-file ctx)))
    (when (file-directory-p dir)
      (or (and (file-exists-p wanted) wanted)
          (car (sort (file-expand-wildcards
                      (expand-file-name (format "%s-*.org" number) dir))
                     #'string<))
          (let ((plain (expand-file-name (format "%s.org" number) dir)))
            (and (file-exists-p plain) plain))))))

;;;; Naming the pull request

(defun nitpick-org--read-number (repo)
  "Read a pull request number of REPO from the minibuffer."
  (truncate (read-number (format "Pull request number for %s: " repo))))

(defun nitpick-org--local-branch ()
  "Return the branch checked out here, or nil on a detached HEAD."
  (let ((branch (magit-git-string "rev-parse" "--abbrev-ref" "HEAD")))
    (and branch (not (equal branch "HEAD")) (not (string-empty-p branch)) branch)))

(defvar nitpick-org--warned-hosts nil
  "Hosts already reported as having no way to submit, this session.")

(defun nitpick-org--warn-unsubmittable (host)
  "Say once per session when HOST has no driver to submit a review to."
  (unless (member host nitpick-org--warned-hosts)
    (push host nitpick-org--warned-hosts)
    (unless (ignore-errors (nitpick-forge-driver host))
      (message "nitpick can draft against %s, but cannot submit to it yet" host))))

(defun nitpick-org--pr-context-from-git (root)
  "Return the pull request context for the repository at ROOT.
The host and repository come from the remote.  The number comes from the
forge, through whichever client answers for that host - `gh\=' for github.com,
the API for Forgejo, Gitea and GitLab - and from the minibuffer when none of
them does, which is what keeps this usable offline."
  (let* ((default-directory root)
         (remote (nitpick--remote))
         (url (or (magit-git-string "remote" "get-url" remote)
                  (user-error "No URL for remote `%s'" remote)))
         (parsed (or (nitpick-org--parse-remote url)
                     (user-error "No host and repository in `%s'" url)))
         (host (car parsed))
         (repo (cdr parsed))
         (branch (nitpick-org--local-branch))
         ;; github.com answers with the base and the head in the same breath,
         ;; so it is asked as a whole rather than through the finder.
         (gh (and (equal host "github.com") (ignore-errors (nitpick--pr-ctx root)))))
    (require 'nitpick-forge)
    (nitpick-org--warn-unsubmittable host)
    (list (cons 'root root)
          (cons 'host host)
          (cons 'repo repo)
          (cons 'number (or (alist-get 'number gh)
                            (nitpick-forge-find-pr host repo branch)
                            (nitpick-org--read-number repo)))
          (cons 'branch (or (alist-get 'branch gh) branch))
          (cons 'base (or (alist-get 'base gh) (magit-main-branch) "main"))
          (cons 'head (or (alist-get 'head gh)
                          (magit-git-string "rev-parse" "HEAD")
                          "")))))

(defun nitpick-org-pr-context (&optional root)
  "Return the pull request under review at ROOT.
Keys: `root', `host', `repo' (owner/name), `number', `branch', `base', `head'.
`nitpick-org-pr-context-functions' is asked first, so a pane that already knows
the pull request is believed over anything guessed from git."
  (let ((root (or root (magit-toplevel)
                  (user-error "Not inside a git repository"))))
    (or (run-hook-with-args-until-success 'nitpick-org-pr-context-functions root)
        (nitpick-org--pr-context-from-git root))))

;;;; The document

(defun nitpick-org--url (ctx)
  "Return the browser URL of the pull request CTX names, or nil.
Written into the document because that is the one thing a review keeps asking
for and the keywords do not answer: owner/name#number names the pull request,
but only the forge knows where it is read."
  (require 'nitpick-forge)
  (nitpick-forge-pr-url (alist-get 'host ctx) (alist-get 'repo ctx)
                        (alist-get 'number ctx)))

(defun nitpick-org--preamble (ctx)
  "Return the keyword preamble for the review document of CTX."
  (let ((url (nitpick-org--url ctx)))
    (concat
     (format "#+TITLE: Review of %s#%s\n"
             (alist-get 'repo ctx) (alist-get 'number ctx))
     (format "#+NITPICK_HOST: %s\n" (alist-get 'host ctx))
     (format "#+NITPICK_REPO: %s\n" (alist-get 'repo ctx))
     (format "#+NITPICK_PR: %s\n" (alist-get 'number ctx))
     ;; Absent on a host no format is known for, rather than guessed wrong.
     (when url (format "#+NITPICK_URL: %s\n" url))
     (format "#+NITPICK_BASE: %s\n" (alist-get 'base ctx))
     (format "#+NITPICK_HEAD: %s\n" (alist-get 'head ctx))
     ;; The checkout the comments were read in.  Recorded here because the
     ;; capture knows it and nothing downstream does: it is what
     ;; `nitpick-drift' compares against to notice the author has pushed.
     (format "#+NITPICK_WORKTREE: %s\n"
             (directory-file-name (alist-get 'root ctx))))))

(defun nitpick-org--ensure-preamble (ctx)
  "Insert the preamble for CTX into the current buffer unless it has one.
A document that predates the URL keyword gains that one line, so an older
review still answers where its pull request is read."
  (save-excursion
    (goto-char (point-min))
    (if (not (re-search-forward "^#\\+NITPICK_PR:.*$" nil t))
        (progn (goto-char (point-min))
               (insert (nitpick-org--preamble ctx) "\n"))
      (let ((after-pr (point))
            (url (save-excursion
                   (goto-char (point-min))
                   (unless (re-search-forward "^#\\+NITPICK_URL:" nil t)
                     (nitpick-org--url ctx)))))
        (when url
          (goto-char after-pr)
          (insert (format "\n#+NITPICK_URL: %s" url)))))))

;;;; Quoting the lines under review

(defun nitpick-org--src-lang (path)
  "Return an Org src-block language for PATH, or nil when none is obvious.
`auto-mode-alist' answers with a mode, a (MODE . t) cell, or a dispatcher
named <lang>-ts-mode-maybe, and the language is what is left of any of them
once the suffix is off."
  (let ((mode (assoc-default path auto-mode-alist #'string-match-p)))
    (when (consp mode) (setq mode (car mode)))
    (when (and mode (symbolp mode))
      (let ((name (replace-regexp-in-string "\\(?:-ts\\)?-mode\\(?:-maybe\\)?\\'" ""
                                            (symbol-name mode))))
        (unless (member name '("fundamental" "text" "conf" "prog" "normal")) name)))))

(defun nitpick-org--file-lines (root rev path start end)
  "Return lines START..END of PATH at REV under ROOT, or nil.
REV nil reads the worktree, which is the version a RIGHT-side anchor names."
  (let ((default-directory root))
    (with-temp-buffer
      (if rev
          (ignore-errors (magit-git-insert "show" (format "%s:%s" rev path)))
        (let ((file (expand-file-name path root)))
          (when (file-readable-p file) (insert-file-contents file))))
      (when (> (buffer-size) 0)
        (goto-char (point-min))
        (forward-line (1- start))
        (let ((beg (point)))
          (forward-line (1+ (- end start)))
          (let ((text (buffer-substring-no-properties beg (point))))
            (unless (string-empty-p (string-trim text)) text)))))))

(defun nitpick-org--quote (target ctx)
  "Return an Org src block holding the lines TARGET anchors on in CTX.
The block is what a drifted review is re-anchored from: after a force-push the
old commit may be unreachable, and these lines are then the only record of what
the comment was written against.  Empty when the lines cannot be read."
  (let* ((path (alist-get 'path target))
         (line (alist-get 'line target))
         (start (or (alist-get 'start-line target) line))
         (rev (and (equal (alist-get 'side target) "LEFT") (alist-get 'base ctx)))
         (text (nitpick-org--file-lines (alist-get 'root target) rev path start line)))
    (if (not text)
        ""
      ;; Attributed so `ox-nitpick' can tell nitpick's record of the lines from
      ;; a code block the reviewer wrote, and post only the latter.
      (format "#+attr_nitpick: :quote t\n#+begin_src %s\n%s#+end_src\n\n"
              (or (nitpick-org--src-lang path) "")
              (if (string-suffix-p "\n" text) text (concat text "\n"))))))

;;;; The capture template

(defun nitpick-org--entry (target ctx)
  "Return the Org entry anchoring a comment on TARGET in CTX.
Ends with `%?', where capture leaves point."
  (let* ((path (alist-get 'path target))
         (line (alist-get 'line target))
         (start (alist-get 'start-line target)))
    (concat
     (format "* %s:%s\n" path (if start (format "%s-%s" start line) line))
     ":PROPERTIES:\n"
     (format ":NITPICK_PATH:       %s\n" path)
     (when start (format ":NITPICK_START_LINE: %s\n" start))
     (format ":NITPICK_LINE:       %s\n" line)
     (format ":NITPICK_SIDE:       %s\n" (alist-get 'side target))
     (format ":NITPICK_COMMIT:     %s\n" (alist-get 'head ctx))
     ":END:\n\n"
     (nitpick-org--quote target ctx)
     "%?")))

(defun nitpick-org-capture-template ()
  "Return the capture template for the lines under review at point.
Called by `org-capture' before the target function, with the original buffer
current and the region still live, so this is where the anchor is worked out.
It is stashed on the capture plist for `nitpick-org-capture-target' to reuse."
  (let* ((bounds (or nitpick-org--bounds
                     (and (use-region-p) (cons (region-beginning) (region-end)))))
         (target (nitpick--comment-target (car-safe bounds) (cdr-safe bounds)))
         (ctx (nitpick-org-pr-context (alist-get 'root target))))
    (org-capture-put :nitpick-target target :nitpick-pr ctx
                     :nitpick-source (current-buffer))
    (nitpick-org--entry target ctx)))

(defun nitpick-org-capture-target ()
  "Visit the review document the capture is filed in and position point.
Called by `org-capture' after `nitpick-org-capture-template', which is what
leaves the context to read.  The preamble is `nitpick-org--finalize''s to
write, not this function's: see there."
  (let* ((ctx (or (org-capture-get :nitpick-pr)
                  (user-error "No pull request: start this capture from nitpick")))
         (file (or (nitpick-org-existing-file ctx) (nitpick-org-file ctx))))
    (make-directory (file-name-directory file) t)
    (set-buffer (org-capture-target-buffer file))
    (unless (derived-mode-p 'org-mode) (org-mode))
    (widen)
    (goto-char (point-max))))

(defun nitpick-org--finalize ()
  "Write the preamble and save, once the comment is really being filed.
`org-capture' saves the target buffer whether the capture was finished or
abandoned, and abandoning only takes back the entry.  Seeding a new document
in the target function would therefore leave a review file behind for every
`C-c C-k'.  This runs on the finishing path alone, so the template asks
`org-capture' not to save and saves here instead."
  (nitpick-org--ensure-preamble (org-capture-get :nitpick-pr))
  (save-buffer))

(defun nitpick-org--release-region ()
  "Drop the selection the comment was drafted on, once the capture is over.
The anchor is in the document by then, so a live region is only the next key's
problem.  Both paths: an abandoned comment leaves no more behind than a filed
one."
  (let ((source (org-capture-get :nitpick-source)))
    (when (buffer-live-p source)
      (with-current-buffer source
        ;; Evil's visual state owns the region while it is on, and
        ;; `deactivate-mark' alone leaves the state behind highlighting it.
        (if (and (fboundp 'evil-visual-state-p) (evil-visual-state-p))
            (evil-exit-visual-state)
          (deactivate-mark))))))

(defun nitpick-org-capture-entry ()
  "Return nitpick's `org-capture-templates' entry."
  (list nitpick-org-capture-key
        nitpick-org-capture-description
        'entry
        '(function nitpick-org-capture-target)
        '(function nitpick-org-capture-template)
        :empty-lines 1
        :no-save t
        :before-finalize #'nitpick-org--finalize
        :after-finalize #'nitpick-org--release-region))

;;;###autoload
(defun nitpick-org-register-capture-template ()
  "Add nitpick's review template to `org-capture-templates'.
Called rather than done on load: a package has no business rewriting the
capture menu of anyone who merely requires it."
  (interactive)
  (let ((entry (nitpick-org-capture-entry)))
    (setq org-capture-templates
          (append (assoc-delete-all (car entry) (copy-sequence org-capture-templates))
                  (list entry)))))

;;;; Commands

;;;###autoload
(defun nitpick-org-comment (&optional beg end)
  "Draft a review comment on BEG..END into this pull request's Org document.
Without a region, the line at point in a file buffer, or the hunk at point in
a magit diff buffer.  The capture menu is skipped; `C-c C-c' files the comment
and `C-c C-k' abandons it, as in any other capture."
  (interactive (if (use-region-p) (list (region-beginning) (region-end)) nil))
  (let ((org-capture-entry (nitpick-org-capture-entry))
        (nitpick-org--bounds (and beg (cons beg end))))
    (org-capture)))

;;;###autoload
(defun nitpick-org-visit ()
  "Open the Org review document for the pull request at point.
Errors when nothing has been drafted for it yet, rather than seeding an empty
document: there is nothing to read in one."
  (interactive)
  (let* ((ctx (nitpick-org-pr-context))
         (file (nitpick-org-existing-file ctx)))
    (unless file
      (user-error "No review drafted for %s#%s yet"
                  (alist-get 'repo ctx) (alist-get 'number ctx)))
    (find-file file)
    ;; Say so here rather than waiting for a submit to refuse: this is the key
    ;; you press to read the review back.
    (when (require 'nitpick-drift nil t) (nitpick-drift-report))))

;;;; Opening the pull request itself

(defun nitpick-org--keyword (keywords name)
  "Return NAME's value among KEYWORDS, or nil when it is absent or empty.
KEYWORDS is what `org-collect-keywords' returns."
  (let ((value (cadr (assoc name keywords))))
    (and value (not (string-empty-p value)) value)))

;;;###autoload
(defun nitpick-org-document-url (&optional buffer)
  "Return the pull request URL BUFFER's review document names, or nil.
Nil in a buffer that is no review document.  `#+NITPICK_URL:' first, and the
host, repository and number when an older document has no such line."
  (with-current-buffer (or buffer (current-buffer))
    (when (derived-mode-p 'org-mode)
      (let* ((keywords (org-collect-keywords
                        '("NITPICK_URL" "NITPICK_HOST" "NITPICK_REPO" "NITPICK_PR")))
             (host (nitpick-org--keyword keywords "NITPICK_HOST"))
             (repo (nitpick-org--keyword keywords "NITPICK_REPO"))
             (number (nitpick-org--keyword keywords "NITPICK_PR")))
        (or (nitpick-org--keyword keywords "NITPICK_URL")
            (when (and host repo number)
              (require 'nitpick-forge)
              (nitpick-forge-pr-url host repo number)))))))

;;;###autoload
(defun nitpick-org-browse ()
  "Open the pull request under review in a browser.
The document's own pull request when that is the current buffer, so a posted
review is one key from the page it landed on.  Anywhere else, the pull request
of the repository at point."
  (interactive)
  (browse-url
   (or (nitpick-org-document-url)
       (nitpick-org--url (nitpick-org-pr-context))
       (user-error "No URL known for this pull request; see `nitpick-forge-pr-url-formats'"))))

(provide 'nitpick-org)
;;; nitpick-org.el ends here
