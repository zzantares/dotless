;;; parts/forge.el -*- lexical-binding: t; -*-

(after! forge
  ;; store forge database outside of ~/.config/emacs/.local since we re-install emacs often and we loose it
  ;; TODO we could instea dmake the upgrade recipe to temporarily backup ~/.config/emacs/.local/etc/forge/forge-database.sqlite
  (setopt forge-database-file
         (expand-file-name "doom/forge-database.sqlite"
                           (or (getenv "XDG_DATA_HOME") "~/.local/share")))
  (add-to-list 'forge-alist '("gitlab.haskell.org" "gitlab.haskell.org/api/v4" "gitlab.haskell.org" forge-gitlab-repository))

  (defun zz-forge--username (&optional repo)
    "Return my login on REPO's forge, on GitHub when REPO is nil.
`ghub--username' errors when the git variable is unset, and a status
section must not take the whole status buffer down with it."
    (ignore-errors
      (if repo
          (ghub--username repo)
        (ghub--username nil 'github))))

  (defun zz-forge-insert-requested-reviews ()
    "Insert a list of pull-requests awaiting my review."
    (when-let* ((repo (forge-get-repository :tracked?))
                (me (zz-forge--username repo)))
      (forge-insert-pullreqs
       (forge--topics-spec :type 'pullreq :active t :state 'open :reviewer me)
       "Awaiting my review")))

  (magit-add-section-hook 'magit-status-sections-hook
                          #'zz-forge-insert-requested-reviews
                          #'forge-insert-pullreqs)

  (defvar-local zz-forge--pinned-repository nil
    "Id of the repository whose topics sort before all others.")

  (define-advice forge--list-topics
      (:filter-return (topics) zz-forge-pin-repository)
    "Float topics of `zz-forge--pinned-repository' to the front.
A grouped list takes its group order from the topic order, so this is
what puts the repository being worked in first."
    (if-let* ((id zz-forge--pinned-repository))
        (let (pinned others)
          (dolist (topic topics)
            (if (equal (oref topic repository) id)
                (push topic pinned)
              (push topic others)))
          (nconc (nreverse pinned) (nreverse others)))
      topics))

  (transient-define-suffix zz-forge-list-requested-reviews ()
    "List pull-requests awaiting my review, across all tracked repositories."
    :description "needs my review"
    (declare (interactive-only nil))
    (interactive)
    (let* ((repo (forge-get-repository :tracked?))
           (id (and repo (oref repo id))))
      (if-let* ((me (zz-forge--username repo)))
          (progn
            (let ((magit-setup-buffer-hook
                   ;; Runs in the new buffer before its first refresh, so the
                   ;; pin is in place for that render too, and survives `g'.
                   (cons (lambda () (setq zz-forge--pinned-repository id))
                         magit-setup-buffer-hook)))
              ;; A buffer of its own, as the docstring suggests: every later
              ;; list command would otherwise clone this reviewer filter from
              ;; the shared *forge-topics*.
              (cl-letf (((symbol-function 'forge-topics-buffer-name)
                         (lambda (&optional _repo)
                           "*forge-topics: needs my review*")))
                ;; An explicit spec, not PARAMS, which clone the buffer's spec.
                (forge-topics-setup-buffer
                 nil (forge--topics-spec :type 'pullreq :active t :state 'open
                                         :global t :grouped t :reviewer me))))
            (transient-setup 'forge-topics-menu))
        (user-error "Cannot determine my login; set git variable `github.user'"))))

  ;; Appends into the shared "List" group, so every forge menu carries it.
  (transient-append-suffix 'forge-dispatch 'forge-list-topics
    '("l R" "needs my review" zz-forge-list-requested-reviews)))
