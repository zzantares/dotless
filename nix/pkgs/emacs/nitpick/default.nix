{
  lib,
  trivialBuild,
  gh,
  git,
  git-pr,
  diffwalk,
}:

# Byte-compiled without magit/forge/diff-hl in scope: those are provided by the
# user's Emacs config (Doom installs them with straight), and pulling a second
# copy into the wrapper would shadow it. `declare-function' keeps the compiler
# quiet about them.
trivialBuild {
  pname = "nitpick";
  version = "0.1.0";

  src = lib.sources.sourceFilesBySuffices ./. [ ".el" ];

  # The file list, the parsing and the folding live in diffwalk.
  packageRequires = [ diffwalk ];

  # `gh' and `git' must be the command line tools from the top-level package
  # set: the emacs scope this is called from has an elisp `gh' and an elisp
  # `git' of its own, and callPackage picks those unless the caller passes them
  # explicitly. Fail loudly if so.
  postPatch = ''
    test -x ${lib.getExe' gh "gh"}
    test -x ${lib.getExe' git "git"}
    substituteInPlace nitpick.el \
      --replace-fail '(defcustom nitpick-gh-executable "gh"' \
                     '(defcustom nitpick-gh-executable "${lib.getExe' gh "gh"}"'
    substituteInPlace nitpick-pr.el \
      --replace-fail '(defcustom nitpick-pr-git-pr-executable "git-pr"' \
                     '(defcustom nitpick-pr-git-pr-executable "${lib.getExe' git-pr "git-pr"}"'
    substituteInPlace nitpick-drift.el \
      --replace-fail '(defcustom nitpick-drift-git-executable "git"' \
                     '(defcustom nitpick-drift-git-executable "${lib.getExe' git "git"}"'
  '';

  # `nitpick-drift' is line arithmetic over real history, so its tests script a
  # repository instead of stubbing one: run against a fake git they would only
  # be testing the fake.
  nativeCheckInputs = [ git ];

  # trivialBuild byte-compiles and installs the top-level *.el only, so the
  # suite under test/ is available to run but never ships.
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    emacs --batch -L . -l ert -l nitpick -l test/nitpick-test.el \
      -f ert-run-tests-batch-and-exit
    runHook postCheck
  '';

  # A byte-compiler warning fails the build; `declare-function' above is what
  # keeps the absent magit/forge/diff-hl from tripping it.
  turnCompilationWarningToError = true;

  meta = {
    description = "Batched pull request reviews from Emacs, anchored on the files on disk";
    homepage = "https://git.gutimore.net/gutimore/dotless";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
