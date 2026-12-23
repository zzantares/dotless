;;; nitpick-tree.el --- A review as a diffwalk tree -*- lexical-binding: t; -*-

;; Author: dotless
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (magit "4.0") (treemacs "3.0"))
;; Keywords: vc, tools
;; URL: https://git.gutimore.net/gutimore/dotless

;;; Commentary:

;; A review, drawn as the tree `diffwalk' draws beside any diff: only the files
;; that differ from the revision under review, nested by directory with each
;; one's status and line counts, and the diff of the whole range beside them.
;; The pane, the folding, the following, the narrowing, the width and every key
;; in both halves are diffwalk's, and so is the window pair itself.
;;
;; What is here is the review around that tree, and nothing else:
;;
;; - which revision, resolved the way `nitpick-diff-hl-set-base' resolves it,
;;   so the pane lists exactly the files diff-hl is painting;
;; - the whole-line painting, turned on while a review is up;
;; - which version of a file `o' and `O' open: the worktree for one the review
;;   changed or added, the base's blob for one it deleted, and for a pull
;;   request that is not checked out, a checkout first;
;; - leaving the screen, which is what opening a file ends in.  The pane and
;;   its diff give the frame to the file, and `nitpick-tree' puts them back on
;;   the line the point was left on.
;;
;; `nitpick-tree' is the command, and also the one that puts a review back.
;; `nitpick-tree-range' drives it from two revisions, for reading work that is
;; not yours without moving your own worktree.  `nitpick-pr' and
;; `nitpick-patch' drive it from a patch, which has no worktree at all.
;;
;; A review is a `diffwalk-source' plus what the forge knows about it.  The
;; source answers for the files, the diff and the two sides; the pane reads it
;; and never names the kind of place the review came from.

;;; Code:

