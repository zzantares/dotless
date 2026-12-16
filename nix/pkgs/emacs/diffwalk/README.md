# diffwalk

The files a diff touches, as data: git's output parsed, a washed magit diff read
back, and the paths folded into nodes carrying their subtree's line counts.

No pane, no window, no review. This is the half of `nitpick-tree` that has none
of those, extracted so a general diff navigator can be built on it without a
second copy. `nitpick` requires it; the pane, the faces and the keys stay there.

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

`diffwalk-changes` is handed the revision as given. A caller that resolves a
merge base resolves it first - nitpick does, for its trailing `...`.

`diffwalk-collapse-dirs` is the one option: a chain of single-child directories
is one node, or is not.

## Tests

`nix build .#diffwalk` runs the suite. It is hermetic: magit's section objects
are plists read through a stubbed accessor, and git is a stub.

## Name

Inspired by the [diffnav](https://github.com/dlvhdr/diffnav) CLI, which is what
the pane built on this draws. No code is shared with it.
