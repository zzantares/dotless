;;; diffwalk-core.el --- The files a diff touches, as data -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Julio Cesar

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; What a tree of changed files is built out of, with no pane, no window and no
;; review around it: git's own output parsed, a washed magit diff read back,
;; and the paths folded into nodes carrying their subtree's counts.
;;
;; Two sources answer the same shape.  `diffwalk-changes' asks git what a
;; revision and a worktree differ by.  `diffwalk-diff-changes' reads it back out
;; of a magit diff buffer, which is the only source a patch has.  Either way a
;; file is a plist of `:file', `:status', `:added', `:deleted', `:binary' and
;; `:from', and `diffwalk-build' folds a list of those into a tree.
;;
;; A `diffwalk-source' is one place a diff comes from, holding the answers a
;; caller needs about it: its files, its magit buffer, what to call it, and
;; whether the buffer is its own.  A caller that holds a source never names the
;; kind of place the diff came from.
;;
;; magit is the one dependency, and it is not in scope at build time: the user's
;; own Emacs installs it, and a second copy would shadow that one.

;;; Code:

(require 'cl-lib)
(require 'eieio)
(require 'seq)
(require 'subr-x)

(declare-function magit-git-insert "magit-git" (&rest args))
(declare-function magit-toplevel "magit-git" (&optional directory))
(declare-function magit-diff-range "magit-diff" (rev-or-range &optional args files))
(declare-function magit-diff-arguments "magit-diff" (&optional mode))
(defvar magit-root-section)
(defvar magit-display-buffer-function)
(defvar magit-display-buffer-noselect)

;;;; Options

(defgroup diffwalk nil
  "The files a diff touches, as data."
  :group 'tools
  :prefix "diffwalk-")

(defcustom diffwalk-collapse-dirs t
  "Whether a chain of single-child directories is drawn as one node.
Nil draws `nix', `pkgs' and `emacs' as three, the way a file tree does."
  :type 'boolean
  :group 'diffwalk)

(defcustom diffwalk-sort '(churn files-first name)
  "The criteria a node's siblings are ordered by, most significant first.
Each is a key of `diffwalk-sort-criteria', and the one after it decides what
the one before left tied.  Nil leaves every level in the order the diff
wrote it."
  :type '(repeat symbol)
  :group 'diffwalk)

(defcustom diffwalk-sort-criteria
  '((churn . diffwalk-sort-by-churn)
    (files-first . diffwalk-sort-files-first)
    (name . diffwalk-sort-by-name)
    (binary-last . diffwalk-sort-binary-last))
  "What each key of `diffwalk-sort' orders by.
A comparator is called with two nodes and returns a negative number to put
the first above the second, a positive number to put it below, and zero to
leave them to the next criterion.  Add to this to order by anything a node
carries."
  :type '(alist :key-type symbol :value-type function)
  :group 'diffwalk)

;;;; Utilities

