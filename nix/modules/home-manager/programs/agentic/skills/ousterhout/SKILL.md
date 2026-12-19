---
name: ousterhout
description: Read back the recorded learning tips (nits) and apply the ones that bear on the code just changed. Invoked only as `/ousterhout [target]`.
disable-model-invocation: true
argument-hint: [plan | PR number | commit range | path]
---

Apply the user's own recorded preferences to the change at hand.

The tips live in the org file `nit` writes (`nit path`). They are this user's
taste, recorded by the `nit` skill over many sessions. They are not general
advice, and nothing loads them automatically - this skill is the only thing that
brings them into a session. It runs when the user asks for it, never on its own.

## Target

- **No argument**: the branch diff against its merge-base with the default
  branch, plus uncommitted and untracked changes.
- **`plan`**: the plan or design in this conversation, before any code exists.
  Cheapest place to apply a tip, and the only one where a tip can still change
  the shape of the work rather than tidy it.
- **A PR number, a commit range, or a path**: that target.

Never code the change does not touch. A tip recorded today does not license
rewriting a file from 2024.

## Procedure

1. **See what the target touches** - `git diff --stat` against the merge-base,
   plus untracked files. For `plan`, the files the plan names.
2. **List the domains** with `nit domains`, and pick the ones that bear on those
   files. Match by language and by area, not by filename. A change to a Nix
   module is `Nix`; prose in a README is whatever domain covers writing.
3. **Load only those**, one call each:

   ```bash
   nit list --domain Nix
   ```

   Filter further with `--tag` when a domain is large. Read whole entries, not
   titles: the body carries the bad/good pair that says what the rule means.
4. **Check each tip, then check its exclusion.** A `- Not when:` line is the
   user's own statement of where the rule stops. Check the rule against the
   target; if it matches, check the exclusion before you report anything. Most
   tips will not apply - that is the normal case, not a failure.
5. **Apply what applies.** Make the edits. Keep behaviour identical: this is a
   taste pass, not a bug hunt and not a redesign. If a tip cannot be honoured
   without changing behaviour, leave the code and say why.
6. **Verify.** Run whatever the repo runs - the build, the tests, the linter. A
   taste edit that breaks the build is worse than the code it replaced.
7. **Report** as a list ordered by how much each edit simplifies the code:

   ```
   n7  Name overlay packages by callPackage  -  nix/overlays/default.nix:595
       moved the inline derivation into nix/pkgs/nit
   ```

   Always quote the id: it is what the user names a tip by. Then one line per
   tip that matched but you chose not to act on, with the reason. Say plainly
   when nothing applied - do not invent work to look busy.

## When a tip fires on code it was never about

That is the tip being too broad, not the code being wrong. Say so, and offer to
narrow it:

```bash
nit tighten n7 --not-when "the derivation is a one-line alias nothing else calls"
```

Only on the user's word - `tighten` rewrites their file. A tip that keeps
needing exclusions is two tips; say that rather than stacking qualifiers.

## This is not a general cleanup

`/simplify` and `/code-review` cover common practice. This skill covers only
what is written in the file. If you spot something bad that no tip names, raise
it in a sentence; do not fix it here, and do not record it as a nit on the
user's behalf unless they ask.

## When the file is empty

`nit domains` printing nothing means no tips exist yet. Say so and stop. Do not
substitute your own judgement for the file's contents.
