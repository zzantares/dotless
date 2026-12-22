---
name: nitpick-rebase
description: Settle the comments a nitpick review document could not re-anchor by arithmetic after the author pushed - running that arithmetic first, in the user's Emacs, when it has not been run yet - decide whether each stale comment was addressed, still stands somewhere, or needs re-pinning to new lines. Takes a review document path, a pull request URL, a bare pull request number, or nothing at all. Use when the user says "nitpick-rebase", "/nitpick-rebase", "the review drifted", "re-anchor my review", "rebase the review", or when `nitpick-rebase` in Emacs reports comments it marked stale. Also use when a review document under ~/Documents/org/nitpick has entries carrying NITPICK_DRIFT.
---

Decide what happened to review comments whose lines the author rewrote.

`nitpick-rebase` in Emacs has already done the arithmetic: comments whose lines
merely moved are re-anchored and re-pinned to the new head. What it left is the
part that is not arithmetic - comments whose lines were rewritten or removed, or
whose file is gone. Each is marked `:NITPICK_DRIFT: stale` and still carries the
anchor and commit it was written against.

Only those entries are yours. Leave every other entry exactly as it is.

## Finding the review document

```sh
/nitpick-rebase                                   # find it yourself
/nitpick-rebase 447                               # the remote here says which repo
/nitpick-rebase https://github.com/dlvhdr/gh-dash/pull/447
/nitpick-rebase ~/Documents/org/nitpick/github.com/dlvhdr/gh-dash/447-table.org
```

Whatever you were given names one document under `~/Documents/org/nitpick`
(`nitpick-org-directory`, if the user moved it), laid out as
`<host>/<owner>/<repo>/<number>-<branch>.org` - or `<number>.org` on a detached
head. Resolve it before anything else, and say which file you settled on.

| Given | How to resolve it |
| --- | --- |
| A path to an `.org` file | Use it. |
| A pull request URL | The host, owner, repo and number are all in it. |
| A bare number | The number is it; the host and repo come from the remote. |
| Nothing | Search for the documents that have stale comments. |

The host and repository, when they are not in what you were given, come from the
checkout you were called in:

```sh
git remote get-url origin        # or the remote the user names
```

Read the host and the `<owner>/<repo>` path out of that URL. It comes in three
spellings - `https://host/owner/repo.git`, `git@host:owner/repo.git` and
`ssh://git@host/owner/repo` - so strip the scheme, any `user@`, any port, and a
trailing `.git`. A GitLab path can carry subgroups, so keep every segment.

Then glob, number first, because the branch half of the name is only there to
read:

```sh
ls ~/Documents/org/nitpick/<host>/<owner>/<repo>/<number>-*.org \
   ~/Documents/org/nitpick/<host>/<owner>/<repo>/<number>.org 2>/dev/null
```

With nothing to go on, find the reviews that have something to settle:

```sh
grep -rl 'NITPICK_DRIFT: stale' ~/Documents/org/nitpick
```

Rules for the ambiguous cases:

- **Several files for one number** - a branch renamed mid-review leaves more
  than one. Prefer the one with stale comments. If more than one still fits, ask.
- **Several documents with stale comments** - list them and ask which. Never
  pick for the user.
- **No file** - say so and stop. A review you cannot find is not a review to
  guess at.
- **Confirm the file you found.** Its `#+NITPICK_REPO:` and `#+NITPICK_PR:` must
  be the repository and number you were asked about. If they are not, you
  globbed the wrong tree; stop and say so.
- **The checkout you are in does not have to be the one under review.** The
  document records its own worktree, and that is the one you read code from. You
  only used the remote to learn the repository name.

A document with no `NITPICK_DRIFT` entries either never drifted or has not had
the arithmetic run on it yet. The next section is how to tell which.

## Run the arithmetic if nobody did

The usual flow is `nitpick-rebase` in Emacs first, you second. When the user
skipped that, run it for them rather than sending them back - it is idempotent
and refuses when there is nothing to do.

Compare what the document is anchored on against the checkout it names:

```sh
git -C "$NITPICK_WORKTREE" rev-parse HEAD
```

- **Same as `#+NITPICK_HEAD:`** - the arithmetic has nothing to do. Settle the
  stale entries, if there are any, and leave the head alone.
- **Different** - the author pushed and nobody re-anchored. Run it, then settle
  what it leaves behind.

Prefer the user's own Emacs when one is running. Writing the file behind a
buffer they have open leaves that buffer stale, and their next save would undo
your work:

```sh
emacsclient -e '(let* ((f "DOC")
                       (open (find-buffer-visiting f))
                       (buf (or open (find-file-noselect f))))
                  (if (buffer-modified-p buf)
                      "unsaved changes: ask before touching it"
                    (unwind-protect (with-current-buffer buf (nitpick-rebase))
                      (unless open (kill-buffer buf)))))'
```

It answers with the count, as a string: `"Re-anchored on a6a36b6: 0 moved, 1
stale"`. Why it is written that way:

