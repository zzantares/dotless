;;; parts/forge-worktree.el -*- lexical-binding: t; -*-

(defun zz-register-worktree-project (path)
  "Make PATH a project Emacs can answer questions about.
A review worktree is read, not just diffed: xref and the language server need
it indexed, or a changed function has no callers to find."
  (projectile-add-known-project path)
  ;; Not autoloaded, so only once lsp-mode is up. A second checkout of the
  ;; same PR would otherwise add the folder twice.
  (when (fboundp 'lsp-workspace-folders-add)
    (unless (member (directory-file-name path)
                    (mapcar #'directory-file-name
                            (lsp-session-folders (lsp-session))))
      (lsp-workspace-folders-add path))))

(defun zz-forge-checkout-worktree (orig-fun &rest orig-args)
  "Meant to be used as an advice to `forge-checkout-worktree' in which the
created worktree is registered as a project and switched to after checkout,
and diff-hl is pointed at the PR's base so the worktree files are annotated
with the PR's changes."
  (forge-pull)
  (let ((the-path (car orig-args))
        ;; `forge-read-pullreq' hands over an id, not the object.
        (the-pullreq (forge-get-pullreq (nth 1 orig-args)))
        (+workspaces-switch-project-function #'magit-status))
    (apply orig-fun orig-args)
    (zz-register-worktree-project the-path)
    (projectile-switch-project-by-name the-path)
    (when (fboundp 'nitpick-diff-hl-set-from-pullreq)
      (nitpick-diff-hl-set-from-pullreq the-path the-pullreq))))

(advice-add 'forge-checkout-worktree :around #'zz-forge-checkout-worktree)

;; `nitpick-pr' reaches a worktree without forge, which is the only way a
;; Forgejo PR gets one. Registration only: switching would run
;; `magit-status' over the pane being read, and `nitpick-tree' sets the diff
;; base itself.
(add-hook 'nitpick-pr-checkout-functions #'zz-register-worktree-project)

(defun zz-forge-checkout-worktree-read-directory (pullreq)
  "Read the worktree directory for PULLREQ, defaulting to <number>-<branch>.
Same as Forge's own default, minus its crash when the PR's source branch is
gone: head-ref is then nil (GitHub) or \":branch\" (Gitlab), and Forge feeds
that straight to `string-match-p'. Those PRs default to the number alone."
  (let* ((number (oref pullreq number))
         (branch (forge--pullreq-branch-internal pullreq))
         (default (if (or (null branch)
                          (string-match-p "\\`pr-[0-9]+\\'" branch))
                      (number-to-string number)
                    (format "%s-%s" number (string-replace "/" "-" branch))))
         (path (read-directory-name
                (format "Checkout #%s in new worktree: " number)
                (file-name-directory (directory-file-name default-directory))
                nil nil default)))
    (when (equal path "")
      (user-error "The empty string isn't a valid path"))
    path))

(after! forge
  (setopt forge-checkout-worktree-read-directory-function
          #'zz-forge-checkout-worktree-read-directory))

(defun zz-projectile-invalidate-cache (&rest _args)
  "We want to invalidate projectile cache after checking out a branch since
files might be at different locations."
  ;; We ignore the args to `magit-checkout' (the adviced function).
  (projectile-invalidate-cache nil))

(advice-add 'magit-checkout :after #'zz-projectile-invalidate-cache)
(advice-add 'magit-branch-and-checkout :after #'zz-projectile-invalidate-cache)

(defun zz-forge--pullreq-at-point ()
  "Return the pull-request at point, with the repository it belongs to.
Works in the status buffer's PR sections and in any topic list, the review
queue included, where each row carries its own repository."
  (let* ((pullreq (forge-current-pullreq t))
         (repo (forge-get-repository pullreq)))
    (list pullreq repo)))

(defun zz-forge-review-this-pullreq ()
  "Check out the pull-request at point in a sibling worktree, and read it there.
What `forge-checkout-worktree' does, for the PR the point is on and in its
own repository: the review queue lists several, and its `default-directory'
is \"/\", where git refuses to add a worktree."
  (interactive)
  (pcase-let* ((`(,pullreq ,repo) (zz-forge--pullreq-at-point))
               (worktree (or (forge-get-worktree repo)
                             (user-error "No clone of %s is known to Forge"
                                         (oref repo slug))))
               (default-directory worktree))
    (forge-checkout-worktree
     (funcall forge-checkout-worktree-read-directory-function pullreq)
     (oref pullreq id))))

(defun zz-forge-nitpick-this-pullreq ()
  "Read the pull-request at point in the `nitpick-tree' pane, unchecked out.
`nitpick-pr' reads the diff with `gh', so this is GitHub only; elsewhere
check the pull-request out instead."
  (interactive)
  (pcase-let ((`(,pullreq ,repo) (zz-forge--pullreq-at-point)))
    (unless (forge-github-repository-p repo)
      (user-error "%s is not on GitHub; check the pull-request out instead"
                  (oref repo slug)))
    (nitpick-pr (format "%s#%s" (oref repo slug) (oref pullreq number)))))

;; The two review keys for the pull-request at point, added to nitpick's own
;; prefix map so they reach `SPC g V' and `C-c v' alike - `SPC g w' asks which
;; pull-request, these never do. A (LABEL . COMMAND) cons is what which-key
;; reads the description from, and `lookup-key' still answers the command.
;; Here rather than in `parts/nitpick.el' because this file defines them.
(when (boundp 'nitpick-prefix-map)
  (define-key nitpick-prefix-map "w"
              (cons "PR at point to a worktree" #'zz-forge-review-this-pullreq))
  (define-key nitpick-prefix-map "P"
              (cons "PR at point, no checkout" #'zz-forge-nitpick-this-pullreq)))
