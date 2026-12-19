---
name: ousterhout
description: Read back the recorded learning tips (nits) and apply the ones that bear on the code just changed. Use when the user says "ousterhout", "/ousterhout", "apply the nits", "check against my nits", or asks for the change to be reworked to their taste. Run it before handing work back when the user has recorded tips for the languages touched.
---

Apply the user's own recorded preferences to the change at hand.

The tips live in the org file `nit` writes (`nit path`). They are this user's
taste, recorded by the `nit` skill over many sessions. They are not general
advice, and nothing loads them automatically - this skill is the only thing that
brings them into a session.

## Scope

**The current change only.** The diff, or the files the user named. Never
refactor code the change does not touch: a tip recorded today does not license
rewriting a file from 2024.

## Procedure

1. **See what the diff touches** - `git diff --stat` plus the untracked files, if
   the user has not named files.
2. **List the domains** with `nit domains`, and pick the ones that bear on those
   files. Match by language and by area, not by filename. A change to a Nix
   module is `Nix`; prose in a README is whatever domain covers writing.
3. **Load only those**, one call each:

   ```bash
   nit list --domain Nix
   ```

   Filter further with `--tag` when a domain is large. Read whole entries, not
   titles: the body carries the bad/good pair that says what the rule means.
4. **Check each tip against the diff.** For every tip, decide: does this code
   break it? Most will not apply - that is the normal case, not a failure.
5. **Apply what applies.** Make the edits. Keep behaviour identical: this is a
   taste pass, not a bug hunt and not a redesign. If a tip cannot be honoured
   without changing behaviour, leave the code and say why.
6. **Verify.** Run whatever the repo runs - the build, the tests, the linter. A
   taste edit that breaks the build is worse than the code it replaced.
7. **Report** as a short list: tip title, what changed. Then one line for tips
   that applied but you chose not to act on, with the reason. Say plainly when
   no tip applied - do not invent work to look busy.

## This is not a general cleanup

`/simplify` and `/code-review` cover common practice. This skill covers only
what is written in the file. If you spot something bad that no tip names, raise
it in a sentence; do not fix it here, and do not record it as a nit on the
user's behalf unless they ask.

## When the file is empty

`nit domains` printing nothing means no tips exist yet. Say so and stop. Do not
substitute your own judgement for the file's contents.
