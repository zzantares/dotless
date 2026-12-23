# CI smoke configs: instantiate the presets so module warnings surface under
# abort-on-warn. x86_64-linux only (wired in flake.nix).
{
  inputs,
  self,
  pkgs,
  system,
}:

{
  alacritty-palette = import ./alacritty-palette.nix { inherit inputs self pkgs; };
  appearance-codex = import ./appearance-codex.nix { inherit inputs self pkgs; };
  appearance-darwin = import ./appearance-darwin.nix { inherit inputs self pkgs; };
  appearance-fallbacks = import ./appearance-fallbacks.nix { inherit inputs self pkgs; };
  appearance-provider = import ./appearance-provider.nix { inherit inputs self pkgs; };
  boom-pin = import ./boom-pin.nix { inherit inputs self pkgs; };
  doom-terminal = import ./doom-terminal.nix { inherit inputs self pkgs; };
  ghostty-keybinds = import ./ghostty-keybinds.nix { inherit inputs self pkgs; };
  git-wt-reap = import ./git-wt-reap.nix { inherit inputs self pkgs; };
  git-wt-reap-timer = import ./git-wt-reap-timer.nix { inherit inputs self pkgs; };
  herdr-colemak = import ./herdr-colemak.nix { inherit inputs self pkgs; };
  herdr-keys = import ./herdr-keys.nix { inherit inputs self pkgs; };
  nit-capture = import ./nit-capture.nix { inherit inputs self pkgs; };
  sesh-config = import ./sesh-config.nix { inherit inputs self pkgs; };
  smoke-home = import ./smoke-home.nix { inherit inputs self pkgs; };
  smoke-nixos = import ./smoke-nixos.nix { inherit inputs self system; };
  zed-compose = import ./zed-compose.nix { inherit inputs self pkgs; };
}
