{
  writeShellApplication,
  git,
  coreutils,
  doomRev,
}:

# boom - bootstrap Doom. Its lifecycle (clone, `doom install`, `doom sync`) is a
# git checkout in $XDG_CONFIG_HOME/emacs, not something Nix can own, so it ships
# as a script both consumers call instead of a justfile recipe each keeps.
#
# emacs, emacsclient, systemctl and launchctl deliberately stay out of
# runtimeInputs: they come from the user's profile and the OS, and pinning a
# second Emacs here would build Doom against a different binary than the daemon.

let
  shLib = ./../../modules/home-manager/programs/zsh/lib;
in

writeShellApplication {
  name = "boom";

  runtimeInputs = [
    git
    coreutils
  ];

  # Exported above the script body, so the source line below reads as a normal
  # variable rather than a build-time placeholder, and no caller can repoint it.
  #
  # The Doom revision is a second variable rather than DOOM_REF itself for that
  # same reason: runtimeEnv emits an unconditional export, which would destroy
  # the per-invocation DOOM_REF override the script advertises.
  runtimeEnv = {
    DOTLESS_SH_LIB = "${shLib}";
    DOOM_PINNED_REV = doomRev;
  };

  # So a module can read the pin off pkgs.boom instead of having `inputs`
  # threaded to it; the emacs module warns on a switch when it has moved.
  passthru = { inherit doomRev; };

  text = builtins.readFile ./boom.sh;
}
