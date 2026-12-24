{
  lib,
  trivialBuild,
}:

# Byte-compiled without magit in scope: the user's Emacs config installs it
# (Doom does, with straight), and a second copy here would shadow it.
# `declare-function' keeps the compiler quiet about it.
trivialBuild {
  pname = "diffwalk";
  version = "0.1.0";

  src = lib.sources.sourceFilesBySuffices ./. [ ".el" ];

  # trivialBuild byte-compiles and installs the top-level *.el only, so the
  # suite under test/ is available to run but never ships.
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    emacs --batch -L . -l ert -l diffwalk-core -l test/diffwalk-core-test.el \
      -f ert-run-tests-batch-and-exit
    emacs --batch -L . -l ert -l diffwalk -l test/diffwalk-test.el \
      -f ert-run-tests-batch-and-exit
    emacs --batch -L . -l ert -l test/diffwalk-patch-test.el \
      -f ert-run-tests-batch-and-exit
    emacs --batch -L . -l ert -l test/diffwalk-heatmap-test.el \
      -f ert-run-tests-batch-and-exit
    runHook postCheck
  '';

  # A byte-compiler warning fails the build; `declare-function' above is what
  # keeps the absent magit from tripping it.
  turnCompilationWarningToError = true;

  meta = {
    description = "The files a diff touches, as data: parsed, folded into a tree";
    homepage = "https://git.gutimore.net/gutimore/dotless";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
