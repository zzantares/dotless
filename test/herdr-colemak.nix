# Proves the overlay's Colemak patch reached the herdr binary. `--replace-fail`
# already aborts a build whose source moved, but only while the overlay is in
# the closure - a consumer that pulls herdr from plain nixpkgs gets vim keys
# back with no error. The hints herdr prints are static strings, so grepping
# the binary catches both.
{
  inputs,
  self,
  pkgs,
}:

let
  inherit (pkgs) lib;

  # The hints the client renders: ASCII tails only, since `strings` splits the
  # real ones on their arrow glyphs.
  colemak = [
    "h/k/j/l w/b/e" # copy mode motions
    "h/k rows" # workspace navigator
    "scroll h/k" # help overlay
  ];

  vim = [
    "h/j/k/l w/b/e"
    "j/k rows"
    "scroll j/k"
  ];
in
pkgs.runCommand "herdr-colemak-check" { nativeBuildInputs = [ pkgs.binutils ]; } ''
  herdr=${lib.getExe pkgs.herdr}

  for hint in ${lib.escapeShellArgs colemak}; do
    if ! strings -a "$herdr" | grep -qF -- "$hint"; then
      echo "herdr-colemak: '$hint' is missing - the overlay patch did not land" >&2
      exit 1
    fi
  done

  for hint in ${lib.escapeShellArgs vim}; do
    if strings -a "$herdr" | grep -qF -- "$hint"; then
      echo "herdr-colemak: '$hint' is back - herdr moved its keys again" >&2
      exit 1
    fi
  done

  touch $out
''
