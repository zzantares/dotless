# Proves the terminal wiring: ghostel is the only terminal in the doom! block,
# every part that mentions it is shipped, and the elisp actually loads against
# the Emacs this module builds. Nothing else checks the Doom layer.
{
  inputs,
  self,
  pkgs,
}:

let
  profile = import ./profile.nix;

  home = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs = { inherit profile; };
    modules = [
      self.homeModules.emacs
      self.homeModules.doom
      {
        home.username = "ci";
        home.homeDirectory = "/home/ci";
        home.stateVersion = "24.05";
      }
    ];
  };

  files = home.config.xdg.configFile;
  init = files."doom/init.el".text;
  loadList = builtins.readFile files."doom/modules/config/dotless/config.el".source;

  # The parts that own terminal behaviour. A rename that misses the load list
  # would leave the part unloaded with no other signal.
  wantParts = [
    "compile"
    "ghostel"
    "claude-code-ide"
    "ai-code"
  ];
in
assert pkgs.lib.hasInfix "(ghostel +everywhere)" init;
assert !(pkgs.lib.hasInfix "vterm" init);
assert pkgs.lib.all (p: pkgs.lib.hasInfix ''(load! "parts/${p}")'' loadList) wantParts;
assert !(pkgs.lib.hasInfix "parts/vterm" loadList);

pkgs.runCommand "doom-terminal-check" { } ''
  # The native module loads and the four features this config depends on are
  # reachable, with no daemon and no GUI.
  ${home.config.programs.emacs.finalPackage}/bin/emacs -Q --batch --eval \
    '(progn (require (quote ghostel))
            (require (quote evil-ghostel))
            (require (quote ghostel-compile))
            (require (quote ghostel-comint))
            (unless (featurep (quote ghostel-module))
              (error "ghostel-module.so did not load"))
            (princ (format "ghostel %s ok\n" (ghostel--module-version))))'
  touch $out
''
