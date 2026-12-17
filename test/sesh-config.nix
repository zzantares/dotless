# Proves sesh.toml is one sesh accepts, and that sesh's key sits beside `t`'s
# rather than on top of it. sesh ignores an unknown key unless strict_mode is
# on, and tmux silently replaces a binding - both fail quietly.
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

  seshToml = home.config.home.file.".config/sesh/sesh.toml".source;
  tmuxConf = home.config.xdg.configFile."tmux/tmux.conf".source;
in
assert lib.assertMsg (home.config.programs.sesh.settings.strict_mode
) "sesh.toml is not written in strict mode, so an unknown key would be ignored";

pkgs.runCommand "sesh-config-check" { nativeBuildInputs = [ pkgs.sesh ]; } ''
  # Reads the config and nothing else: no tmux server and no zoxide database
  # in the sandbox, and `-c` asks only for the sessions the file declares.
  # `multiplexer` doubles as a strict_mode canary: 2.34.0 rejects that key.
  sesh -C ${seshToml} list -c

  # The overlay carries sesh ahead of nixpkgs for one reason. A bump that lost
  # herdr would still parse the config above, so assert the binary itself.
  if ! grep -qa herdr ${lib.getExe pkgs.sesh}; then
    echo "sesh-config: this sesh does not speak herdr - check the overlay pin" >&2
    exit 1
  fi

  binding() {
    grep -E "^bind-key +$1 " ${tmuxConf} || true
  }

  # prefix+T is bound in the file; prefix+B is the plugin's own @t-bind, which
  # it reads at load time, so the option is all there is to assert here.
  if ! binding T | grep -q 'tmux-plugins/t/bin/t'; then
    echo "sesh-config: prefix+T no longer runs the \`t\` picker" >&2
    exit 1
  fi

  if ! grep -q '^set -g @t-bind "B"$' ${tmuxConf}; then
    echo "sesh-config: prefix+B is no longer the \`t\` picker's own binding" >&2
    exit 1
  fi

  if ! binding S | grep -q sesh-pick; then
    echo "sesh-config: prefix+S does not open the sesh picker" >&2
    exit 1
  fi

  touch $out
''