(require 'nitpick)
(require 'cl-lib)
(require 'diffwalk)
(require 'diffwalk-core)
(require 'seq)

(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function magit-read-branch-or-commit "magit-git" (prompt &optional secondary-default exclude))
(declare-function magit-find-file-noselect "magit-files" (rev file &optional no-restore-position volatile))
(declare-function magit-diff-range "magit-diff" (rev-or-range &optional args files))
(declare-function magit-diff-read-range-or-commit "magit-diff" (prompt &optional secondary-default mbase))
(declare-function magit-split-range "magit-git" (range &optional abbrev))
(declare-function magit-diff-arguments "magit-diff" (&optional mode))
(declare-function diff-hl-update "diff-hl" ())
(declare-function diff-hl-next-hunk "diff-hl" (&optional backward))
(declare-function diff-hl-mode "diff-hl" (&optional arg))

(defvar diff-hl-mode)
(defvar diff-hl-update-async)
(defvar magit-display-buffer-function)
(defvar magit-display-buffer-noselect)

;;;; Options

(defgroup nitpick-tree nil
  "A pull request review, drawn as a tree of the files it changed."
  :group 'nitpick
  :prefix "nitpick-tree-")

(defcustom nitpick-tree-show-untracked t
  "Whether the pane lists files git has no version of at all.
A file a review forgot to add is in no range diff, and it is the one most
worth noticing; `diffwalk' previews it as the lines it would add."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-narrow t
  "Whether the diff is narrowed to the file at point, as opposed to scrolled.
A review reads one file at a time, which is what separates it from
`diffwalk' on a buffer it borrowed - `N' gives the whole range back."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-full-frame t
  "Whether opening a review clears the frame down to the pane and its diff.
A layout of four other windows has nowhere to put the diff a review is read
in.  The layout is not given back on closing: see `diffwalk-take-frame'."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-collapse-dirs t
  "Whether a directory holding one directory is drawn as one line.
See `diffwalk-collapse-dirs', which this is the review's answer for."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-set-base t
  "Whether opening a review points diff-hl at the revision it is of.
So that the files opened from the pane paint the same changes the pane lists.
A base already picked for the worktree is left alone either way."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-paint-lines t
  "Whether a review turns `nitpick-diff-hl-line-mode' on while it is up.
Whole lines rather than fringe marks alone, which is how a file opened from
the pane shows what the review changed."
  :type 'boolean
  :group 'nitpick-tree)

(defcustom nitpick-tree-visit-jumps-to-hunk t
  "Whether opening a file puts the point on its first change."
  :type 'boolean
  :group 'nitpick-tree)

;;;; What a review is
;;
;; A `diffwalk-source' with the two answers a review has and a plain diff does
;; not.  On the source rather than in a local of the pane, because every render
;; restarts `treemacs-mode', which wipes locals - and because `r' is
;; `diffwalk-refresh', which re-reads the pane without passing through this
;; file at all.  diffwalk hands the same source back on every render, so this
;; is what survives one.

(cl-defstruct (nitpick-tree-review
               (:include diffwalk-source)
               (:constructor nitpick-tree--review-create)
               (:copier nil))
  "One pull request review: a `diffwalk-source' the pane can read.

REVISION is what was picked to review against, as picked - the source's label
is the same string, and this is the one handed back to re-open the review.
PATCH is the plist a review with no worktree behind it was read from, or nil
when git is its source."
  revision patch)

(defun nitpick-tree--review (&optional pane)
  "Return the review PANE was drawn from, or nil if it is no review.
PANE defaults to the current buffer, which is where `:visit' is called."
  (let ((source (diffwalk-pane-source (or pane (current-buffer)))))
    (and (nitpick-tree-review-p source) source)))

(defun nitpick-tree--panes ()
  "Return every live pane holding a review, most recently used first.
Asked of the buffers rather than of a list kept here: a review lives on the
source the pane holds, so there is no second place for one to go stale in."
  (seq-filter (lambda (buffer)
                (and (diffwalk-pane-p buffer) (nitpick-tree--review buffer)))
              (buffer-list)))

(defun nitpick-tree--pane (&optional root)
  "Return the review pane for ROOT, or any of them when ROOT is nil.
On screen first: the key is asking about the frame it was pressed on, and a
pane buried yesterday is not what is in the way there."
  (let ((panes (if root
                   (seq-filter
                    (lambda (pane)
                      (file-equal-p (diffwalk-source-root
                                     (nitpick-tree--review pane))
                                    root))
                    (nitpick-tree--panes))
                 (nitpick-tree--panes))))
    (or (seq-find #'get-buffer-window panes) (car panes))))

(defun nitpick-tree--window (&optional root)
  "Return the window showing ROOT's review pane on this frame, or nil."
  (let ((pane (nitpick-tree--pane root)))
    (and pane (get-buffer-window pane))))

;;;; Painting the lines the review changed

(defvar nitpick-tree--painted nil
  "Whether a review is what turned `nitpick-diff-hl-line-mode' on.
Closing undoes its own painting and nothing else: a mode turned on with the
command for it is the user's, and stays on.")

(defun nitpick-tree--diff-hl-available-p ()
  "Whether diff-hl is there to be driven, loading it if it is not loaded yet."
  (or (featurep 'diff-hl) (require 'diff-hl nil t)))

(defun nitpick-tree--paint ()
  "Turn on whole-line painting, unless it is on or unwanted.
Nothing happens without diff-hl: the mode reads its highlight slots as it
starts, so it cannot run before diff-hl has defined them."
  (when (and nitpick-tree-paint-lines
             (not (bound-and-true-p nitpick-diff-hl-line-mode))
             (nitpick-tree--diff-hl-available-p))
    (nitpick-diff-hl-line-mode 1)
    (setq nitpick-tree--painted t)))

(defun nitpick-tree--unpaint (&optional except)
  "Turn whole-line painting back off, if a review is what turned it on.
Not while another review is still on screen: the painting is global, and the
one left up is still asking for it.  EXCEPT is the pane being closed, whose
window has not gone yet - `diffwalk-close' runs its hook first."
  (when (and nitpick-tree--painted
             (not (seq-find (lambda (pane)
                              (and (not (eq pane except))
                                   (get-buffer-window pane)))
                            (nitpick-tree--panes))))
    (setq nitpick-tree--painted nil)
    (when (fboundp 'nitpick-diff-hl-line-mode)
      (nitpick-diff-hl-line-mode -1))))

(defun nitpick-tree--paint-buffer ()
  "Turn on `diff-hl-mode' in the current buffer if it is off.
Buffer-local, so a file opened from the pane shows its changes without
diff-hl being turned on everywhere on the pane\='s behalf."
  (when (and nitpick-tree-paint-lines
             (not (bound-and-true-p diff-hl-mode))
             (buffer-file-name)
             (fboundp 'diff-hl-mode))
    (diff-hl-mode 1)))

(defun nitpick-tree--show-hunk ()
  "Move point to the first change in the current buffer, if it has one.
diff-hl's own update is asked for synchronously first: a file opened a moment
ago has no overlays yet, and the asynchronous update would land after the
jump."
  (when (and nitpick-tree-visit-jumps-to-hunk (bound-and-true-p diff-hl-mode))
    (let ((diff-hl-update-async nil))
      (diff-hl-update))
    (goto-char (point-min))
    (ignore-errors (diff-hl-next-hunk))))

;;;; The source a review is read from

(defun nitpick-tree--buffer-name (source)
  "Return the pane buffer name for SOURCE.
Named after what is being reviewed, so two reviews are two panes."
  (format "*nitpick: %s*" (diffwalk-source-label source)))

(defun nitpick-tree--revision-source (root revision)
  "Return the review comparing REVISION with ROOT's worktree.

The diff is of the base REVISION resolves to, so the pane and diff-hl always
agree on what is being compared - trailing `...' included.  Labelled by the
revision as picked rather than by that base, which is a sha no one asked for,
and carrying both sides so `o' and `O' need not work them out again."
  (let ((base (or (let ((default-directory root))
                    (nitpick--base-revision revision))
                  (user-error "Cannot work out a merge base for %s" revision))))
    (nitpick-tree--review-create
     :label revision
     :root root
     :own t
     :sides (cons base "{worktree}")
     :visit #'nitpick-tree--visit
     :revision revision
     :entries (lambda ()
                (diffwalk-changes root base nitpick-tree-show-untracked))
     :diff (lambda () (diffwalk-revision-diff root base)))))

(defun nitpick-tree--patch-source (root patch)
  "Return the review reading PATCH, folded under ROOT.
PATCH is what `nitpick-pr' and `nitpick-patch' build: a plist whose `:diff'
washes it into a magit buffer and whose `:sides' says which revisions, if
any, hold the files it names.  The file list is read back out of that buffer,
which is the only reading a patch allows."
  (let (source)
    (setq source
          (nitpick-tree--review-create
           :label (plist-get patch :label)
           :root root
           :sides (plist-get patch :sides)
           :own t
           :visit #'nitpick-tree--visit
           :patch patch
           :diff (lambda () (funcall (plist-get patch :diff)))
           :entries (lambda ()
                      (diffwalk-diff-changes
                       (diffwalk-source-diff-buffer source)))))
    source))

(defun nitpick-tree--range-source (root range sides)
  "Return the patch plist driving the diff of RANGE in ROOT.
SIDES is the (OLD . NEW) revisions it compares, as `magit-split-range'
resolves them - a three-dot range names its merge base.  No `:check-out':
git holds both sides already, so `o' opens them as blobs."
  (list :label range
        :sides sides
        :diff (lambda ()
                (let ((default-directory root)
                      (magit-display-buffer-function #'diffwalk-no-window)
                      (magit-display-buffer-noselect t))
                  (or (magit-diff-range range (car (magit-diff-arguments)) nil)
                      (error "Magit returned no diff buffer for %s" range))))))

;;;; Which version of a file a key opens

(defun nitpick-tree--node-target (node side)
  "Return (REV FILE) naming the version SIDE holds of NODE's file.
A rename is asked for by the name the side itself used.  Both revisions come
off the source, which settled them when the review was read: for the ordinary
review they are the base and the worktree, and for a range the two endpoints,
neither of them checked out."
  (let ((sides (diffwalk-source-sides (diffwalk-pane-source))))
    (pcase side
      ('old (list (car sides)
                  (or (plist-get node :from) (plist-get node :file))))
      (_ (list (cdr sides) (plist-get node :file))))))

(defun nitpick-tree--node-line (node side)
  "Return the line NODE's first change starts at on SIDE, or nil.

Asked of the diff the pane already holds, so opening a revision runs no
second `git diff' - and asked through `nitpick--visit-line', so the pane
lands where `nitpick-visit-other' lands from that file's heading: on the
change itself rather than on the first line of context above it."
  (and-let* ((diff (diffwalk-pane-diff-buffer))
             (root (diffwalk-source-root (diffwalk-pane-source)))
             (section (car (diffwalk-node-sections
                            (diffwalk-file-sections diff) node root))))
    (with-current-buffer diff
      (save-excursion
        ;; Widened: the diff is narrowed to the node the point is on, and the
        ;; file being opened need not be that one.
        (save-restriction
          (widen)
          (goto-char (nitpick--oref section 'start))
          (nitpick--visit-line side))))))

(defun nitpick-tree--visit-node (node side)
  "Open NODE's file as SIDE holds it, and select the window it lands in.
A side the file has no version in opens the side it has, and says so - the
pane's half of the rule `nitpick-visit' follows in a diff."
  (let* ((root (diffwalk-source-root (diffwalk-pane-source)))
         (default-directory root)
         (asked side)
         (note nil))
    (pcase-let ((`(,rev ,file) (nitpick-tree--node-target node side)))
      (unless (nitpick--visit-exists-p rev file)
        (setq side (nitpick--visit-complement side))
        (pcase-setq `(,rev ,file) (nitpick-tree--node-target node side))
        (unless (nitpick--visit-exists-p rev file)
          (user-error "No version of %s to open" (plist-get node :file)))
        (setq note (nitpick--visit-note asked side rev)))
      ;; Worked out while the pane is still the current buffer, and once the
      ;; side is settled: the root and the diff are read off the pane.
      (let* ((line (nitpick-tree--node-line node side))
             (worktree (equal rev "{worktree}"))
             (buffer (if worktree
                         (find-file-noselect (expand-file-name file root))
                       (magit-find-file-noselect rev file))))
        (diffwalk-visit-buffer buffer)
        (if worktree
            (progn (nitpick-tree--paint-buffer)
                   (nitpick-tree--show-hunk))
          (when (and line nitpick-tree-visit-jumps-to-hunk)
            (goto-char (point-min))
            (forward-line (1- line))))
        (when note
          (message "%s: %s" file note))
        (nitpick-tree--suspend)
        buffer))))

(defun nitpick-tree--checks-out-p ()
  "Whether this review has to be checked out before a file can be opened.
A patch holds no files.  Two revisions hold both sides already, so those are
opened as blobs instead."
  (let ((review (nitpick-tree--review)))
    (and (nitpick-tree-review-patch review)
         (not (diffwalk-source-sides review)))))

(defun nitpick-tree--check-out (node)
  "Have the patch checked out, and open NODE's file once it is.
A review read from a patch has no files to open; `:check-out' is what fetches
them, and it runs asynchronously, so the pane stays usable until it lands.
The file goes with the callback: what is being waited for is worth saying
while the waiting happens."
  (let ((patch (nitpick-tree-review-patch (nitpick-tree--review)))
        (file (or (and node (plist-get node :file))
                  (user-error "No file here"))))
    (funcall (or (plist-get patch :check-out)
                 (user-error "This patch cannot be checked out"))
             file
             (lambda (root) (nitpick-tree--adopt root file)))))

(defun nitpick-tree--visit (node side &optional arg)
  "Open NODE's file as SIDE holds it, checking the patch out first if need be.
The source's `:visit', which is how `o' and `O' in the pane reach this file.
With a prefix ARG the version is picked by name instead."
  (cond ((nitpick-tree--checks-out-p) (nitpick-tree--check-out node))
        (arg (nitpick-tree-visit-pick))
        (t (nitpick-tree--visit-node node side))))

(defun nitpick-tree-visit-pick ()
  "Open the file on the current line as a version picked by name.
Nothing to pick from a patch: both sides arrive with the checkout, so that is
what this asks for there."
  (interactive)
  (let ((node (or (diffwalk-node-at-point) (user-error "No file here"))))
    (if (nitpick-tree--checks-out-p)
        (nitpick-tree--check-out node)
      (let* ((default-directory (diffwalk-source-root (diffwalk-pane-source)))
             (sides (diffwalk-source-sides (diffwalk-pane-source)))
             (candidates
              (seq-filter
               (lambda (candidate)
                 (pcase-let ((`(,rev ,file) (nitpick-tree--node-target
                                             node (cdr candidate))))
                   (nitpick--visit-exists-p rev file)))
               (list (cons (or (cdr sides) "worktree") 'new)
                     (cons (or (car sides) "base") 'old))))
             (label (completing-read "Open this file as: " candidates nil t)))
        (nitpick-tree--visit-node node (cdr (assoc label candidates)))))))

;;;; Leaving the screen

(defun nitpick-tree--suspend ()
  "Take every review off screen, keeping everything it holds.
Where opening a file ends: the file is what the frame is for from here, so
the pane and its diff leave it rather than framing a review that is over.
Nothing is closed - `nitpick-tree' puts the pane back on the line the point
was on, with the diff beside it - and the painting stays on, since the file
this ends on is one the review changed."
  (dolist (pane (nitpick-tree--panes))
    ;; Windows holding anything else stay: diffwalk deletes the windows of the
    ;; pair's own buffers, and the file just opened took its window over.
    (diffwalk-undisplay pane 'diff-too)
    ;; Buried, not killed: `C-x b' is for the files being worked on, and the
    ;; review comes back with the key that opened it.
    (dolist (buffer (cons pane (diffwalk-pane-buffers pane)))
      (bury-buffer buffer))))

(defun nitpick-tree--visit-leaves (fn &rest args)
  "Call FN with ARGS, and leave the review if it was its diff asking.
`:around' the diff's own visit command, which knows nothing of the pane:
`RET' there opens a file, and a file is where the review ends - the same
thing `o' in the pane does.  Any other diff in Emacs is untouched."
  (let ((leave (and (bound-and-true-p diffwalk-diff-mode)
                    (let ((pane (diffwalk-pane-of (current-buffer))))
                      (and pane (nitpick-tree--review pane)
                           (get-buffer-window pane))))))
    (prog1 (apply fn args)
      (when leave
        (nitpick-tree--suspend)))))

(advice-add 'nitpick--visit-side :around #'nitpick-tree--visit-leaves)

(defun nitpick-tree--suspended (&optional root)
  "Return the `nitpick-tree' arguments of the review left off screen, or nil.
A pane alive with no window is a review put aside - by `o', which opens a
file, or by `q', which buries it.  What it holds is the review to put back:
the same root, revision and patch it was read with, rather than a review
re-derived from whatever buffer the point wandered into.

Its own repository only, which is what ROOT names.  Elsewhere the key is for
a review of the repository you are in, and a buried pane from yesterday is
not it; outside a repository there is nothing else it could mean, so the
review comes back."
  (let* ((pane (seq-find
                (lambda (pane)
                  (and (not (get-buffer-window pane))
                       (or (null root)
                           (file-equal-p (diffwalk-source-root
                                          (nitpick-tree--review pane))
                                         root))))
                (nitpick-tree--panes)))
         (review (and pane (nitpick-tree--review pane))))
    (and review
         (list (diffwalk-source-root review)
               (nitpick-tree-review-revision review)
               (nitpick-tree-review-patch review)))))

;;;; Opening, refreshing and closing

(defun nitpick-tree--open (root revision &optional patch)
  "Render ROOT's differences from REVISION as a diffwalk tree, and select it.
From PATCH instead, when there is one.  The pane, the window pair and every
key in it are diffwalk's; what is settled here is the source it reads, the
base diff-hl is pointed at, and the painting."
  (nitpick-tree--paint)
  ;; Before the source is built: this also caches the revision, which is what
  ;; stops a second opening from setting it again over an answer since given.
  (when (and (not patch)
             nitpick-tree-set-base
             (not (alist-get (nitpick-diff-hl--root root) nitpick-diff-hl--bases
                             nil nil #'string-equal)))
    (nitpick-diff-hl-set-base root revision))
  (let* ((source (if patch
                     (nitpick-tree--patch-source root patch)
                   (nitpick-tree--revision-source root revision)))
         (diff (diffwalk-source-diff-buffer source))
         (diffwalk-narrow nitpick-tree-narrow)
         (diffwalk-collapse-dirs nitpick-tree-collapse-dirs)
         (diffwalk-take-frame nitpick-tree-full-frame)
         (diffwalk-buffer-name-function #'nitpick-tree--buffer-name)
         (pane (diffwalk-open source diff)))
    (when (called-interactively-p 'interactive)
      (message "%s" (diffwalk-source-label source)))
    pane))

(defun nitpick-tree--adopt (root file)
  "Re-read the review from git in ROOT, and open FILE from it.
Where a patch's `:check-out' lands: the worktree it made is a checkout like
any other, so the review it gets is the git one - real files on both sides,
diff-hl painting them, `nitpick-comment' able to anchor a thread - and the
file the hand-off started from is the one it ends on."
  (let ((revision (let ((default-directory root))
                    (or (nitpick-diff-hl--suggested-base root)
                        (user-error "Cannot work out what to diff %s against"
                                    root)))))
    (let ((pane (nitpick-tree--open root revision)))
      (when (buffer-live-p pane)
        (with-current-buffer pane
          (if (diffwalk-goto-file file)
              (diffwalk-visit)
            (message "%s is not in the diff of %s" file revision)))))))

;;;###autoload
(defun nitpick-tree (root revision &optional patch)
  "Review what REVISION and ROOT's worktree differ by, file by file.

The tree `diffwalk' draws beside a diff, over the files of this review: only
those files, nested by directory with each one's status marker and line
counts - which is what separates it from a file tree with git colours on it -
and the diff of the whole range beside it.  Moving in the pane narrows the
diff to the file at point, or to the subtree of the directory at point, so
the review reads by walking the pane; `N' gives the whole range back.

RET hands the point to the diff, where magit's keys read it and
`nitpick-comment' comments on it, and `j' hands it back.  `o' opens the real
file, where diff-hl is painting the same revision's changes, and `O' the
other version - and the review ends there: the pane and the diff leave the
frame to the file.  `d' reveals a diff that `f' stopped following, and `q'
closes the review.

REVISION defaults to the one this worktree last picked - through
`nitpick-diff-hl-set-base', or the PR a worktree was checked out for - and
failing that to the nearest ancestor branch, worked out from the commit
graph.  A prefix argument asks for another, and is also how the pane is
pointed somewhere new.

Unless `nitpick-tree-set-base' says otherwise, a worktree with no base yet
gets pointed at REVISION, so the files opened from the pane paint the same
changes the pane lists.  A base already picked is left alone.  And unless
`nitpick-tree-paint-lines' says otherwise, those changes are painted as whole
lines rather than fringe marks alone.

PATCH is for a review with no worktree behind it - what `nitpick-pr' opens a
pull request with, and what `nitpick-tree-range' opens two revisions with -
and replaces REVISION as the source of both the file list and the diff.

Called with the pane already open it closes it again, undoing the painting it
turned on.  Called with one a file was opened from, it puts that same review
back - same tree, same line, same diff beside it.  A prefix argument always
opens a new one, so it is also how an open pane is pointed somewhere new.
`r' in the pane re-reads the diff, as does committing, staging or
unstaging."
  (interactive
   (let ((here (and (fboundp 'magit-toplevel) (ignore-errors (magit-toplevel)))))
     (cond
      ;; Closing works nothing out: there is no revision to suggest and
      ;; nothing to ask the forge for.  A prefix argument always means open.
      ((and (null current-prefix-arg) (nitpick-tree--window here))
       (list nil nil))
      ((and (null current-prefix-arg) (nitpick-tree--suspended here)))
      (t
       (let ((root (or here (user-error "Not inside a git repository"))))
         (list root
               (let ((default-directory root)
                     (suggested (nitpick-diff-hl--suggested-base root)))
                 (if (or current-prefix-arg (not suggested))
                     (magit-read-branch-or-commit "Tree of changes vs" suggested)
                   suggested))))))))
  (if (and (null root) (null revision) (null patch))
      (nitpick-tree-close)
    (nitpick-tree--open root revision patch)))

;;;###autoload
(defun nitpick-tree-range (root range)
  "Review the two revisions RANGE names in ROOT, neither one checked out.

For reading work that is not yours: a colleague's branch against the base
they ask you to compare it with, while your own worktree stays where it is.
`A..B' compares the two endpoints and `A...B' compares B against the merge
base, the way git reads them.  A bare revision is the ordinary review of the
worktree against it, so that is what it opens.

The pane, the tree, the narrowing and the diff keys are the ones
`nitpick-tree' gives.  What a range cannot give is the worktree: `o' opens
each side as the read-only blob git holds, so there is no editing, no LSP and
no diff-hl painting of what is on screen.  `nitpick-comment' needs a pull
request, which a range is not - `nitpick-pr' is the command for one of those."
  (interactive
   (let ((root (or (magit-toplevel) (user-error "Not inside a git repository"))))
     (list root
           (let ((default-directory root))
             (magit-diff-read-range-or-commit "Tree of changes for range")))))
  (let ((sides (let ((default-directory root)) (magit-split-range range))))
    (if sides
        (nitpick-tree root nil (nitpick-tree--range-source root range sides))
      ;; Not a range: the worktree is one of the two sides after all.
      (nitpick-tree root range))))

(defun nitpick-tree-refresh ()
  "Re-read every review that is on screen from what git says now.
On screen, not merely alive: re-reading displays the pane, and a commit is no
reason to re-open a review that was closed."
  (interactive)
  (dolist (pane (nitpick-tree--panes))
    (when (get-buffer-window pane t)
      (save-selected-window
        (with-current-buffer pane
          (let ((diffwalk-buffer-name-function #'nitpick-tree--buffer-name))
            (diffwalk-refresh)))))))

;; A review is a snapshot of a diff, so it goes stale exactly when the diff
;; does.  Same events treemacs-magit watches for the same reason: git's own
;; index gives no notification.
(dolist (hook '(magit-post-commit-hook
                git-commit-post-finish-hook
                magit-post-stage-hook
                magit-post-unstage-hook))
  (add-hook hook #'nitpick-tree-refresh))

(defun nitpick-tree--closed ()
  "Stop painting as the last review on screen is closed.
On `diffwalk-close-hook', so `q' in the pane is diffwalk's own key and the
review still ends when it is pressed.  A base set along the way stays - that
is the revision being reviewed rather than a way of drawing it, and
`nitpick-diff-hl-set-base' is what changes it."
  (when (nitpick-tree--review)
    (nitpick-tree--unpaint (current-buffer))))

(add-hook 'diffwalk-close-hook #'nitpick-tree--closed)

(defun nitpick-tree-close ()
  "Bury the review, undo its painting and give the windows back.
What `nitpick-tree' does when the review it would open is already up; `q' in
either half is `diffwalk-close', which ends in the same place.

Buried rather than killed, the way magit buries its own buffers, so
`nitpick-tree' opens this same review again on the line it was left on.  A
prefix argument is how to ask for a new one, and another repository gets its
own review rather than this one back."
  (interactive)
  (let ((pane (or (and (nitpick-tree--review) (current-buffer))
                  (diffwalk-pane-of (current-buffer))
                  (nitpick-tree--pane)
                  (user-error "No review here"))))
    (diffwalk-close pane)))

(provide 'nitpick-tree)

;;; nitpick-tree.el ends here
