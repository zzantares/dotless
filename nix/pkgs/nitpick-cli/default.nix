{
  lib,
  writeShellApplication,
  coreutils,
  git,
}:

# `git diff | nitpick` - the shell front end for `nitpick-patch`, the elisp of
# which ships from nix/pkgs/emacs/nitpick.
#
# emacsclient resolves through the caller's PATH: pinning one here would put a
# second Emacs in this closure (cf. zoxide in pr-tools).

writeShellApplication {
  name = "nitpick";

  runtimeInputs = [
    coreutils # mkdir, cat, realpath, basename, timeout
    git # the worktree the patch was piped out of
  ];

  # Exported above the script body, so the `source` line reads as a normal
  # variable rather than a build-time placeholder (cf. pr-tools).
  runtimeEnv.DOTLESS_SH_LIB = "${./../../modules/home-manager/programs/zsh/lib}";

  text = builtins.readFile ./nitpick.sh;

  meta = {
    description = "Read a diff on standard input in Emacs' nitpick pane";
    homepage = "https://git.gutimore.net/gutimore/dotless";
    platforms = lib.platforms.unix;
  };
}
