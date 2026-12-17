{
  lib,
  symlinkJoin,
  writeShellApplication,
  coreutils,
  curl,
  diffnav,
  findutils,
  gawk,
  gh,
  git,
  gnugrep,
  gnused,
  jq,
  nitpick-cli,
}:

# The worktree front ends for the shell library this repo ships under
# ~/.local/lib/sh, which until now had no assembled tool to go with it:
# `git wt` starts and finishes a branch of your own, `git pr` checks out
# someone else's, `doit` is `git wt start` named after a tracker ticket, and
# `pr-diff` / `pr-review` / `pr-nitpick` are what the gh-dash and tea-dash keys
# in the devstation preset call to read one.
#
# `pr-review` needs octo.nvim for GitHub and diffview.nvim elsewhere; dotless
# ships both in config/nvim. Without them, `R` opens nvim and the command it
# was told to run is undefined.
#
# zoxide, claude and acli stay out of runtimeInputs: the tools only use them
# when they are already on the caller's PATH, and pinning them would pull a
# second copy into every consumer's closure (acli is unfree besides).

let
  shLib = ./../../modules/home-manager/programs/zsh/lib;

  mk =
    name: runtimeInputs:
    writeShellApplication {
      inherit name runtimeInputs;

      # Exported above the script body, so the `source` line reads as a normal
      # variable rather than a build-time placeholder (cf. boom).
      runtimeEnv.DOTLESS_SH_LIB = "${shLib}";

      text = builtins.readFile (./. + "/${name}.sh");
    };

  git-main-branch = mk "git-main-branch" [ git ];

  # `timeout` bounds git-wt's fetch and comes from coreutils; it falls back to
  # gtimeout and then to no bound, so a darwin box without either still works.
  # git-pr carries `git wt pull', which execs it. Acyclic: git-pr never calls
  # back into git-wt.
  git-wt = mk "git-wt" [
    coreutils
    git
    git-main-branch
    git-pr
    gnugrep
  ];

  # `git pr` resolves through PATH, so the sibling tools carry git-pr itself
  # rather than relying on both being installed in the same profile.
  git-pr = mk "git-pr" [
    coreutils
    curl
    findutils
    gawk
    gh
    git
    git-main-branch
    gnugrep
    jq
  ];
  # `git wt` resolves through PATH, so doit carries it rather than relying on
  # both being installed in the same profile. GNU sed is for slugify's `\+`,
  # which darwin's own sed does not have.
  doit = mk "doit" [
    coreutils
    git
    git-main-branch
    git-wt
    gnugrep
    gnused
    jq
  ];
in
symlinkJoin {
  name = "pr-tools";

  paths = [
    git-main-branch
    git-pr
    git-wt
    doit
    (mk "pr-diff" [
      coreutils
      diffnav
      git
      git-main-branch
      git-pr
    ])
    (mk "pr-review" [
      coreutils
      git
      git-main-branch
      git-pr
    ])
    # nitpick-cli is the Emacs end of it; emacsclient and nvim stay out for the
    # same reason zoxide does - the caller's PATH owns their editor.
    (mk "pr-nitpick" [
      coreutils
      git
      git-main-branch
      git-pr
      nitpick-cli
    ])
  ];

  # The individual front ends, so a consumer that shells out to one of them can
  # pin it without pulling the others' runtime inputs into its closure.
  passthru = {
    inherit
      doit
      git-main-branch
      git-pr
      git-wt
      ;
  };

  meta = {
    description = "Start, check out, read and review branches, tickets and pull requests in sibling worktrees";
    platforms = lib.platforms.unix;
  };
}
