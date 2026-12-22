{
  lib,
  writeShellApplication,
  coreutils,
  findutils,
  gnugrep,
  git,
}:

# `nitpick` - the shell front end for `nitpick-patch` and `nitpick-pr`,
# which ship from nix/pkgs/emacs/nitpick.
#
# emacsclient resolves through the caller's PATH: pinning one here would put a
# second Emacs in this closure (cf. zoxide in pr-tools).

writeShellApplication {
  name = "nitpick";

  runtimeInputs = [
    coreutils # mkdir, cat, realpath, basename, timeout
    findutils # `--find' globs the review tree by number
    gnugrep # and reads it for the reviews with stale comments
    git # the worktree the patch was piped out of
  ];

  # Exported above the script body, so the `source` line reads as a normal
  # variable rather than a build-time placeholder (cf. pr-tools).
  runtimeEnv.DOTLESS_SH_LIB = "${./../../modules/home-manager/programs/zsh/lib}";

  text = builtins.readFile ./nitpick.sh;

  meta = {
    description = "Read a diff or a pull request in Emacs' nitpick pane";
    homepage = "https://git.gutimore.net/gutimore/dotless";
    platforms = lib.platforms.unix;
  };
}
