---
name: nit
description: Record a durable learning tip about how code should be written, so the correction survives this session and reaches every other agent. Use when the user says "nit", "/nit", "record this", "remember this for next time", "don't write it like that", "this could be simpler", or corrects a pattern rather than a bug. Also use when the user rejects code that worked but reads badly.
---

Turn one correction into a tip that outlives the session.

The user has just objected to how something is expressed - not to a bug. That
objection is cheap to lose and expensive to rediscover, so write it down where
every agent and the user's own Emacs can read it: `nit`, which stores tips in an
org file (see `nit path`).

## Procedure

1. **Name the rule.** One imperative line, under 80 characters, that a future
   agent can act on without the surrounding conversation. "Name overlay
   packages by callPackage" - not "we discussed overlay style".
2. **Pick the domain**, from `nit domains`. Reuse an existing heading; a new one
   is only for a language or area the file has none for yet. Twelve near
   synonyms make `ousterhout` useless.
3. **Check it is new** with `nit search <word>` against a distinctive word from
   the rule. If a tip already covers it, sharpen that entry by hand with
   `nit edit` rather than adding a second one. `nit add` refuses an exact title
   twice, but it cannot spot a paraphrase.
4. **Name the case it does not cover.** The user's objection came with a
   boundary, even when they did not say it out loud: the shape they are
   rejecting is fine somewhere. Write that down as `--not-when`. A tip with no
   exclusion fires on code it was never about, and `ousterhout` has nothing to
   check it against. Ask for the boundary if you cannot infer it.
5. **Write it:**

   ```bash
   nit add --domain Nix --tags overlay,flake \
     --title "Name overlay packages by callPackage" \
     --not-when "the derivation is a one-line alias nothing else calls" <<'TIP'
   Inline a derivation in the overlay and nothing can build it alone.

   Bad: ~nit = writeShellApplication { ... };~ in =overlays/default.nix=.
   Good: ~nit = final.callPackage ./../pkgs/nit { };~
   TIP
   ```

   The body is optional and org-formatted: `=code=` for literals, `~code~` for
   inline snippets, `#+begin_src` blocks for anything longer than a line.
6. **Confirm in one line** - the id `nit` printed, the title, and the domain.
   Do not reprint the tip.

## What earns a tip

A tip has to generalise. Record it when the correction would apply again in a
different file next month.

- Record: a pattern the user prefers, an API they want reached for, a shape they
  find clearer, a trap in this toolchain.
- Skip: a one-off fact about this repo (that belongs in its `CLAUDE.md` /
  `AGENTS.md`), a bug fix, a task note, or anything already covered by the
  global rules.

## Ids

Every tip gets a stable `n<N>`. It is how `ousterhout` reports a hit and how the
user names a tip to change or drop, so quote it whenever you mention a tip. Ids
are never reused, titles are not stable - the user rewords them in Emacs. Tips
typed in by hand have no id until `nit reindex` runs.

## Keep tips short

A tip nobody rereads is a tip that does nothing. Aim for a title plus two or
three lines. `nit` warns past 1500 characters in a body; treat that as the far
limit, not the target. If a tip needs more, it is really two tips or a rule.

## When a tip has earned promotion

A tip that keeps applying across domains is no longer a tip - it is a rule, and
rules belong in dotless' `agentic/rules/`, which every harness loads on every
turn. Say so when you notice it; do not edit dotless as part of recording a nit.
