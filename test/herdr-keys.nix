# Proves herdr accepts the keymap this repo declares, and that the worktree keys
# still point where they were put. `herdr config check` is the only validator
# that reads bindings rather than guessing: it rejects bad key syntax and names
# the loser of a collision. Neither shows up at activation - herdr disables the
# broken binding and starts anyway - so the gate belongs here.
#
# Note what it does not catch: a user binding silently beats a colliding herdr
# default, and only self-conflicts are reported. The keys below are asserted by
# hand for that reason.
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

  keys = home.config.programs.herdr.settings.keys;

  # mutableSettings means there is no config.toml in the store to read - herdr
  # merges the declared keys into the real file during activation - so rebuild
  # the same TOML the module generates from the same attribute set.
  configToml = (pkgs.formats.toml { }).generate "herdr-config-check.toml" (
    home.config.programs.herdr.settings
  );

  # prefix+shift+G keeps herdr's own slot for a new worktree; only the
  # implementation changes, to `git wt start` through herdr-wt.
  newWorktreeKey = "prefix+shift+g";
in
assert lib.assertMsg (
  keys.open_worktree == "prefix+shift+w"
) "open_worktree left prefix+shift+W, which is wezterm's LEADER W for the same thing";

assert lib.assertMsg (
  keys.rename_workspace == "prefix+$"
) "rename_workspace took a second key again; prefix+shift+W belongs to open_worktree";

# Empty is herdr's own spelling for an unbound action. Both of these create or
# destroy worktrees in a layout this setup does not use, and without the session
# or the projectile project, so neither may carry a key.
assert lib.assertMsg (keys.new_worktree == "") "herdr's own new_worktree is bound again";

assert lib.assertMsg (keys.remove_worktree == "") "herdr's own remove_worktree is bound again";

assert lib.assertMsg (lib.any (
  c: c.key == newWorktreeKey
) keys.command) "nothing runs `git wt start` on ${newWorktreeKey} any more";

pkgs.runCommand "herdr-keys-check" { nativeBuildInputs = [ pkgs.herdr ]; } ''
  # Reads the file and nothing else: no server is started by any herdr command,
  # and a missing one is not an error for `config check`.
  export HOME=$TMPDIR
  export HERDR_CONFIG_PATH=${configToml}

  # Not `out=': that is the output path this builder has to write.
  if ! report=$(herdr config check 2>&1); then
    echo "herdr-keys: herdr rejected the declared keymap" >&2
    echo "$report" >&2
    exit 1
  fi

  # Exits 0 on a clean file only; print it so a CI log shows what passed.
  echo "$report"

  touch $out
''