- **The document does not have to be open.** `find-file-noselect` opens it
  without showing it - no window, no frame and no workspace changes, whatever
  the user is looking at.
- **A buffer you opened, you close.** Opening one and leaving it adds a stray
  file to whichever workspace happened to be current.
- **Unsaved changes stop it.** `nitpick-rebase` saves the buffer, so running it
  over a half-written comment commits that comment to disk and then edits the
  file underneath it. A capture in progress is the usual reason. Report it and
  ask; do not save for them.
- **Emacs is busy while it runs, and that is all.** Elisp is single-threaded, so
  their editor is unresponsive for as long as the arithmetic takes - which is
  one `git diff` per comment: a tenth of a second for ten of them. It is not
  something to warn them about or to ask them to stop typing for.

With no server answering, do it headlessly instead - the package is on the load
path of the user's Emacs either way:

```sh
emacs --batch --eval '(progn (require (quote nitpick-drift))
                             (find-file "DOC") (nitpick-rebase))'
```

Then:

- **"Already anchored on X"** is not a failure. It means the heads matched after
  all; in batch it still exits non-zero and prints a backtrace. Ignore both.
- **Say that you ran it**, and what it reported - how many moved, how many it
  left stale. The user expected to have done this themselves, so do not let it
  happen silently.
- **If you ran it headlessly and the user has the document open**, tell them to
  revert the buffer before touching it. A batch Emacs is a separate process and
  knows nothing of their buffer.

What you must not do is move the checkout. `nitpick-rebase` anchors comments
onto wherever that worktree already is, which is why a stale worktree is not
something to work around: if the heads match and nothing is marked stale, but
the user says the author pushed, the fetch is what is missing, not the
re-anchoring. Say so and stop. Fetching and resetting is `nitpick-refresh`
(`SPC g V f`), and it is the user's to run, not yours.

## What the document holds

One per pull request, and these are the parts you work from:

- `#+NITPICK_HEAD:` - the commit the surviving anchors are now on.
- `#+NITPICK_WORKTREE:` - the checkout, already at that commit.
- Per stale entry: `:NITPICK_PATH:`, `:NITPICK_LINE:`, optionally
  `:NITPICK_START_LINE:`, `:NITPICK_SIDE:`, and `:NITPICK_COMMIT:` - the commit
  the comment was written against, which is **older** than the document head.
- A `#+begin_src` block holding the exact lines the comment was written about.
  This is the record to search by when the old commit is unreachable.

## For each stale entry

1. Read what the comment actually asks for. A comment about a name, a missing
   error check, or a wrong boundary is about different code than a comment about
   a whole approach.

2. See what became of those lines:

   ```sh
   cd "$NITPICK_WORKTREE"
   git diff <NITPICK_COMMIT> <NITPICK_HEAD> -- <NITPICK_PATH>
   ```

   If the file moved or went away, find it:

   ```sh
   git log --oneline --name-status -M <NITPICK_COMMIT>..<NITPICK_HEAD> -- <NITPICK_PATH>
   ```

   If the commit is unreachable - the author force-pushed - search for the
   quoted lines from the `src` block instead:

   ```sh
   git grep -n -F '<a distinctive line from the block>' <NITPICK_HEAD>
   ```

3. Decide, and say which in one line of reasoning:

   - **Addressed.** The change the comment asked for is in the new code. Mark the
     entry `:NITPICK_DRIFT: addressed` and leave it. Do not delete it - the user
     decides whether to drop it or keep it as a note.
   - **Still stands, new lines.** The same problem is still there, at a line you
     can name. Re-pin it: update `:NITPICK_PATH:`, `:NITPICK_LINE:`, and
     `:NITPICK_START_LINE:` (delete that property if it is now a single line),
     refresh the `src` block to the new lines, set `:NITPICK_COMMIT:` to the
     document head, delete `:NITPICK_DRIFT:`, and update the heading to
     `<path>:<line>` or `<path>:<start>-<line>`.
   - **Cannot tell.** Leave `:NITPICK_DRIFT: stale` and say why in one line. This
     is the right answer when the code was restructured enough that the comment
     needs rewriting rather than re-pinning. Never guess a line number.

4. Keep the prose. Re-anchoring moves a comment; it does not rewrite it. Only
   adjust the wording if a line number or identifier inside the prose is now
   wrong, and say so.

## Rules

- Never re-pin to a line you have not read in the new code. A comment on the
  wrong line is worse than one marked stale.
- Never clear `:NITPICK_DRIFT:` without re-pinning the anchor with it. The
  submit path refuses a stale review on purpose.
- Never touch entries without `:NITPICK_DRIFT:`. Those are already correct.
- A range that is now a single line loses `:NITPICK_START_LINE:` entirely rather
  than repeating the line twice - the forge rejects a one-long range.
- `LEFT` side anchors on the base's lines, not the pull request's. If the comment
  is on a removed line, it stays on `LEFT` and its line number is the base's.

## Finish

Report, per entry: path, the decision, and the one-line reason. Then say how many
are still stale, since the user cannot submit until that is zero or they clear it
themselves.
