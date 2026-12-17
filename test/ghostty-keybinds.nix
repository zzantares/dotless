# Proves the generated ghostty config parses: every keybind, action and option
# name is checked by ghostty itself. `+validate-config` does not resolve theme
# names, so the two themes are looked up in the package's share dir here.
{
  inputs,
  self,
  pkgs,
}:

let
  inherit (pkgs) lib;
  profile = import ./profile.nix;

  home = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs = { inherit profile; };
    modules = [
      self.homeModules.ghostty
      {
        home.username = "ci";
        home.homeDirectory = "/home/ci";
        home.stateVersion = "24.05";
      }
    ];
  };

  settings = home.config.programs.ghostty.settings;
  cfg = home.config.xdg.configFile."ghostty/config".source;
  keybinds = settings.keybind;

  has = bind: builtins.elem bind keybinds;
in
# Appearance switching is ghostty's own: a light/dark pair makes the theme
# conditional, and `window-theme` must not force a side. The keyValue type
# carries every value as a list, hence the heads.
assert lib.pipe settings.theme [
  lib.head
  (t: lib.hasInfix "light:" t && lib.hasInfix "dark:" t)
];
assert lib.head settings."window-theme" == "system";
# The leader layer is the point of the module: without the prefix passthrough a
# nested program can never receive a literal C-g, which zsh uses for
# send-break.
assert has "ctrl+g>ctrl+g=text:\\x07";
# Colemak-DH, not vim: h is up and j is left in all four tools.
assert has "ctrl+g>h=goto_split:up";
assert has "ctrl+g>j=goto_split:left";
assert has "ctrl+g>k=goto_split:down";
assert has "ctrl+g>l=goto_split:right";
assert has "resize/h=resize_split:up,20";
# An active key table is invisible in ghostty; this is the way out.
assert has "resize/catch_all=deactivate_key_table";
# Nothing may claim C-t: tmux and herdr take it as their prefix in every
# terminal, which only holds while ghostty passes it through.
assert !(lib.any (lib.hasPrefix "ctrl+t") keybinds);
pkgs.runCommand "ghostty-keybinds-check" { } ''
  export HOME="$PWD"
  ${lib.getExe pkgs.ghostty} +validate-config --config-file=${cfg}

  for theme in "Kanagawa Dragon" "iTerm2 Solarized Light"; do
    if [ ! -e "${pkgs.ghostty}/share/ghostty/themes/$theme" ]; then
      echo "ghostty-keybinds: theme '$theme' is not shipped by this ghostty" >&2
      exit 1
    fi
  done

  touch $out
''
