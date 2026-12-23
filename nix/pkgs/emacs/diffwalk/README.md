# diffwalk

A tree of the files a diff touches, beside the diff. `SPC g T` summons it for
whatever diff is in front of you, and walking the tree scrolls the diff to that
file, or to the subtree of the directory at point.

| Buffer | What the tree is of |
| --- | --- |
| `magit-diff-mode` | the range the buffer is of |
| `magit-revision-mode` | the commit |
| `magit-stash-mode` | the stash, grouped Staged / Unstaged / Untracked |
| `magit-status-mode` | the worktree, grouped the way the buffer is |
| `diff-mode` | the patch, washed into a magit buffer |

One tree per diff buffer, as many as there are diff buffers. Each pair is an
atom window, so two of them share a frame without either taking it.

A buffer you opened yourself is borrowed: the tree scrolls and expands it, never
kills it, never narrows it unless `N` asks, and leaves your layout alone. Which
is why magit's own `s` and `u` still stage from a status buffer with a tree
beside it.

## Keys

In the tree: `RET` hands the point to the diff, `o` opens the file, `O` the
other version of it, `d` shows the diff of the line at point, `f` stops the
diff following the point, `N` narrows, `c` colours the files by how much they
changed, `r` re-reads, `q` closes, `w` `>` `<` size the tree. `j` in the diff
steps back to the tree the way `l` stepped into it.

`SPC g T` in a buffer that holds no diff closes a tree instead of opening one.

`O` means something only where the source names two sides. A tree of a diff
against the worktree has one version to open and says so; a source that holds
both - two revisions, a review against a base - opens the other from git.

A file git has no version of at all is in no diff, so it is previewed instead:
`git diff --no-index` against `/dev/null`, in the diff's own half of the pair.

## The data layer

Underneath is git's output parsed, a washed magit diff read back, and the paths
folded into nodes carrying their subtree's line counts. `nitpick-tree` is the
same pane with a review around it: it builds a source, hands it to
`diffwalk-open`, and keeps the revision, the painting and the two sides.

## The shape

Both sources answer a list of file plists:

| Key | What it holds |
| --- | --- |
| `:file` | repository-relative path, the new name for a rename |
| `:status` | git's letter - `M`, `A`, `D`, `R`, `?` |
| `:added` / `:deleted` | line counts, nil for a binary file |
| `:binary` | git diffed it and would not say by how much |
| `:from` | where a rename came from |

## The API

| Function | What it does |
| --- | --- |
| `diffwalk-changes` | What a revision and a worktree differ by, from git |
| `diffwalk-diff-changes` | The same, read back out of a washed magit diff buffer |
| `diffwalk-build` | Fold those files into a tree of nodes |
| `diffwalk-totals` | `(COUNT ADDED DELETED)` over a file list |
| `diffwalk-file-sections` | A magit diff buffer's own file sections, in diff order |
| `diffwalk-node-sections` | The sections one node covers |
| `diffwalk-contiguous-p` | Whether those sections are a run, which narrowing needs |
| `diffwalk-parse-name-status` | `git diff --name-status -z`, renames included |
| `diffwalk-parse-numstat` | `git diff --numstat -z`, binaries as nil |
| `diffwalk-untracked-entry` | The plist for a file git has no version of |
| `diffwalk-patch-status` | The status letter a diff header implies |
| `diffwalk-group-sections` | A status or stash buffer's groups, as (NAME . SECTION) |
| `diffwalk-group-changes` | Every group's files, each tagged with its `:group` |
| `diffwalk-grouped-p` | Whether a buffer keeps its files under groups |
| `diffwalk-node-side` | Which version a node's file belongs to, `old` or `new` |
| `diffwalk-other-side` | The other one |

## Groups

A `magit-diff` or `magit-revision` buffer keeps its file sections as the root's
own children. A `magit-status` buffer keeps them one level down, under
`unstaged`, `staged` and `untracked`; a `magit-stash` buffer under sections of
type `commit` whose headings read "Staged", "Unstaged" and "Untracked files".

A group is detected structurally - a child of the root that holds file sections
of its own - so the same code covers both, with no type whitelist to fall behind
magit. The group's name comes from its type where magit has one, because the
heading carries a file count that changes on every refresh and a group name is a
node's key. A stash falls back to the heading, which carries no count.

`diffwalk-build` grows one node per group when the files carry a `:group`, each
with its own directory tree under it and its subtree's counts on it. Every node
inside is tagged with the group, including the directories between: a node's key
is its path, and `src/` appears under Staged and under Unstaged both.

The same path in two groups is therefore two files and two lines. That is
correct - they are two different diffs of it - and it is what keeps one tree
line pointing at exactly one magit section.

## Driving the pane

A consumer that builds its own source opens the pane with it, and reads the
pane back by its own API rather than by buffer-locals:

| Function | What it does |
| --- | --- |
| `diffwalk-open` | Draw the tree of a source beside a diff buffer, and select it |
| `diffwalk-close` | Give a tree's window back and release its diff |
| `diffwalk-refresh` | Re-read a tree from what its source says now |
| `diffwalk-pane-p` | Whether a buffer is a live tree |
| `diffwalk-pane-of` | The tree navigating a diff buffer |
| `diffwalk-pane-source` | The source a tree was drawn from |
| `diffwalk-pane-diff-buffer` | The magit buffer a tree navigates |
| `diffwalk-pane-buffers` | Its diff and its untracked preview, for taking off screen |
| `diffwalk-node-at-point` | The node plist of the tree's current line |
| `diffwalk-goto-file` | Put the point on the tree's line for a file |
| `diffwalk-visit-buffer` | Show a buffer in the window a visited file lands in |

