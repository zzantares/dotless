---
name: nitpick-rebase
description: Settle the comments a nitpick review document could not re-anchor by arithmetic after the author pushed - decide whether each stale comment was addressed, still stands somewhere, or needs re-pinning to new lines. Use when the user says "nitpick-rebase", "/nitpick-rebase", "the review drifted", "re-anchor my review", "rebase the review", or when `nitpick-rebase` in Emacs reports comments it marked stale. Also use when a review document under ~/Documents/org/nitpick has entries carrying NITPICK_DRIFT.
---

Decide what happened to review comments whose lines the author rewrote.

`nitpick-rebase` in Emacs has already done the arithmetic: comments whose lines
merely moved are re-anchored and re-pinned to the new head. What it left is the
part that is not arithmetic - comments whose lines were rewritten or removed, or
whose file is gone. Each is marked `:NITPICK_DRIFT: stale` and still carries the
anchor and commit it was written against.

Only those entries are yours. Leave every other entry exactly as it is.

## What you are given

A review document, one per pull request, under
`~/Documents/org/nitpick/<host>/<owner>/<repo>/<number>.org`:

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
