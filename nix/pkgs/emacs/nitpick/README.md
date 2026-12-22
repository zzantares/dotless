# nitpick

Batched pull request reviews from Emacs, anchored on the files on disk.

The overlay adds `nitpick` to the Emacs package scope, and the `emacs` home
module installs it. Comment on the line or the diff hunk at point, batch the
drafts, submit them together with a verdict.

Where a draft is kept is `nitpick-draft-destination`:

- **`org`** (the default) files it in an Org document, one per pull request, by
  way of `org-capture`. Nothing reaches a forge until the document is exported,
  so a whole review can be written with the network down, against any forge.
  See [Reviews as Org documents](#reviews-as-org-documents).
- **`github`** adds it to a server-side pending review there and then. Drafts
  live on the forge from the moment they are added, so they survive a crash and
  stay submittable from the web UI - at the price of needing the network for
  every comment, and of being GitHub's alone.

The `nitpick-gh-*` commands are the GitHub path whatever the destination is set
to, so switching the default takes nothing away.

## Commands

| Command | What it does |
| --- | --- |
| `nitpick-comment` | Draft a comment on the line, region, or diff hunk at point |
| `nitpick-list` | Show the drafts so far - the Org document, or the pending review's |
| `nitpick-submit` | Publish the drafts with COMMENT / APPROVE / REQUEST_CHANGES |
| `nitpick-refresh` | Resync the worktree to the PR head after the author pushes |
| `nitpick-rebase` | Re-anchor the Org review on that head - the document's half of it |
| `nitpick-rebase-file` | The same, by path, for a caller outside Emacs (`nitpick --rebase`) |
| `nitpick-org-comment` | Draft into the Org review document, whatever the destination |
| `nitpick-org-visit` | Open this pull request's Org review document |
| `nitpick-export-preview` | Show what posting the review document would send (`C-c C-e n p`) |
| `nitpick-export-submit` | Publish the review document as a comment (`C-c C-e n s`) |
| `nitpick-export-submit-approve` | Publish it as an approval, comments and all (`C-c C-e n a`) |
| `nitpick-export-submit-request-changes` | Publish it requesting changes (`C-c C-e n r`) |
| `nitpick-drift-check` | Report how much of the review no longer matches that head |
| `nitpick-drift-report` | Say so if it has drifted, without ever signalling |
| `nitpick-gh-comment` | Draft onto a GitHub pending review, whatever the destination |
| `nitpick-gh-list` | List that pending review's drafts, flagging outdated ones |
| `nitpick-gh-submit` | Publish that pending review |
| `nitpick-gh-refresh` | Resync, reporting how many of its drafts went stale |
| `nitpick-diff-hl-set-base` | Diff the project against a revision you pick, instead of its checkout |
| `nitpick-diff-hl-line-mode` | Paint the changed lines, not only the fringe |
| `nitpick-tree` | Toggle the review: the pane of changed files, and the diff beside it |
| `nitpick-pr` | Read a pull request in that pane without checking it out |
| `nitpick-patch` | Read a patch in that pane - what `git diff \| nitpick` calls |
| `nitpick-tree-range` | Read two revisions in that pane, neither one checked out |
| `nitpick-tree-visit-diff` | Reveal the line at point in the diff (`d` in the pane) |
| `nitpick-tree-toggle-follow` | Stop or resume the diff following the point (`f` in the pane) |
| `nitpick-tree-toggle-narrow` | Narrow the diff to the line at point, or widen it (`N` in the pane) |
| `nitpick-tree-fit-width` | Fit the pane to the longest line it draws (`w` in the pane) |
| `nitpick-tree-increase-width` | Widen the pane (`>` in the pane), `<` narrows it |
| `nitpick-diff-buffer-file` | The same diff for the file being visited, from anywhere |
| `nitpick-visit` | Open the file at point as the version the line belongs to (`RET`) |
| `nitpick-visit-other` | Open it as the other version (`S-RET`) |
| `nitpick-visit-pick` | Open it as a version picked by name (`C-u` on either key) |
| `nitpick-diff-visit-base-mode` | Let magit name the base side of a bare-revision diff |

## Binding

`nitpick-mode` is the default bindings, opt-in: it puts `nitpick-prefix-map`
(`c`, `l`, `s`, `f`, `b`, `H`, `t`, `p`, `r`, `d`) on `nitpick-keymap-prefix`,
which defaults to `C-c v`. So `C-c v c` comments, `C-c v l` opens it. Enable
`nitpick-forge-mode` as well to route Forge's approve / request-changes through
the batch submitter.

```elisp
(require 'nitpick)
(nitpick-mode 1)
(nitpick-forge-mode 1)
```

Set `nitpick-keymap-prefix` through Customize (or `setopt`) to move the prefix;
the old one is unbound for you. Set it to nil, or leave `nitpick-mode` off, and
nothing is bound - then bind `nitpick-prefix-map` wherever you like:

```elisp
(map! :leader :prefix "g"
      :desc "Review this pull request" :m "V" nitpick-prefix-map)
```

That is what dotless' Doom config does, so the review keys are `SPC g V` there
as well as `C-c v`: `SPC g V c` comments, `SPC g V l` opens the document.

Bind the map rather than its commands one by one, and a key the package gains
later arrives with it. A consumer with review commands of its own adds them to
the same map, so both prefixes agree - dotless puts the pull-request at point
on `w` and `P` that way. A `(LABEL . COMMAND)` cons is how the description
comes along; `lookup-key` still answers the command:

```elisp
(define-key nitpick-prefix-map "w" (cons "PR at point to a worktree" #'my-review-pr))
```

## What a comment lands on

Where the draft goes is `nitpick-draft-destination`; what it is *about* is the
same question either way, and `nitpick-comment` reads it from where it is
called:

- In a **file buffer**, the line at point, or the lines a region covers.
- In a **magit diff buffer** - `nitpick-diff-buffer-file`, the pane's `d`, any
  `magit-diff` - the hunk at point, or the part of it a region covers.

A hunk comments on its added lines, not on the context around them, so the
range the forge shows is the change itself. A hunk with only removals is
commented on the base side (`LEFT`), which is the only side those lines have;
a selection of nothing but context lines anchors on the context, which the
forge accepts because it is inside the diff.

Magit's status buffer is left out on purpose: its hunks are the worktree's
changes, not the PR's. Revision buffers too - a commit's new-side line numbers
are the PR head's only for the last commit on the branch. And a file with
uncommitted changes is refused, because the new side of the diff is the
worktree: edit it and the numbers stop being the PR's.

## Reviews as Org documents

The default destination. A review is one Org file, keyed by host, repository
and pull request number, and named for the branch as well so a directory of
them reads as something rather than as a column of numbers:

```
~/Documents/org/nitpick/github.com/dlvhdr/gh-dash/447-fix-table-widths.org
~/Documents/org/nitpick/git.gutimore.net/gutimore/dotless/99-nitpick-org.org
```

The branch becomes one path component: anything outside letters, digits, dot,
underscore and hyphen becomes a hyphen, runs collapse, and the ends are trimmed
so nothing starts with a dot. A head branch that names nothing leaves the
number alone.

A review is still *identified* by its number, not by its name. The document is
looked up as `<number>-*.org` or `<number>.org`, so a branch renamed mid-review
reuses the document it has rather than stranding it beside a new one, and a
document written before the name carried a branch keeps working.

The host rather than a forge name: which kind of forge it is can be worked out
from the host, and the host is never ambiguous. `nitpick-org-directory` moves
the tree.

Drafting is `org-capture`, not a composer of nitpick's own. The template is a
real entry in `org-capture-templates` - `nitpick-org-register-capture-template`
adds it, and dotless' Doom config calls that - so it appears in the capture menu
beside everything else and `C-c C-c`, `C-c C-k` and refiling behave as they do
anywhere. Two keys reach the same template: the capture menu, and
`nitpick-comment`, which binds `org-capture-entry` so no menu appears.

A comment is one entry:

```org
#+TITLE: Review of dlvhdr/gh-dash#447
#+NITPICK_HOST: github.com
#+NITPICK_REPO: dlvhdr/gh-dash
#+NITPICK_PR: 447
#+NITPICK_URL: https://github.com/dlvhdr/gh-dash/pull/447
#+NITPICK_BASE: main
#+NITPICK_HEAD: 9f2c1ab

* ui/table.go:120-124
:PROPERTIES:
:NITPICK_PATH:       ui/table.go
:NITPICK_START_LINE: 120
:NITPICK_LINE:       124
:NITPICK_SIDE:       RIGHT
:NITPICK_COMMIT:     9f2c1ab
:END:

#+begin_src go
	for _, row := range rows {
#+end_src

The prose comment.
```

The `src` block is data, not decoration. After a force-push the commit the
comment was written against may be unreachable, and searching for these lines
is then the only way to work out where the comment moved to. Do not replace it
with a link.

The keyword preamble is what a submit reads: `#+NITPICK_HOST:` picks the driver,
and the rest names the pull request to post to. There is no verdict keyword -
the verdict belongs to the act of publishing, not to the draft, so it is the
submit key.

`#+NITPICK_URL:` is the exception - nothing reads it. It is there to be pasted
somewhere, because `owner/name#number` is not a link and every forge spells the
path to one differently. `nitpick-forge-pr-url-formats` holds that spelling per
host; a host absent from it gets no URL line rather than one that 404s. A
document written before the keyword existed gains it the next time a comment is
captured into it.

Which pull request a capture belongs to is asked of
`nitpick-org-pr-context-functions` first, so a pane that already opened one is
believed. Failing that, the host and repository come from the remote's URL, and
the number from whichever client answers for that host, per
`nitpick-forge-pr-finders`:

| Host | How the number is found |
| --- | --- |
| github.com | `gh pr view`, or `gh pr list --head` from outside the checkout |
| Forgejo, Gitea, Codeberg | The API, over the token the driver already holds |
| gitlab.com | The API, over the token the driver already holds, reading the `iid` |

A host with no finder is not an error, and neither is a forge that cannot be
reached: nitpick asks for the number instead. Finding it is a convenience on the
way to drafting, and drafting has to work with the network down.

No forge CLI is used beyond `gh`. `tea` and `fj` are not installed here, and
either would be a second place holding the token the Forgejo driver already has.
`glab` is installed, and still not used: `glab mr list` takes no host, reading
one from the checkout or the environment, and glab withholds a token from the
environment unless the host is also in its own configuration file - a file no
module can write, because glab demands mode 0600 and keeps its own state in it.

Drafting against a host nitpick cannot submit to works, and says so once per
session rather than letting you find out at submit time.

## Posting a review document

`C-c C-e n` in a review document, the export dispatcher's own key, because
posting a review is an export and not a verb worth remembering separately. `p`
previews exactly what would be sent; the rest send it, one key per verdict:

| Key | Verdict |
| --- | --- |
| `s` | COMMENT - what a review is unless it says otherwise |
| `a` | APPROVE |
| `r` | REQUEST_CHANGES |

The document carries no verdict of its own: one keyword to edit before pressing
the one submit key was a step that only existed to be forgotten. So a review
whose comments block nothing is `a`, and the comments ride along with the
approval - a forge takes the verdict and the whole batch of threads in one
request. `#+NITPICK_SUBMITTED:` records which key sent it, and is what refuses
a second posting.

What the preview shows is the document read back: the pull request the keywords
name, the summary body, and one block per comment with its anchor and its
Markdown.

The prose of each comment is transcoded by a backend derived from `ox-md`, so
Org markup arrives as Markdown - `=draw()=` as `` `draw()` ``, `/always/` as
`*always*`. Two deliberate differences from `ox-md`:

- **No table of contents.** A comment is prose, not a document. `#+OPTIONS:
  toc:t` still overrides it.
- **Code blocks are fenced, with their language.** `ox-md` indents code, which
  every forge renders but which cannot name a language - and a GitHub
  suggestion has to be a ` ```suggestion ` block.
- **Paragraphs are unfilled.** A forge renders a single newline inside a comment
  as a line break, so prose filled at 80 columns arrives broken at every fill
  column. The document keeps its fill; what is posted is one line per paragraph.
  A blank line still separates paragraphs, and an explicit Org line break
  (`\\`) still breaks.

The quoted lines nitpick captured are *not* posted: the block carries
`#+attr_nitpick: :quote t`, and the backend drops exactly that one. The forge
already shows the diff, so repeating it helps nobody - but a code block *you*
wrote in the comment is kept, which is what makes suggestions work.

Posting lives in the dispatcher's action, never in a translator. A transcoder
with side effects would fire on every preview, and under async export it would
fire in another process - so the action is handed `ASYNC` as its first argument
and refuses it.

Anything the document does not name, it is refused for rather than guessed at: a
missing `#+NITPICK_HOST:`, `#+NITPICK_REPO:` or `#+NITPICK_PR:`.

### Which forge gets it

`#+NITPICK_HOST:` picks the driver out of `nitpick-forge-drivers`, an alist of
host to function. A driver takes the review and returns the URL of what it
posted. A host with no driver is an error, not a guess.

github.com posts in **one** `addPullRequestReview` mutation carrying every
thread and the event, so a review lands whole or not at all - rather than
half-posting if the network drops between two comments. The pull request's node
id and head are read from the forge by owner, name and number, so a review
document needs no worktree: it may have been written against a patch.

The commit the threads land on is the **forge's** head, not the
`#+NITPICK_HEAD:` the comments were written against. When those differ the
author has pushed, and the forge is no safety net: a line outside the new diff
is refused, but a line still inside it is accepted against whatever code now
sits at that number. So the submit path refuses outright when the document is
behind - see below.

Forgejo, Gitea and Codeberg share one API, and its create-review endpoint takes
the batch the same way, so they share a driver. Three differences from GitHub
worth knowing:

- The verdict is spelled `APPROVED` there, not `APPROVE`. The driver translates.
- A comment is anchored by `new_position` on the pull request's side or
  `old_position` on the base's, the other being zero. There is no range in that
  API, so **a range comment is posted on the line it ends at**.
- The token is `$FORGEJO_ACCESS_TOKEN`, or an `auth-source` entry for the host -
  the environment first, since that is how the token already reaches scripts
  here.

GitLab is the third driver, and the only one that cannot post a review in a
single request. Each comment is written as a **draft note**, invisible on the
merge request until published, and one `draft_notes/bulk_publish` then posts the
batch with the summary and the verdict together. So a failure part way leaves
drafts and no review, never half a review - and the next submit finds those
drafts, says how many there are, and offers to discard them. Further differences
from the other two:

- A project is one URL-encoded path segment, `group%2Fsub%2Fproject`, so a
  nested group works and the path is never split into owner and name.
- A position needs `base_sha`, `start_sha` and `head_sha` from the merge
  request's `diff_refs`, and the same GET supplies the head for the staleness
  check below.
- **An unchanged line needs both line numbers.** GitLab takes `new_line` alone
  for an added line and `old_line` alone for a removed one, but wants both for a
  line neither side changed - which is most of what a review anchored on the
  files on disk comments on. The driver reads the merge request's diff once and
  pairs the numbers itself; a file GitLab collapsed carries no diff text, so its
  comments go out on one side and the API decides.
- There is no range, so a range comment is posted on the line it ends at, as on
  Gitea.
- Approval is a separate `approve` request, and it belongs to an API an instance
  may not have licensed. It runs after the review is published, so a refusal is
  a message about a missing approval rather than an error about a review that
  did land. The verdict itself is already recorded: `reviewer_state` is
  `requested_changes` for REQUEST_CHANGES and `reviewed` otherwise.
- The token is `$GITLAB_TOKEN`, or an `auth-source` entry for the host.

Anything the API does not call success is an error carrying what it said. A
rejected review is never reported as a published one.

### Posting twice

Submitting writes `#+NITPICK_SUBMITTED:` into the preamble, with the time, the
verdict it went out with and the URL, and a document carrying it is refused.
Reading a finished review back cannot republish it. Delete that line to post again on purpose.

Submitting always asks first. A published review is not something a forge lets
you take back.

## When the author pushes

A review drafted offline goes stale: the lines each comment was anchored on have
moved, or stopped existing. `nitpick-rebase` sorts that out, on a worktree you
have already fetched to the new head.

Most of it is arithmetic:

- `git diff --name-status -M` follows a rename. Taken over the **whole tree** on
  purpose - limiting the pathspec to the old name hides the destination from
  rename detection, and git then reports the rename as a plain delete.
- `git blame --reverse <old>..<new> -L <s>,<e>` maps a range forward. It also
  answers the question that matters: it names the commit each line *last existed
  in*, so a line that comes back as anything but the new head is one the author
  has since rewritten or removed.

A comment whose lines all survived, and still sit in one run, is re-anchored
exactly - heading, properties and `NITPICK_COMMIT` - and the document is
re-pinned. Anything else is left exactly where it is and marked
`:NITPICK_DRIFT: stale`.

That is deliberate. Whether a comment on a line the author rewrote has been
*addressed*, or still stands against the new code, is a question about what the
comment says, not about line numbers. Guessing a line there would put a comment
on the wrong code, which is worse than leaving it stale.

The paired **`nitpick-rebase` agent skill** settles that residue - it ships
through `agentic/knowledge.nix`, so every harness here has it. Call it with the
document's path, the pull request's URL, its bare number, or nothing at all: a
number is read against the remote of the checkout you called it from, and with
nothing to go on it looks for the reviews that have stale comments. Both halves
are commands rather than elisp for it to retype:

```sh
nitpick --find 447                   # which document is this pull request's?
nitpick --rebase <document.org>      # the arithmetic, if nobody ran it
```

`--find` is the filesystem and `git remote get-url`, so it needs no daemon.
`--rebase` is `nitpick-rebase-file` over `emacsclient`, so the re-anchoring
lands in the Emacs already holding the document: it opens what is not open,
closes what it opened, refuses a buffer with unsaved changes, and never reaches
a prompt - a prompt in a daemon is a wedged daemon. It reads each
stale comment against the new diff and either re-pins it to lines it has read,
marks it `addressed`, or leaves it stale saying why. The `src` block is what it
searches by when the author force-pushed and the old commit is unreachable.

Three states, and what each means to a submit:

| `NITPICK_DRIFT` | Submitting |
| --- | --- |
| absent | Posted |
| `addressed` | Skipped, and counted in the preview - the author already dealt with it |
| `stale` | Refused, until it is re-pinned or the marker is cleared by hand |

`nitpick-drift-check` runs from the submit action, and **refuses** rather than
warns, on either of two counts: the document is behind the pull request's head,
or a comment is marked stale. Refusing is the point - an anchor from an older
commit is not reliably rejected by the forge. A line that still falls inside
the new diff is accepted there, against whatever code now sits at that number,
so an un-re-anchored review posts comments on the wrong lines and says nothing.

You do not have to remember any of this. Three things tell you:

- Opening a review document reports it, when `nitpick-drift-notify-mode` is on
  (dotless turns it on). One `git rev-parse` per review document opened, and
  silence when the document is current.
- `nitpick-list` (`SPC g V l`) reports it too, since that is the key that opens
  the review to read it back.
- Submitting refuses, naming the commit to re-anchor onto - and refuses again
  at the forge, against what the pull request is really on.

Two checks, because they answer different questions.

The **local** one compares `#+NITPICK_HEAD:` against the worktree's HEAD. It is
cheap and offline, so it is what runs on opening a document and early in a
submit. It is also only as current as your last fetch: if the author pushes and
you do not fetch, your checkout and the document still agree, and this check
stays quiet while the pull request has moved on.

The **forge** one closes that. Every driver calls
`nitpick-forge--require-current` as it publishes, with the head it reads from
the forge in the same breath, and refuses when the review was anchored on
another commit:

```
gutimore/dotless#9 is on bbbbbbb, the review on aaaaaaa: fetch, then `nitpick-rebase'
```

It lives inside the publish path on purpose. No driver can forget it, and there
is no window between checking and posting. It costs github.com nothing - the
query that fetches the pull request's node id returns its head alongside - and
Forgejo and GitLab one extra GET, on the one request that writes.

Because that check is authoritative, the local one never prompts for a worktree
during a submit. A document with no `#+NITPICK_WORKTREE:` is simply not checked
locally, rather than interrogating you about a checkout.

When either commit cannot be read, it asks instead of deciding. The document
names none, because it was written by hand rather than captured into; or the
forge answered without one, because an instance spells the field differently
than expected. Neither is evidence that the review is stale, so refusing
outright would let one unexpected API shape stop every review. Neither is a
check either, so passing in silence would pass it off as one:

```
Cannot tell whether gutimore/dotless#9 has moved (the forge did not say which
commit it is on).  Publish anyway? (yes or no)
```

A failed request is a different thing. A server that is down, a 404, a refused
token: each raises, and nothing is posted. This question is only for a request
that succeeded and came back without a commit.

The worktree is remembered in the document as `#+NITPICK_WORKTREE:` once named,
since a review document names a repository and not a checkout of it.

## The diff navigator

`nitpick-tree` opens a treemacs side pane holding only the files that differ
from the revision under review, nested by directory, and the diff of that
range beside it - what diffnav draws. Each line carries the file's status
marker and its line counts.

Moving in the pane narrows the diff to the file at point, or to the subtree of
the directory at point, so a review reads by walking the pane and a file
outside what the point covers is not on screen at all. `nitpick-tree-narrow`
turns that off and `N` toggles it, which is how the whole range is read
continuously. `nitpick-tree-follow` stops the diff following the point at all,
`f` toggles that, and `d` is then how a diff is asked for.

Keys in the pane: `RET` hands the point to the diff, where magit's own keys
read it and `nitpick-comment` comments on it. `o` opens the real file, where
diff-hl has already painted the same revision's changes.

`j` in that diff steps back to the pane, the way `l` stepped into it, so the
two are walked with one pair of keys - the pane and the diff beside it are
what diffnav calls its panels, and they switch the same way there. `C-w` does
it too, from either side.

Opening a file leaves the review: the pane and the diff leave the frame to the
file, which is an ordinary buffer with ordinary keys - `q` there is whatever
`q` is everywhere else. `nitpick-tree` puts the review back as it was, on the
line the point was on and with the same diff beside it, so reading, fixing and
reading on is one key each way.

`q`, from either the pane or its diff, is the other way out: it gives the
frame back, widens the diff and turns the pane's painting off. The pane is
buried rather than killed, the way magit buries its own buffers, so
`nitpick-tree` opens that same review again on the line it was left on - in
the repository it was read from. Anywhere else the key reads the repository
you are in, and `C-u` always asks for a new review.

Opening takes the frame and `q` gives it back, the way magit's status buffer
does - the pane and its diff want the frame to themselves. `nitpick-tree-full-frame`
turns that off.

The pane is resizable, which a treemacs buffer is not: `treemacs-mode` locks
its windows at `treemacs-width`, and a review is read by the length of its
names, so the pane unlocks itself. `w` fits it to the longest line it draws,
capped at half the frame; `>` and `<` resize it by
`nitpick-tree-width-increment`, with a numeric prefix as a multiplier; and the
mouse and `C-x }` work on it like any other window. treemacs' own width keys
cannot do this - they resize `treemacs-get-local-window`, which is the file
tree, not the pane.

A width given by hand sticks: it is what the pane comes back at, through
every refresh and every later review, because a reused window is resized to
the width the display asked for. `nitpick-tree-width` is the width to open at
before anything is resized, and nil follows `treemacs-width`.

The revision is the one this worktree last picked, through
`nitpick-diff-hl-set-base` or through checking out a PR's worktree, and failing
that the nearest ancestor branch (below). `C-u` asks for another, and is also
how the pane is pointed somewhere new.

A worktree with no base yet also gets pointed at that revision, so the files
opened from the pane paint the same changes the pane lists - one keystroke
instead of `nitpick-diff-hl-set-base` first. A base already picked is left
alone, and `nitpick-tree-set-base` turns this off.

Those changes are drawn as whole lines, not fringe marks alone: opening the
pane turns on `nitpick-diff-hl-line-mode`, and a file opened from it gets
`diff-hl-mode` buffer-locally if it was off, since otherwise there is nothing
to paint. `nitpick-tree-paint-lines` turns both off. Nothing happens without
diff-hl loaded - the line mode reads its highlight slots as it starts.

Calling it again closes the pane and undoes the painting it turned on - one
key for both directions. A painting you turned on yourself with
`nitpick-diff-hl-line-mode` is yours and survives; so does the base, which is
the revision under review rather than a way of drawing it. The pane buffer is
buried with its window, so the review it holds can come back.

`C-u` always opens, so it is also how an open pane is pointed somewhere new,
and `q` in the pane closes it the same way the toggle does - treemacs' own `q`
would bury the pane and leave the painting on.

`r` re-reads the diff; committing, staging and unstaging redraw it too,
because git gives no notification of its own and a pane of a diff goes stale
exactly when the diff does.

What a line says:

- `M` is left off, since most of a review is modifications and the counts
  already say the file changed. `A`, `D`, `R`, `?` get their letter.
- A rename names where it came from: the marker says it moved, only the old
  path says what it was.
- A binary file says `bin`. git diffs it without ever saying by how much.
- An untracked file is listed with `?`, and its counts are the pane's own:
  git has no version of it to diff, so every line of it is counted as added.
  It is not part of `git diff`, so the forge will not show it either - but a
  file you forgot to add is the one most worth seeing before you submit. Set
  `nitpick-tree-show-untracked` to nil for only what the forge sees.
- A directory carries its whole subtree's counts, so a folded one still says
  how much is under it and where the bulk of a review is.
- A chain of directories holding nothing but each other is drawn as one line
  (`nix/pkgs/emacs`). treemacs does this for real directories through
  `treemacs-collapse-dirs`; an extension has to do its own, so this one has
  `nitpick-tree-collapse-dirs`.

A deleted file has nothing on disk to open, so it opens from the revision
instead - the read-only blob magit would show.

### Two keys: now and before

A diff position names a file and a line on two sides. The keystroke names
which side to open - nothing is inferred from where the cursor sits:

- **`RET`** (`nitpick-visit`) opens the version the line at point belongs to.
- **`S-RET`** (`nitpick-visit-other`) opens the other one.
- In the pane the same pair is **`o`** and **`O`**.

So the pair is total: no hunk shape can put a version out of reach, which is
what `magit-diff-visit-file` alone cannot promise - on a hunk of nothing but
additions it has no removed line to stand on, and its escape hatch
(`magit-diff-visit-worktree-file`) is the worktree rather than the other side.

| Where the point is | `RET` / `o` | `S-RET` / `O` |
| --- | --- | --- |
| Pane, file node | worktree, at its first change | base blob, at its first change |
| Pane, deleted file | base blob | base blob |
| Pane, new or untracked file | worktree | worktree |
| Pane, directory | expand / collapse | nothing to open |
| Diff, file heading | worktree, first change | base blob, first change |
| Diff, context line | worktree, that line | base blob, same line |
| Diff, added line | worktree, that line | base blob, the insertion point |
| Diff, removed line | base blob, that line | worktree, the line now there |
| Diff, hunk of only deletions | base blob, that line | worktree, the removal point |
| Diff, hunk of only additions | worktree, that line | base blob, the insertion point |
| Combined diff, context line | worktree, that line | the base of the conflict |
| Combined diff, a parent's line | that parent, its own line | worktree, with the markers |
| Combined diff, marker line | worktree, that line | the base of the conflict |
| Untracked preview | the file | the file |

Two rules behind the table:

- **A line belongs to the version its column says it does.** An added line is
  in the worktree, a removed one in the base, a context line in both - where
  the worktree wins, since that is the file you edit. A combined diff carries
  one column per parent, and a line is the other side of the parent whose
  column differs from the rest.
- **A side the file has no version in opens the side it has, and says so.**
  The base of a file this review added, the worktree of one it deleted:
  the key still opens something, and the echo area says which and why.

Outside a hunk - a file heading, a pane node - no line belongs anywhere, so
both keys land on the file's first change.

With a prefix argument either key picks the version by name instead, which is
the way to the ones no line belongs to: the base of a conflict, or the parent a
line is not marked against.

### Two views of the same change

The diff is what the pane navigates; `o` opens a file. They answer different
questions and neither replaces the other:

- The **file** is where LSP works, where jump-to-definition and the type
  errors live, and where you fix what the review turns up. Both views take a
  comment; only the file takes one on a line the diff never showed.
- The **file** opens in the window last used, reusing the one already showing
  it if there is one - never a split. `display-buffer` splits here, because a
  side window can show nothing but the pane, so it makes room rather than
  reuse.
- The **diff** is the reading view - before and after together, removals as
  text, unchanged context folded away. A directory reveals its subtree, so a
  collapsed `nix/pkgs/emacs` reads as one diff.

One magit buffer holds the whole range - `git diff` against the pane's own
revision, with your saved magit diff arguments - and a node is revealed by
narrowing to the span its sections cover. So following the point costs a
`narrow-to-region` and nothing is spawned per keystroke. Widened with `N`, the
same buffer reads continuously: the file before and the file after are a
scroll away.

### Narrowing, and what diffnav does instead

git orders a diff by path, so a directory's files are one run of the file
sections in that buffer - which is the whole trick: the span from the first to
the last is what the window is narrowed to.

diffnav arrives at the same picture from the other end. It parses the diff
once into file objects, sorts them itself, hangs them off the tree, and for a
directory re-serializes that subtree's objects back into patch text and runs
`delta` over it again, caching the result per node. Ordering never comes into
it, and nothing is narrowed.

The cost of leaning on the order is rename detection, which can place a file
outside its own directory's run. Emacs narrows to one region and a hole in it
would hide a file the review has to read, so a subtree the diff holds out of
order is scrolled to instead, exactly as it was before narrowing existed.

An untracked file is in no range diff, since git holds no version of it to
compare against, so it gets a `diff-mode` buffer of its own: `git diff
--no-index` against `/dev/null`, all additions.

`nitpick-diff-buffer-file` is the same diff for the file being visited rather
than the one at point, so a file reached any other way still reads as a diff.
diff-hl's own `diff-hl-diff-reference-goto-hunk` compares the same two things
and renders a `vc-diff` buffer instead of a magit one.

### What the two keys stand on

Three magit details, each measured rather than assumed:

- `magit-diff-visit--sides` works the sides out of the range its buffer holds,
  and `magit-split-range` answers nil for a range with no separator in it - a
  bare revision against the worktree, which is every diff nitpick opens. Both
  sides then came out as the worktree. `nitpick-diff-visit-base-mode` fills in
  that one pair and leaves every shape magit resolves itself alone.
- A combined diff keeps its per-parent ranges in the hunk's `from-range` slot
  and leaves `from-ranges` - which magit's own line counting reads - empty, so
  the per-parent line numbers are counted here instead.
- `magit-find-file-noselect` answers an index stage with an empty buffer: it
  inserts by the revision of the buffer it made, and a stage is not one. A
  conflict's three sides are read directly, into read-only buffers named the
  way magit names a blob's.

`r` re-reads the diff, and `g` does too outside evil, in place of treemacs'
`treemacs-refresh` - which redraws the nodes the pane already holds and
reports success without asking git anything. Fine for a file tree, wrong for a
snapshot of a diff. `g` is left alone under evil, where it is a prefix and
taking it would cost `gg`.

`d` is `treemacs-delete-file` in a file tree, and dead under evil, whose
motion state binds every plain letter to `undefined`. The pane shadows it
either way, through `nitpick-tree-mode-map` - which also means evil users need
an auxiliary map for the key to be seen at all:

```elisp
(after! treemacs-evil
  (evil-define-key 'treemacs nitpick-tree-mode-map
    (kbd "d") #'nitpick-tree-visit-diff
    (kbd "o") #'nitpick-tree-visit
    (kbd "O") #'nitpick-tree-visit-other
    (kbd "f") #'nitpick-tree-toggle-follow
    (kbd "N") #'nitpick-tree-toggle-narrow
    (kbd "r") #'nitpick-tree-refresh
    (kbd ">") #'nitpick-tree-increase-width
    (kbd "<") #'nitpick-tree-decrease-width
    (kbd "w") #'nitpick-tree-fit-width))
```

`o` is treemacs' prefix for opening a node in a split. Here the other window
is the diff, so the pane takes `o` for the file itself. `N` rather than `n`
for the narrowing toggle: `n` is `treemacs-next-line`, which is how the pane
is walked.

The diff's own two keys go in magit's section maps, which are text-property
keymaps and so outrank any minor mode's - there is nowhere else to say it:

```elisp
(defun my/nitpick-visit-keys ()
  (dolist (map (list magit-file-section-map magit-hunk-section-map))
    (define-key map (kbd "RET") #'nitpick-visit)
    (define-key map (kbd "S-<return>") #'nitpick-visit-other)))
(after! magit (my/nitpick-visit-keys))
(after! evil-collection-magit (my/nitpick-visit-keys))
```

Twice, because `evil-collection-magit` points `RET` at
`magit-diff-visit-worktree-file` when it loads, and whichever of the two loads
last has the say.

treemacs is needed at run time only, and the command loads it. Its extension
API is macros, which a build without treemacs in scope could not compile -
and putting treemacs in scope would shadow the copy the user's Emacs installs.
So the node-type declaration is held as data and evaluated the first time the
command runs, the same way nitpick waits for diff-hl before advising it.
Everything that declaration calls is an ordinary byte-compiled function.

One pane, re-rendered per project, the way treemacs shows one tree. It sits in
slot 1 of treemacs' own side, so it sits alongside a treemacs tree rather than
replacing it.

## Reading a diff on standard input

```sh
git diff | nitpick
git diff origin/master... | nitpick
gh pr diff 42 | nitpick
nitpick some.patch
```

`nitpick` is a shell front end, in `nix/pkgs/nitpick-cli`. Emacs has no
standard input to pipe into - the daemon is already up, and a pipe cannot be
handed to it - so the diff is spooled to a file and the running Emacs is told
to read it: `nitpick-patch`, which opens the pane on the patch. One spool file
per repository, overwritten by the next read, so a second pipe refreshes the
pane that is already up instead of leaving a trail of them.

A patch holds the changes. What it does not hold is the files, and what it does
not say is the revision it was taken against, so a source declares what it can
answer for:

- **The worktree it was piped out of.** `git rev-parse --show-toplevel` where
  the pipe was typed, which is the new side of every change the patch names. So
  `o` in the pane and `RET` on a hunk open the files themselves - editable, with
  their LSP, painted by diff-hl. The pane carries that as the `:sides` sentinel
  `nitpick-visit` already reads for the worktree, which is also what keeps it
  from asking for a checkout it does not need.
- **No base side.** A patch does not name the revision it was taken against,
  and the index it usually was taken against is not addressable. So `S-RET` and
  `O` fall back to the file itself and say why, rather than guessing at `HEAD`.
- **No comments.** A thread is anchored on a pull request's head commit;
  `nitpick-comment` says so rather than failing at the forge.

Piped from outside a repository the patch is the whole review: it reads, it
narrows, and opening a file says there is none. The pane is keyed under
`nitpick-patch-directory` then - no such directory is written to, the pane only
needs an absolute prefix for its nodes.

The daemon is probed, never started: a ping that goes unanswered means a wedged
Emacs as often as a missing one, and restarting the editor someone is working
in is not a thing a `git diff` should do.

## A patch as magit's own sections

`nitpick-patch` is also what `nitpick-pr` is built on, and this is the half they
share. The patch becomes magit sections rather than text: `magit-diff-wash-diffs`
only ever reads the buffer in front of it, so inserting the patch and washing it
in place produces exactly the sections `git diff` would have, and the pane
narrows to them as usual. Two details make that work:

- magit passes `--no-prefix` to every diff it runs, while git and the forges
  serve `a/` and `b/`. Left in, every file reads as a rename of itself, so the
  prefixes are stripped from the headers first - headers only, since a patch of
  a patch has lines inside its hunks that look like headers.
- A patch buffer refreshes by re-washing the patch, not by running `git diff`,
  which it has no repository for. That is a major mode of its own
  (`nitpick-patch-mode`), because `magit-refresh-buffer` derives the refresh
  function from the mode's name.

The pane's file list is read back out of those sections - status from the kept
header, the rename source from the section, the counts by walking the hunks -
rather than from a second parse of the patch, so the pane and the diff cannot
disagree. The counts match `git apply --numstat` file for file.

## Reading a PR without checking it out

`nitpick-pr` takes a pull request - its URL, `owner/repo#number`, or a bare
number for the repo at hand - and opens the forge's own diff of it in the pane.
`gh pr diff <url> | nitpick` reads the same patch; what naming the pull request
adds is the forge - the checkout below, and the comments a review is for.

From a terminal that is `nitpick --pr`, which is what `e` in gh-dash and
tea-dash reaches through `pr-nitpick`:

```sh
nitpick --pr dlvhdr/gh-dash#447
nitpick --pr https://github.com/dlvhdr/gh-dash/pull/447
nitpick --pr 42
```

Same spellings, and a bare number means a pull request of the repository the
command was run in - the shell's, not whatever buffer the daemon is sitting on.

The patch itself comes from `gh pr diff`, so this route is GitHub's. For a
Gitea, Forgejo or Codeberg PR, `pr-nitpick` checks it out with `git pr` first
and opens the pane on that worktree instead:

```sh
nitpick --review <dir> --base origin/main...
```

Which is `nitpick-tree` with both arguments given, so nothing is asked and no
forge is involved - the files are real, and what the pane lists is what the
branch changed since it left its base. Comments still need a pull request the
`gh` CLI can answer for (dotless #99).

What a patch has no answer for is the files. `o` in the pane and `RET` on a
hunk are the questions that need them, so they are what checks the PR out:
`git pr`, which finds the clone the URL names, fetches `refs/pull/N/head` and
leaves it in a sibling worktree - run with its stdout captured, which is what
keeps it a path emitter instead of also building a multiplexer session and an
editor workspace. It fetches, so it runs asynchronously.

The pane is then re-read from git in that worktree and lands on the file that
asked for it. Not handed the patch: `gh pr diff` is a three-dot diff and the
pane resolves its own base, so re-reading is what keeps the line numbers and
the sections consistent. From there the review is the full one - real files on
both sides, diff-hl painting them, `nitpick-comment` able to anchor a thread.
Until then `nitpick-comment` says so rather than failing at the forge.

### Making the checkout a project

A worktree is files on disk and nothing more. What makes it answerable - the
project indexed, a language server given its root - is the editor's to decide,
so `nitpick-pr-checkout-functions` is called with the worktree as it lands,
once per checkout, before the pane is re-read from it:

```elisp
(add-hook 'nitpick-pr-checkout-functions #'my-register-worktree)
```

It matters because a review is read, not only diffed: without a language
server rooted there, a changed function has no callers to jump to, which is
the question a diff cannot answer. dotless' Doom config adds the worktree as
a projectile project and an lsp workspace folder.

### A repository you do not have

`git pr` adds a worktree to a clone you already have, so a PR of a repository
that is not on disk used to fail at that first `o`. `nitpick-pr-clone` decides
when to make the clone instead:

| Value | When the clone is made |
| --- | --- |
| `prefetch` (default) | As the pane opens, in the background, at the same time as the patch is fetched |
| `on-demand` | At the first `o` |
| `nil` | Never - `o` reports that there is no clone |

Prefetching is what buys the time: on a 58 MB repository the pane is up in
1.2 s and the bare clone takes about 7.5 s over ssh (3 s over https), so the
clone is usually well under way, and often done, by the time a file is asked
for. Ask sooner and nothing blocks and nothing fails - the visit joins the
clone already running, says how far it has got, and opens the file when it
lands:

```
nitpick-pr: cloning dlvhdr/gh-dash#447 - Receiving objects:  10% (754/7540) - will open ui/components/reposection/commands.go when it lands
```

One job per pull request, so a second `o` joins the first rather than starting
a second `git pr`. The progress is read out of the job's stderr buffer when
asked for - the last `\r`-separated chunk of it, which is how git writes a
percentage - so there is no filter and no state to keep.

`nitpick-pr-clone-directory` says where clones go, as
`<directory>/<owner>/<repo>` with the bare repository at `<repo>/.git` - the
layout `git pr` looks in, so a repository is cloned once however the next
review reaches it. Worktrees land beside it, so point this at somewhere you
keep work if you mean to contribute to what you review. Unset, `git pr` keeps
them under `$XDG_CACHE_HOME/git-pr/clones`: disposable, `rm -rf` is the
cleanup, and nothing prunes them for you.

Not `/tmp`, deliberately: `systemd-tmpfiles` deletes files *inside* it by age,
which does not remove a stale clone but hollows one out - and the next run
finds something that looks like a clone and is broken.

The clone is a full one (`--bare --no-tags`), not a partial one, so the review
works offline afterwards and no visit waits on a blob fetch.

The protocol follows what the repository is, because the two differ in both
directions:

| Repository | Cloned over | Why |
| --- | --- | --- |
| Public | `https` | Faster: GitHub's ssh front end hands out about half the bandwidth of its http one on identical packs (14-16 vs 23-34 MiB/s measured), plus a second of handshake |
| Private | `ssh` | The only authentication a background clone has - `https` wants a username typed, and a credential helper is not a given |
| Forge that cannot be asked | `ssh` | Right either way, at the cost of speed |

GitHub is asked through `gh api repos/<owner>/<repo> --jq .private`, one call
and only when something is actually being cloned. Any other forge, no `gh`, no
answer - ssh. `GIT_PR_CLONE_PROTOCOL=https|ssh` forces one, whatever the
repository is.

Either way the clone cannot sit waiting for an answer: it runs with
`GIT_TERMINAL_PROMPT=0` and ssh's `BatchMode=yes`, so a locked key or a host
nobody has confirmed yet comes back as an error instead of a hang. A clone that
fails leaves nothing behind - git's partial `.git` included, which would
otherwise be found by the next run and mistaken for a clone.

The same flags are there in the terminal: `git pr --clone <url>` clones when
there is no clone, `git pr --clone-only <url>` stops once there is one and
prints it, and `--clone-root <dir>` / `GIT_PR_CLONE_ROOT` moves them. `pr-diff` and `pr-review`, the gh-dash keys, check out
first because diffnav and octo both resolve files against the checkout they
were started from.

## Reading two revisions

`nitpick-tree-range` opens the pane on a range instead of on your worktree,
for reading work that is not yours without moving your own checkout. It takes
what magit's range reader takes: `A..B` compares the two endpoints, `A...B`
compares B against the merge base, and a bare revision is the ordinary review
of the worktree, so that is what it opens instead.

It is the same patch source `nitpick-patch` and `nitpick-pr` use, with two
differences. The diff
is magit's own `git diff A..B`, which costs nothing new. And there is nothing
to check out: both sides are already in the object database, so `o` opens each
side as the read-only blob git holds, through the same `magit-find-file-noselect`
the base side of a normal review uses. The sides come from `magit-split-range`,
which resolves a three-dot range to its merge base once, so the blobs and the
diff agree on what `A...B` means.

What a range cannot give is the worktree. No editing, no LSP, and no diff-hl
painting of what is on screen, since neither side is on disk. `nitpick-comment`
needs a pull request, which a range is not. The pane, the tree, narrowing, `f`,
`d`, `N` and `RET` all work as usual.

## Whole-line highlighting

Two decisions, one each:

- **What is compared.** `nitpick-diff-hl-set-base` asks for a revision and
  diffs the project against it: a local branch, a remote-tracking ref like
  `origin/master`, a tag, a sha. It is used as picked, so `master` and
  `origin/master` are different answers. Pick `HEAD` for the usual view of
  your own uncommitted edits. Checking out a PR worktree sets it to the PR's
  base as the remote has it, and each worktree's last answer is what the
  prompt suggests next time.

  Nothing answered yet, the base is **inferred from the commit graph**: of
  every local branch, the one whose merge base sits closest to HEAD, with
  `...` appended. That is the branch HEAD left last, so a stack resolves to
  its parent - the parent's own tip *is* that merge base - and everything else
  to the default branch. Two rules keep it honest: a branch already merged into
  the default branch is not a candidate (a fast-forward merge leaves its tip
  exactly on your fork point, where it would otherwise outrank the default
  branch on nothing but its name), and the default branch wins a tie. On the
  default branch itself, or a detached HEAD, nothing is inferred.

  The order is: this worktree's last answer, the open PR's base, the graph,
  then the default branch as the remote has it. The forge comes first because
  it knows the answer where the graph only has evidence for it; the graph comes
  before the remote's default branch because it is right about a stack, and
  because a remote-tracking ref is only as current as the last fetch.

  The comparison is `git diff <revision>`, against its tip, so it agrees with
  magit's diff of the same revision. A trailing `...` asks for the merge base
  instead, as in git: `master` is every line that differs from master now,
  `master...` is only what this branch changed since it left master - the
  forge's "Files changed". diff-hl is pointed at the revision rather than a
  resolved sha, so a branch that moves is followed.
- **How it is drawn.** `nitpick-diff-hl-line-mode` paints the changed lines
  with a background, which reads better than fringe marks alone on a big diff.
  It is global and independent: the command above never touches it.

There is no on and off, because a base is not a state to be in - it is a
revision, and `HEAD` is one of the revisions you can pick. So nitpick keeps no
belief about whether a view is active, and nothing of its own can disagree
with what diff-hl is showing. A reference you set yourself with
`diff-hl-set-reference-rev` is equally yours; nitpick neither reads it nor
clears it.

What diff-hl draws with a base other than `HEAD` is two sets of hunks: the
commits between that base and HEAD, drawn through
`diff-hl-highlight-reference-function`, and your uncommitted edits on top,
drawn the usual way. One base, two sets - the edit cue never goes away.

The mode swaps both of diff-hl's highlight slots - `diff-hl-highlight-function` for
working-tree changes and `diff-hl-highlight-reference-function` for changes
against the reference revision. A PR's own lines come through the second, so
swapping only the first leaves them bare. Whatever the slots held still runs,
so the fringe or margin marks stay, and the mode puts them back when off.

Three things shape the result:

- The faces must set `:extend t`, or the background stops at end-of-line and
  the diff block looks like a bar chart of line lengths.
- `delete` lines are deliberately not painted: diff-hl's overlay for a removal
  sits on the line *after* the removed text, which the PR never touched. The
  fringe mark still shows it. Add a `delete` entry to
  `nitpick-diff-hl-line-faces` to override.
- `nitpick-diff-hl-line-priority` is -60, below `hl-line`'s -50, so the cursor
  line keeps its own colour. Raise it above -50 to let the diff colour win.

## Tests

ERT, run in `checkPhase` on every build:

```
nix build .#nitpick
```

To run them against a checkout:

```
emacs --batch -L . -l ert -l nitpick.el -l test/nitpick-test.el \
      -f ert-run-tests-batch-and-exit
```

The suite is hermetic: no network, no `gh`, no magit. `test/nitpick-test.el`
replaces the forge with stubs that record what would have been sent and reply
with canned JSON.

What that cannot cover is the pane itself, which needs real magit and treemacs.
For that, put every `~/.config/emacs/.local/straight/build-*/` directory on the
`load-path` of a `-Q --batch` Emacs and drive the commands in a scratch
repository. Delete stale `.elc` first: Emacs loads the older byte-compiled file
and only warns.
