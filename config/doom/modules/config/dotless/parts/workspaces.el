;;; parts/workspaces.el -*- lexical-binding: t; -*-

;; A workspace holds no directory of its own, so switching to a blank one
;; leaves you on the previous buffer and `:pwd' still reports the old project.
;; Doom records the root of a workspace it made by project switch; `git wt
;; start' records the worktree the same way. Land in it on the way in.
(after! persp-mode
  (defun zz/workspace-visit-project-h (&rest _)
    "Open the project recorded on the activated workspace.
Does nothing when the workspace has no recorded root, or already shows a
real buffer."
    (let ((root (persp-parameter '+workspace-project))
          ;; persp restores windows with `window-state-put' on the frame's
          ;; root window, which never resyncs `current-buffer' - so that
          ;; buffer, and its `default-directory', still belong to the
          ;; workspace we left. Ask the window instead.
          (buf (window-buffer (selected-window))))
      (when (and root
                 (fboundp 'projectile-switch-project-by-name)
                 (file-directory-p root)
                 ;; Not a directory compare: an empty workspace shows
                 ;; `doom-fallback-buffer', one global buffer whose
                 ;; `default-directory' Doom rewrites on every project switch.
                 (not (doom-real-buffer-p buf)))
        ;; dired, not Doom's own action: that one creates a second workspace
        ;; for the project, and its default prompts - this also runs headless,
        ;; on session restore, where a prompt parks the daemon's main thread.
        (let ((projectile-switch-project-action #'projectile-dired))
          (ignore-errors (projectile-switch-project-by-name root))))))

  (add-hook 'persp-activated-functions #'zz/workspace-visit-project-h))
