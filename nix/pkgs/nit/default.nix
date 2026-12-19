{
  lib,
  writeShellApplication,
  coreutils,
  gawk,
  gnugrep,
  gnused,
  git,
}:

# `nit` - the store behind the `nit` and `ousterhout` skills. One org file of
# learning tips, written by an agent and read by a human in Emacs.
#
# git is pinned because `nit add` stamps the repo and branch a tip came from;
# $EDITOR for `nit edit` resolves through the caller's PATH, as it should.

writeShellApplication {
  name = "nit";

  runtimeInputs = [
    coreutils # basename, date, dirname, mkdir, mktemp, mv, tr
    gawk
    gnugrep
    gnused
    git
  ];

  text = builtins.readFile ./nit.sh;

  meta = {
    description = "Record and read back coding learning tips in one org file";
    homepage = "https://git.gutimore.net/gutimore/dotless";
    platforms = lib.platforms.unix;
    mainProgram = "nit";
  };
}
