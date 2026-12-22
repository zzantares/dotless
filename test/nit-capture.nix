# Proves the nit capture: the part is shipped and loaded, and the elisp really
# files a tip the `nit' CLI can read back - the contract the `ousterhout' skill
# depends on. Nothing else exercises an org-capture template.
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
  loadList = builtins.readFile files."doom/modules/config/dotless/config.el".source;
  part = files."doom/modules/config/dotless/parts/nit.el".source;
in
assert pkgs.lib.hasInfix ''(load! "parts/nit")'' loadList;
# After parts/org: that part replaces `org-capture-templates' wholesale, so a
# template registered before it is silently dropped from the menu.
assert pkgs.lib.hasInfix ''(load! "parts/org")'' (
  builtins.head (pkgs.lib.splitString ''(load! "parts/nit")'' loadList)
);

pkgs.runCommand "nit-capture-check"
  {
    nativeBuildInputs = [
      pkgs.nit
      home.config.programs.emacs.finalPackage
    ];
  }
  ''
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    export NITS_FILE="$HOME/nits.org"
    export NIT_EL=${part}

    emacs -Q --batch -l ${./nit-capture-check.el} | tee "$TMPDIR/log"
    grep -q "all checks passed" "$TMPDIR/log"
    touch $out
  ''
