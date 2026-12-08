# Proves the codex hook rewrites `tui.theme` both ways, stays idempotent, and
# leaves the rest of config.toml alone. The two names are codex's own theme
# slugs: it falls back to its default theme on a name it does not know, so a
# typo here would only show up as code blocks that never change colour.
{
  inputs,
  self,
  pkgs,
}:

let
  inherit (pkgs) lib;

  ciInputs = inputs // {
    dotless = self;
  };
  profile = import ./profile.nix;

  # The home directory is the sandbox's build root, so the path baked into the
  # hook is one this derivation can write.
  home = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;

    extraSpecialArgs = {
      inputs = ciInputs;
      inherit profile;
    };

    modules = [
      self.homeModules.workstation
      (
        { lib, ... }:
        {
          home.username = "ci";
          home.homeDirectory = lib.mkForce "/build/ci";
          home.stateVersion = "24.05";

          sops.validateSopsFiles = false;
          sops.defaultSopsFile = lib.mkForce (builtins.toFile "ci-dummy-secrets.yaml" "{}\n");
        }
      )
    ];
  };

  cfg = home.config.dotless.appearance;

  # The wrapper the module builds around every hook, so the body runs here the
  # way a switch runs it: own script, errexit, `$mode` as the first argument.
  hook = pkgs.writeShellApplication {
    name = "appearance-hook-codex";
    runtimeInputs = cfg.path;
    text = ''
      mode="$1"
      ${cfg.hooks.codex}
    '';
  };
in
pkgs.runCommand "appearance-codex-check" { nativeBuildInputs = [ pkgs.toml-cli ]; } ''
  config=/build/ci/.codex/config.toml
  mkdir -p "$(dirname "$config")"

  # No `theme` yet: the state codex ships in and home-manager writes.
  printf '%s\n' \
    '[tui]' \
    'alternate_screen = "never"' \
    "" \
    '[tui.keymap.global]' \
    'copy = ["ctrl-o"]' >"$config"

  check() {
    got=$(toml get --raw "$config" tui.theme 2>/dev/null || echo UNSET)
    if [ "$got" != "$2" ]; then
      echo "appearance-codex: $1 left tui.theme as $got, wanted $2" >&2
      exit 1
    fi
  }

  ${lib.getExe hook} light
  check light solarized-light

  # Twice: the guard reads the key back, and a second run must not undo it.
  ${lib.getExe hook} light
  check 'a second light run' solarized-light

  ${lib.getExe hook} dark
  check dark base16-ocean-dark

  # Codex and home-manager own everything else in this file.
  if [ "$(toml get --raw "$config" tui.alternate_screen)" != never ]; then
    echo "appearance-codex: the hook dropped a key it does not own" >&2
    exit 1
  fi

  # The temporary is written next to the file, so a failed move would leave one.
  leftovers=$(find "$(dirname "$config")" -name 'config.toml.*' | wc -l)
  if [ "$leftovers" != 0 ]; then
    echo "appearance-codex: the hook left $leftovers temporary file(s) behind" >&2
    exit 1
  fi

  touch $out
''