State that has to outlive a render belongs **on the source**. Every render
restarts `treemacs-mode`, which wipes the pane's buffer-locals, and `r` is
`diffwalk-refresh`, which never passes through the consumer - but it hands the
same source object back, so that is the one thing a render cannot lose.
Extend the struct rather than keeping a table on the side:

```elisp
(cl-defstruct (my-review (:include diffwalk-source)
                         (:constructor my-review-create))
  revision patch)
```

`diffwalk-pane-source` then answers the consumer's own type, and
`my-review-p` is how a global hook tells one of its panes from any other
tree. That is what `nitpick-tree` does.

## The source protocol

A `diffwalk-source` is one place a diff comes from, holding the answers a caller
needs about it. A caller that holds a source never names the kind of place the
diff came from, so a new kind is a new source rather than a new branch in the
caller.

| Slot | Answer |
| --- | --- |
| `entries` | called with no arguments, returns the file plists |
| `diff` | called with no arguments, returns the magit buffer |
| `label` | what to call it in a header line |
| `root` | the directory its paths are relative to |
| `sides` | `(OLD . NEW)`, or nil when they cannot be known |
| `own` | whether the diff buffer is the source's to narrow and kill |
| `visit` | opens one side of a node, or nil for the pane's own default |

The first four are required and `diffwalk-make-source` checks them, so a source
that forgets one fails where it is built rather than where it is read.

Two sources ship:

- `diffwalk-revision-source` - a revision against the worktree. Owns its diff.
- `diffwalk-buffer-source` - a magit diff buffer already open. Borrowed, so
  `own` is nil: whoever opened it may not want it narrowed or killed.

`diffwalk-source-files`, `diffwalk-source-diff-buffer` and
`diffwalk-source-tree` are how a caller asks. Nothing is cached, so a refresh
is another call.

`diffwalk-changes` is handed the revision as given. A caller that resolves a
merge base resolves it first - nitpick does, for its trailing `...`.

`visit` is called with the node, the side to open (`old` or `new`, as
`diffwalk-node-side` reads it off the node) and the prefix argument the key
carried. It is where a source says that its files are blobs, or that they have
to be fetched before any of them can be opened at all. Without one the pane
opens the new side out of the worktree and refuses the old, which is the diff's
to read.

`diffwalk-collapse-dirs` is one option: a chain of single-child directories is
one node, or is not.

`diffwalk-sort` is the other, and is the order a node's siblings are drawn in -
criteria, most significant first, each deciding what the one before it left
tied. It ships `(churn files-first name)`: the lines changed with the most
first, then a file above the directory it ties with, then the name. So the
hottest line of a level is its top one, and a 40-line file outranks a directory
of twenty one-line changes.

Only siblings are ever compared, so this reorders a directory's contents and
never scatters it: what is under `src/` stays under `src/`.

A directory is ordered by the counts of its whole subtree, which is also what it
draws. A binary file has no counts, so it sinks - `binary-last` is there to say
so on purpose. And a lockfile is genuinely the hottest file in any diff that
touches it, which this will put at the top and does not pretend not to.

Nil orders by nothing and leaves every level in the order the diff wrote it.

`diffwalk-heatmap` is the heat behind a file's name - `c` in the tree, off by
default. Where `diffwalk-sort` puts churn first the order has already said it;
the heatmap is for the other orders, and for a glance.

A level is a file's **rank** among the tree's own files, so the coolest file of
a diff is the bottom step and the hottest the top whether it holds three files
or three hundred. Files that changed as much as each other are one colour. Two
things are deliberately off the scale: directories, whose churn is their whole
subtree's and would put every one of them at the top, and files git could not
count, which have no churn to rank rather than the least of it.

`diffwalk-heatmap-color` and `-intensity` are what the steps are blended from,
and `diffwalk-heatmap-levels` how many there are. The colour is mixed into the
frame's own background as the tree is drawn, so a light theme gets pale warm
tints and a dark one dark warm tints off the same option, and a terminal that
never said what its background is gets no heat rather than a guess.

A tree already open when the desktop's appearance changes is drawn again, which
is what it takes: `load-theme` repaints a face, and a step of heat is the hex it
blended out of a background that has just changed. One switch runs
`enable-theme-functions` several times over - Custom enables the `user` theme
beside the real one - so the hook queues a single idle redraw rather than
drawing on each, and reads the faces that settled rather than the ones halfway
there.

## Extending it

`diffwalk-sort-criteria` is what the keys of `diffwalk-sort` mean. A comparator
takes two nodes and returns a negative number, a positive one, or zero to leave
them to the next criterion; adding one orders by anything a node carries, and
`diffwalk-churn` is the count the default reads.

`diffwalk-heatmap-face-function` is the face of a heat level, given the level
and how many there are. Returning a `:foreground` instead of the default's
`:background` is the quiet version of the same toggle.

`diffwalk-label-function` is what draws a line, and
`diffwalk-buffer-name-function` what names a tree. `diffwalk-mode-map`
and `diffwalk-mode-hook` are where a consumer puts its own keys, and there
are open, refresh and close hooks - `diffwalk-close-hook` is where
`nitpick-tree` undoes the painting a review turned on.  `diffwalk-take-frame`
clears the frame down to the pair on opening, and saves no layout to put back:
one saved on opening is stale by the time the reading is done. The indirection is not decoration: treemacs
node types are global and declare one label, so a consumer adding to a line has
nowhere else to say so.

## Tests

`nix build .#diffwalk` runs the three suites. They are hermetic: treemacs and
magit are absent, magit's section objects are plists read through a stubbed
accessor, git is a stub, and drawing is stubbed - but the windows are real,
because batch Emacs has a frame to split.

## Name

Inspired by the [diffnav](https://github.com/dlvhdr/diffnav) CLI, which is what
the pane built on this draws. No code is shared with it.
