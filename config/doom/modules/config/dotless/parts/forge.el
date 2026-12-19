;;; parts/forge.el -*- lexical-binding: t; -*-

(after! forge
  ;; store forge database outside of ~/.config/emacs/.local since we re-install emacs often and we loose it
  ;; TODO we could instea dmake the upgrade recipe to temporarily backup ~/.config/emacs/.local/etc/forge/forge-database.sqlite
  (setopt forge-database-file
         (expand-file-name "doom/forge-database.sqlite"
                           (or (getenv "XDG_DATA_HOME") "~/.local/share")))

  ;; Cap the topic sections of the status buffer; forge lists 200 by default.
  (setopt forge-status-buffer-default-topic-filters
          (forge--topics-spec :type 'topic :active t :state 'open
                              :order 'newest :limit 50))

  (defcustom zz-forge-requested-reviews-limit 25
    "How many pull-requests the \"Awaiting my review\" section lists at most.
Open ones are listed first, so a nil value is the only way to see every
merged pull-request that is still unread."
    :type '(choice natnum (const :tag "no limit" nil))
    :group 'forge)

  (defun zz-forge--username (&optional repo)
    "Return my login on REPO's forge, on GitHub when REPO is nil.
`ghub--username' errors when the git variable is unset, and a status
section must not take the whole status buffer down with it."
    (ignore-errors
      (if repo
          (ghub--username repo)
        (ghub--username nil 'github))))

  (defun zz-forge--requested-reviews (repo me)
    "Return pull-requests on REPO awaiting review from ME, open ones first.
The two queries together are the `:active' set: every open pull-request,
plus the merged ones whose review request is still unread.  Querying
them apart is what keeps merged ones from crowding the open ones out of
`zz-forge-requested-reviews-limit'.  Both specs pass `:active' nil, which
is what lets `state' and `status' mean anything at all."
    (let* ((limit zz-forge-requested-reviews-limit)
           (open (forge--list-topics
                  (forge--topics-spec :type 'pullreq :reviewer me :active nil
                                      :state 'open :limit limit)
                  repo))
           (ids (mapcar (lambda (topic) (oref topic id)) open))
           (unread (seq-remove
                    (lambda (topic) (member (oref topic id) ids))
                    (forge--list-topics
                     (forge--topics-spec :type 'pullreq :reviewer me :active nil
                                         :state nil :status 'inbox :limit limit)
                     repo)))
           (topics (append open unread)))
      (if limit (seq-take topics limit) topics)))

  (defun zz-forge-insert-requested-reviews ()
    "Insert a list of pull-requests awaiting my review."
    (when-let* ((_ (forge-db t))
                (repo (forge-get-repository :tracked?))
                (me (zz-forge--username repo))
                (topics (zz-forge--requested-reviews repo me)))
      ;; `forge-insert-pullreqs' would list its own spec's topics; this
      ;; section orders and caps them itself.
      (forge--insert-topics 'pullreqs "Awaiting my review" topics)))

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

  ;; A plain command, not `transient-define-suffix': the menu entry below
  ;; names it anyway, and that macro's argument parser rejected this form on
  ;; some builds, which took every form after it in this block with it.
  (defun zz-forge-list-requested-reviews ()
    "List pull-requests awaiting my review, across all tracked repositories."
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

  ;; Forge ships these two behind `forge-add-default-bindings', which Doom
  ;; turns off under `evil +everywhere': that flag also binds N in
  ;; `magit-mode-map', where evil wants search-previous. Menu rows collide
  ;; with no keymap, so take them back: `f n' and `F n' in a magit buffer.
  (with-demoted-errors "zz-forge: cannot add the pull entries: %S"
    (transient-append-suffix 'magit-fetch "m" '("n" forge-pull))
    (transient-append-suffix 'magit-pull  "m" '("n" forge-pull)))

  ;; Appends into the shared "List" group, so every forge menu carries it.
  ;; Demoted: a menu entry must not abort the rest of this block, which is
  ;; how the status sections above were lost on Emacs builds that choke here.
  (with-demoted-errors "zz-forge: cannot add the review-queue menu entry: %S"
    (transient-append-suffix 'forge-dispatch 'forge-list-topics
      '("l R" "needs my review" zz-forge-list-requested-reviews))))
