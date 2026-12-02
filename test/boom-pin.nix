# Proves the Doom revision reaches the script that clones it. The pin travels
# flake input -> overlay -> package argument -> exported variable, and a break
# anywhere in that chain is silent: boom would fall back to nothing and clone
# whatever `git fetch ""` resolves to.
{
  inputs,
  self,
  pkgs,
}:

let
  rev = inputs.doomemacs.rev;
in
# A short rev or a branch name would still clone, just not reproducibly.
assert builtins.match "[0-9a-f]{40}" rev != null;
# The package must agree with the input, not carry its own copy.
assert pkgs.boom.doomRev == rev;

pkgs.runCommand "boom-pin-check" { } ''
  boom=${pkgs.boom}/bin/boom

  grep -qF 'DOOM_PINNED_REV=${rev}' "$boom" \
    || { echo "boom does not carry the pinned revision ${rev}" >&2; exit 1; }

  # DOOM_REF must stay a per-invocation override. runtimeEnv emits an
  # unconditional export, so pinning through it would silently break that.
  grep -qE '^export DOOM_REF$' "$boom" \
    && { echo "DOOM_REF is exported; the per-run override is dead" >&2; exit 1; }

  grep -qF 'doom_ref="''${DOOM_REF:-$DOOM_PINNED_REV}"' "$boom" \
    || { echo "boom does not default its ref to the pin" >&2; exit 1; }

  touch $out
''