(defun diffwalk--oref (object slot)
  "Return SLOT of OBJECT.
Through `eieio-oref' with the slot in a variable: a literal makes the
byte-compiler check it against magit classes it cannot see at build time."
  (eieio-oref object slot))

(defun diffwalk-git-output (&rest args)
  "Return the output of git ARGS as a string.
Every caller passes `-z', so paths arrive raw: git quotes a path with odd
characters in it in every other format, and the quoting is not undone here."
  (with-temp-buffer
    (apply #'magit-git-insert args)
    (buffer-substring-no-properties (point-min) (point-max))))

;;;; Reading the diff out of git

(defun diffwalk-parse-name-status (out)
  "Parse OUT, the `-z' output of `git diff --name-status'.
Return an alist of (PATH . STATUS), STATUS as git spells it - a letter, or a
letter and a similarity index for a rename.  A rename names two paths, old
then new; the new one is where the file is now, so that is the one kept, with
the old one recorded next to it: (PATH STATUS . OLD-PATH)."
  (let ((fields (split-string out "\0" t))
        acc)
    (while (cdr fields)
      (let* ((status (pop fields))
             (renamed (memq (aref status 0) '(?R ?C)))
             (old (and renamed (pop fields)))
             (path (pop fields)))
        (push (if old (list path status old) (list path status)) acc)))
    (nreverse acc)))

(defconst diffwalk--numstat-re
  "\\`\\([0-9]+\\|-\\)\t\\([0-9]+\\|-\\)\t\\(.*\\)\\'"
  "What one `git diff --numstat -z' record looks like.
The counts are `-' for a binary file.  The path is empty when the record is a
rename, whose two paths follow as their own fields.")

(defun diffwalk-parse-numstat (out)
  "Parse OUT, the `-z' output of `git diff --numstat'.
Return an alist of (PATH ADDED . DELETED), the counts nil for a binary file.

Unlike `--name-status', a record here is not NUL-terminated field by field:
the counts and the path share one field, except for a rename, which ends the
field after the counts and follows it with the old and new paths.  Which is
why the split must keep empty fields - that empty path is the only thing
marking a rename."
  (let ((fields (split-string out "\0"))
        acc)
    (while fields
      (let ((field (pop fields)))
        (when (string-match diffwalk--numstat-re field)
          (let ((added (match-string 1 field))
                (deleted (match-string 2 field))
                (path (match-string 3 field)))
            (when (equal path "")
              (pop fields)                ; the old path
              (setq path (or (pop fields) "")))
            (unless (equal path "")
              (push (list path
                          (and (not (equal added "-")) (string-to-number added))
                          (and (not (equal deleted "-")) (string-to-number deleted)))
                    acc))))))
    (nreverse acc)))

(defun diffwalk--untracked ()
  "Return the untracked files in `default-directory''s repository."
  (split-string (diffwalk-git-output
                 "ls-files" "--others" "--exclude-standard" "-z")
                "\0" t))

(defconst diffwalk--binary-head 8000
  "Bytes of a file read to decide whether it is binary.
What git reads for the same decision.")

(defun diffwalk--binary-p (file)
  "Non-nil when FILE has a NUL byte in its head, which is git's rule too."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil 0 diffwalk--binary-head)
    (and (search-forward "\0" nil t) t)))

(defun diffwalk--line-count (file)
  "Return the number of lines in FILE, an unterminated last line counted.
Which is how git counts the lines a new file adds."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (count-lines (point-min) (point-max))))

(defun diffwalk-untracked-entry (path)
  "Return the file plist for untracked PATH, relative to `default-directory'.
Every line of it is an added line, and it is counted here: the file is in no
diff, so git never says how long it is.  A binary one is counted as nothing
and says `bin', the way a binary file in the diff does.

A file that cannot be read is left uncounted rather than failing the caller -
`git ls-files' listed it, and what it listed can be gone, a dangling symlink
or another user's."
  (condition-case nil
      (let ((binary (diffwalk--binary-p path)))
        (list :file path
              :status "?"
              :added (and (not binary) (diffwalk--line-count path))
              :binary binary))
    (file-error (list :file path :status "?"))))

(defun diffwalk-changes (root revision &optional untracked)
  "Return a plist per file that differs between REVISION and ROOT's worktree.
Each plist carries the repository-relative `:file', git's `:status' marker,
the `:added' and `:deleted' line counts, and `:from' for a rename.  REVISION
is passed to git as given, so a caller that resolves a merge base resolves it
before calling.  With UNTRACKED the untracked files are listed too."
  (let* ((default-directory root)
         (stats (diffwalk-parse-numstat
                 (diffwalk-git-output "diff" "--numstat" "-z" revision)))
         (files
          (mapcar
           (lambda (entry)
             (let* ((path (nth 0 entry))
                    (stat (assoc path stats)))
               (list :file path
                     :status (nth 1 entry)
                     :from (nth 2 entry)
                     :added (nth 1 stat)
                     :deleted (nth 2 stat)
                     ;; git diffed it and would not say by how much.
                     :binary (and stat (null (nth 1 stat)) (null (nth 2 stat))))))
           (diffwalk-parse-name-status
            (diffwalk-git-output "diff" "--name-status" "-z" revision)))))
    (append files
            (and untracked
                 (mapcar #'diffwalk-untracked-entry (diffwalk--untracked))))))

;;;; Reading the diff out of a magit buffer

(defun diffwalk-file-sections (buffer &optional parent)
  "Return PARENT's own file sections, in the order the diff wrote them.
PARENT defaults to BUFFER's root section, whose own children they are in a
diff or a revision buffer.  A status or a stash buffer keeps them one level
down instead, under the group sections `diffwalk-group-sections' finds.

The diff's own, never the diffstat's: those name the same files and are
children of the diffstat section rather than of the root."
  (with-current-buffer buffer
    (let ((parent (or parent magit-root-section)))
      (seq-filter
       (lambda (section)
         (and (eq (diffwalk--oref section 'type) 'file)
              (stringp (diffwalk--oref section 'value))))
       (and parent (diffwalk--oref parent 'children))))))

(defun diffwalk-node-sections (all node root)
  "Return the sections of ALL that NODE's changes are in, in diff order.
A file is the one section whose value is its path - for a rename that is the
new name, which is the one a tree lists.  A directory is every section under
it.  Empty when the diff holds none: a tree read before the last commit lists
files the diff no longer has."
  (let* ((dir (plist-get node :dir))
         (want (if dir
                   (file-name-as-directory
                    (file-relative-name (plist-get node :path) root))
                 (plist-get node :file))))
    (seq-filter
     (lambda (section)
       (let ((value (diffwalk--oref section 'value)))
         (if dir (string-prefix-p want value) (equal want value))))
     all)))

(defun diffwalk-contiguous-p (all sections)
  "Whether SECTIONS are a run of ALL with nothing of ALL between them.
What narrowing needs, and what git's own ordering by path gives a subtree -
but rename detection can place a file outside its directory's run, and Emacs
cannot narrow around a hole."
  (let ((from (seq-position all (car sections) #'eq))
        (to (seq-position all (car (last sections)) #'eq)))
    (and from to (= (length sections) (1+ (- to from))))))

(defun diffwalk-patch-status (header source)
  "Return git's status letter for a file section with HEADER and SOURCE.
HEADER is the raw diff header magit kept, SOURCE the name a rename came from."
  (cond ((and header (string-match-p "^new file" header)) "A")
        ((and header (string-match-p "^deleted file" header)) "D")
        (source "R")
        (t "M")))

(defun diffwalk--count-changed (beg end)
  "Return (ADDED . DELETED), counting the changed lines between BEG and END.
The headers are not in the buffer - magit keeps them in the section - so
every `+' and `-' line between the two is a changed line."
  (let ((added 0)
        (deleted 0))
    (save-excursion
      (goto-char beg)
      (while (< (point) end)
        (pcase (char-after)
          (?+ (setq added (1+ added)))
          (?- (setq deleted (1+ deleted))))
        (forward-line 1)))
    (cons added deleted)))

(defun diffwalk-diff-changes (buffer &optional parent group)
  "Return a plist per file in BUFFER's washed diff.
What `diffwalk-changes' returns for a revision, read back out of the diff
instead: a patch has no revision to ask git about, and the tree and the diff
cannot then disagree about what it holds.

PARENT is the section whose files to read, BUFFER's root by default.  GROUP
names the group they belong to, and is carried on every file: a status buffer
holds the same path twice, and the two are not one file."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (mapcar
       (lambda (section)
         (let* ((source (diffwalk--oref section 'source))
                (binary (diffwalk--oref section 'binary))
                (counts (and (not binary)
                             (diffwalk--count-changed
                              (diffwalk--oref section 'start)
                              (diffwalk--oref section 'end)))))
           (list :file (diffwalk--oref section 'value)
                 :status (diffwalk-patch-status
                          (diffwalk--oref section 'header) source)
                 :from source
                 :added (car counts)
                 :deleted (cdr counts)
                 :binary (and binary t)
                 :group group)))
       (diffwalk-file-sections buffer parent)))))

;;;; The groups a status or a stash buffer keeps its files under

(defun diffwalk--section-heading (section)
  "Return the first line of SECTION, which is the heading magit wrote."
  (save-excursion
    (goto-char (diffwalk--oref section 'start))
    (string-trim (buffer-substring-no-properties
                  (line-beginning-position) (line-end-position)))))

(defconst diffwalk--group-types '(unstaged staged untracked tracked)
  "Section types a status buffer groups its files under.
Named rather than read off the heading, whose wording carries a file count
that changes on every refresh - and a group's name is a node's key.")

(defun diffwalk-group-name (section)
  "Return what to call SECTION as a group.
Its type where magit has one for the job, else its heading: a stash buffer
groups under sections of type `commit', whose heading is `Staged',
`Unstaged' or `Untracked files' and carries no count."
  (let ((type (diffwalk--oref section 'type)))
    (if (memq type diffwalk--group-types)
        (capitalize (symbol-name type))
      (let ((heading (diffwalk--section-heading section)))
        (if (string-empty-p heading) (symbol-name type) heading)))))

(defun diffwalk-group-sections (buffer)
  "Return BUFFER's group sections as (NAME . SECTION), in the order written.
A group is a child of the root holding file sections of its own, which is
what a status buffer's `unstaged' and `staged' are, and what a stash
buffer's per-commit sections are.  Nil in a diff or a revision buffer, whose
files are the root's own children."
  (with-current-buffer buffer
    (delq nil
          (mapcar
           (lambda (section)
             (and (diffwalk-file-sections buffer section)
                  (cons (diffwalk-group-name section) section)))
           (and magit-root-section
                (diffwalk--oref magit-root-section 'children))))))

(defun diffwalk-grouped-p (buffer)
  "Whether BUFFER keeps its files under groups rather than at its root."
  (and (null (diffwalk-file-sections buffer))
       (diffwalk-group-sections buffer)
       t))

(defun diffwalk-group-changes (buffer)
  "Return a plist per file in every one of BUFFER's groups, groups included.
The same path under two groups is two files, each carrying the `:group' it
was read from: they are two diffs of it, and a tree line stands for one
section."
  (seq-mapcat
   (lambda (group)
     (diffwalk-diff-changes buffer (cdr group) (car group)))
   (diffwalk-group-sections buffer)))

;;;; Ordering a node's siblings

(defun diffwalk-churn (node)
  "Return the lines NODE changed, counting what nothing counts as nothing.
A directory's is its whole subtree's, which `diffwalk--roll-up' has summed
by the time anything is ordered."
  (+ (or (plist-get node :added) 0)
     (or (plist-get node :deleted) 0)))

(defun diffwalk-sort-by-churn (a b)
  "Order A and B by the lines they changed, the most first."
  (- (diffwalk-churn b) (diffwalk-churn a)))

(defun diffwalk-sort-files-first (a b)
  "Order A above B where A is a file and B a directory.
What churn leaves tied: five lines in one file is a denser change than five
files touched once, so the file is the one to read first."
  (- (if (plist-get a :dir) 1 0)
     (if (plist-get b :dir) 1 0)))

(defun diffwalk-sort-by-name (a b)
  "Order A and B by name, as `string-lessp' does - so by character code."
  (let ((a-name (plist-get a :name))
        (b-name (plist-get b :name)))
    (cond ((string-lessp a-name b-name) -1)
          ((string-lessp b-name a-name) 1)
          (t 0))))

(defun diffwalk-sort-binary-last (a b)
  "Order a binary file below anything git could count the lines of.
Not in `diffwalk-sort' by default: a binary already sinks, having no lines
to its name, and this is for saying it is meant to."
  (- (if (plist-get a :binary) 1 0)
     (if (plist-get b :binary) 1 0)))

(defun diffwalk--compare (a b)
  "Return how A and B order under `diffwalk-sort'.
The first criterion that does not call them tied decides.  One that
`diffwalk-sort-criteria' does not name is an error, rather than a level that
silently keeps diff order."
  (let ((criteria diffwalk-sort)
        (order 0))
    (while (and criteria (zerop order))
      (let* ((key (car criteria))
             (compare (cdr (assq key diffwalk-sort-criteria))))
        (unless compare
          (error "Unknown `diffwalk-sort' criterion: %s" key))
        (setq order (funcall compare a b)
              criteria (cdr criteria))))
    order))

(defun diffwalk--sort (nodes)
  "Return NODES ordered by `diffwalk-sort'.
`sort' is stable, so what every criterion calls tied stays in the order the
diff wrote it - and so an empty `diffwalk-sort' is that order."
  (sort nodes (lambda (a b) (< (diffwalk--compare a b) 0))))

(defun diffwalk--sort-tree (nodes)
  "Return NODES ordered, and every directory's children under them too.
The last pass a tree is built by, not part of folding it: a directory is
ordered by counts `diffwalk--roll-up' has to have summed first."
  (mapcar
   (lambda (node)
     (if (plist-get node :dir)
         (plist-put (copy-sequence node) :children
                    (diffwalk--sort-tree (plist-get node :children)))
       node))
   (diffwalk--sort nodes)))

;;;; Folding the paths into a tree

(defun diffwalk--nodes (entries dir)
  "Return the nodes DIR holds for ENTRIES.
ENTRIES is a list of (SEGMENTS . FILE): the path segments still to be folded,
and the file plist they came from.  Entries sharing a first segment are that
segment's node - a file when nothing follows the segment, else a directory
holding whatever the rest of the segments fold into.  A name cannot be both,
so a group is never mixed."
  (let (nodes)
    (dolist (group (seq-group-by (lambda (entry) (car (car entry))) entries))
      (let* ((name (car group))
             (members (cdr group))
             (path (expand-file-name name dir)))
        (push (if (cdr (car (car members)))
                  (list :name name :path path :dir t
                        :children (diffwalk--nodes
                                   (mapcar (lambda (entry)
                                             (cons (cdr (car entry)) (cdr entry)))
                                           members)
                                   path))
                (append (list :name name :path path :dir nil) (cdr (car members))))
              nodes)))
    (nreverse nodes)))

(defun diffwalk--collapse (nodes)
  "Return NODES with each chain of single-child directories folded into one.
Depth first, so a chain of any length collapses in the one pass: by the time a
directory is looked at, its own child has already swallowed everything below
it."
  (mapcar
   (lambda (node)
     (if (not (plist-get node :dir))
         node
       (let* ((children (diffwalk--collapse (plist-get node :children)))
              (only (and (null (cdr children)) (car children))))
         (if (and diffwalk-collapse-dirs only (plist-get only :dir))
             (list :name (concat (plist-get node :name) "/" (plist-get only :name))
                   :path (plist-get only :path)
                   :dir t
                   :children (plist-get only :children))
           (list :name (plist-get node :name)
                 :path (plist-get node :path)
                 :dir t
                 :children children)))))
   nodes))

(defun diffwalk-sum (nodes key)
  "Return the sum of KEY over NODES, counting a node without one as nothing."
  (apply #'+ (delq nil (mapcar (lambda (node) (plist-get node key)) nodes))))

(defun diffwalk--roll-up (nodes)
  "Return NODES with every directory carrying its subtree's line counts.
Depth first, so a directory sums children that already hold their own
subtree's counts.  What nothing counts - a binary file, one that could not
be read - adds nothing, the way it adds nothing to the totals."
  (mapcar
   (lambda (node)
     (if (not (plist-get node :dir))
         node
       (let ((children (diffwalk--roll-up (plist-get node :children))))
         (list :name (plist-get node :name)
               :path (plist-get node :path)
               :dir t
               :added (diffwalk-sum children :added)
               :deleted (diffwalk-sum children :deleted)
               :children children))))
   nodes))

(defun diffwalk--build-flat (files root)
  "Return the tree ROOT's FILES fold into, as a list of top-level nodes.
Ordered last, by `diffwalk-sort', which a directory's counts have to be
rolled up before."
  (diffwalk--sort-tree
   (diffwalk--roll-up
    (diffwalk--collapse
     (diffwalk--nodes
      (mapcar (lambda (file)
                (cons (split-string (plist-get file :file) "/" t) file))
              files)
      root)))))

(defun diffwalk--tag-group (nodes group)
  "Return NODES with GROUP on every one of them, at every depth.
A node's key is its path, and two groups hold the same paths: without the
group on the directories between, `src' under Staged and `src' under
Unstaged are one key."
  (mapcar
   (lambda (node)
     (let ((node (plist-put (copy-sequence node) :group group)))
       (if (plist-get node :dir)
           (plist-put node :children
                      (diffwalk--tag-group (plist-get node :children) group))
         node)))
   nodes))

(defun diffwalk--group-order (files)
  "Return the groups FILES name, in the order they first appear.
Which is the order magit wrote them in, `seq-group-by' having its own."
  (let (order)
    (dolist (file files (nreverse order))
      (let ((group (plist-get file :group)))
        (unless (member group order)
          (push group order))))))

(defun diffwalk--build-grouped (files root)
  "Return one top-level node per group of FILES, each holding its own tree.
A folded group still says what is under it: its counts are its subtree's."
  (mapcar
   (lambda (group)
     (let ((children
            (diffwalk--tag-group
             (diffwalk--build-flat
              (seq-filter (lambda (file) (equal (plist-get file :group) group))
                          files)
              root)
             group)))
       (list :name group
             :path root
             :dir t
             :group group
             :added (diffwalk-sum children :added)
             :deleted (diffwalk-sum children :deleted)
             :children children)))
   (diffwalk--group-order files)))

(defun diffwalk-build (files root)
  "Return the tree ROOT's FILES fold into, as a list of top-level nodes.
Files carrying a `:group' fold into one node per group, with their own tree
under each: a status buffer holds the same path under Staged and under
Unstaged, and those are two lines."
  (if (seq-some (lambda (file) (plist-get file :group)) files)
      (diffwalk--build-grouped files root)
    (diffwalk--build-flat files root)))

(defun diffwalk-totals (files)
  "Return (COUNT ADDED DELETED) over FILES."
  (list (length files)
        (diffwalk-sum files :added)
        (diffwalk-sum files :deleted)))

;;;; Which version of a file a node names

(defun diffwalk-node-side (node)
  "Return the version NODE's file belongs to: `old' or `new'.
A deleted file is in the old side and nowhere else.  Everything else -
modified, added, untracked - is in the new side, the way a context line
resolves to the file you edit."
  (if (equal (plist-get node :status) "D") 'old 'new))

(defun diffwalk-other-side (side)
  "Return the side opposite SIDE."
  (if (eq side 'old) 'new 'old))

;;;; The source protocol

;; What the pane asks a diff about, however it was come by: a revision against
;; the worktree, a patch, a pull request, a range, a magit buffer already open.
;; A pane that holds a source names none of those.

(cl-defstruct (diffwalk-source (:constructor diffwalk--source-create) (:copier nil))
  "One place a diff comes from, and the answers it gives about itself.

ENTRIES is called with no arguments and returns the file plists.  DIFF is
called with no arguments and returns the magit buffer holding the diff; where
that buffer is displayed is the caller's business, not the source's.  LABEL
names the source in a header line, ROOT is the directory its paths are
relative to.

SIDES is the (OLD . NEW) revisions compared, or nil when they cannot be known -
a patch does not say what it was taken against.  OWN is whether the diff buffer
is the source's to narrow and kill, which a borrowed one is not.  VISIT is
called with a node, the side to open and the prefix argument the key carried,
or nil for the pane's own default - a source whose files have to be fetched
before any of them can be opened says so there."
  entries diff label root sides own visit)

(cl-defun diffwalk-make-source (&key entries diff label root sides own visit)
  "Return a `diffwalk-source' of ENTRIES, DIFF, LABEL and ROOT.
SIDES, OWN and VISIT are the optional answers.  The four required ones are
checked here, so a source that forgets one fails where it is built rather
than where the pane reads it."
  (unless (functionp entries)
    (error "A diffwalk source needs an `entries' function"))
  (unless (functionp diff)
    (error "A diffwalk source needs a `diff' function"))
  (unless (stringp label)
    (error "A diffwalk source needs a `label' string"))
  (unless (stringp root)
    (error "A diffwalk source needs a `root' directory"))
  (diffwalk--source-create :entries entries :diff diff :label label :root root
                           :sides sides :own own :visit visit))

(defun diffwalk-source-files (source)
  "Return SOURCE's file plists."
  (funcall (diffwalk-source-entries source)))

(defun diffwalk-source-diff-buffer (source)
  "Return the magit buffer holding SOURCE's diff."
  (funcall (diffwalk-source-diff source)))

(defun diffwalk-source-tree (source)
  "Return SOURCE's files folded into a tree, and the files themselves.
As (NODES . FILES): the nodes are what a pane draws, the files what its
totals are counted over."
  (let ((files (diffwalk-source-files source)))
    (cons (diffwalk-build files (diffwalk-source-root source)) files)))

;;;;; A revision against the worktree

(defun diffwalk-no-window (buffer)
  "Put BUFFER in no window at all, and return nil.
Magit's display function while a diff is being read rather than shown.  Nil
is safe to return: magit only selects the window it gets back, and it is
asked not to select."
  (display-buffer buffer '(display-buffer-no-window (allow-no-window . t))))

(defun diffwalk-revision-diff (root revision)
  "Read ROOT's whole diff against REVISION into a magit buffer, and return it.
The range, not a file of it: a node is revealed by scrolling to its section,
so there is one `git diff' per tree rather than one per keystroke.  No
pathspec, which magit would otherwise answer with - its last diff's.

Read, not placed: where the diff goes is the pane's business, and magit would
take the frame or split the window the tree is about to claim."
  (let ((default-directory root)
        (magit-display-buffer-function #'diffwalk-no-window)
        (magit-display-buffer-noselect t))
    (or (magit-diff-range revision (car (magit-diff-arguments)) nil)
        (error "Magit returned no diff buffer for %s" revision))))

(defun diffwalk-revision-source (root revision &optional untracked)
  "Return the source comparing REVISION with ROOT's worktree.
REVISION is handed to git as given: a caller resolving a merge base resolves
it first.  With UNTRACKED the files git has no version of are listed too."
  (diffwalk-make-source
   :label revision
   :root root
   :own t
   :entries (lambda () (diffwalk-changes root revision untracked))
   :diff (lambda () (diffwalk-revision-diff root revision))))

;;;;; A magit buffer already open

(defun diffwalk-buffer-label (buffer)
  "Return what BUFFER's own diff is of, for a header line."
  (with-current-buffer buffer
    (or (and (boundp 'magit-buffer-range) magit-buffer-range)
        (and (boundp 'magit-buffer-revision) magit-buffer-revision)
        (buffer-name buffer))))

(defun diffwalk-buffer-source (buffer &optional root)
  "Return the source reading the diff BUFFER already holds.
Borrowed, not built: the buffer belongs to whoever opened it, so the source
says it is not its own to narrow or kill.  The files are read back out of the
sections rather than from git, which is the only reading a patch allows and
keeps the two from disagreeing about what the diff holds.

ROOT defaults to the repository BUFFER is of."
  (let ((root (or root
                  (with-current-buffer buffer (magit-toplevel))
                  (error "No repository for %s" (buffer-name buffer)))))
    (diffwalk-make-source
     :label (diffwalk-buffer-label buffer)
     :root root
     :own nil
     :entries (lambda ()
                (if (diffwalk-grouped-p buffer)
                    (diffwalk-group-changes buffer)
                  (diffwalk-diff-changes buffer)))
     :diff (lambda () buffer))))

(provide 'diffwalk-core)
;;; diffwalk-core.el ends here
