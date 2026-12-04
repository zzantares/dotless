{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  jetbrains,
}:

let
  version = "271.3588.0";
  base = "https://download.jetbrains.com/language-server/kotlin-server/${version}";

  # Hashes are JetBrains' own published .sha256 files, converted to SRI.
  # Darwin ships .sit archives, which nothing here can unpack - and iOS work
  # needs Xcode anyway, so a Mac gets the LSP from the IDE.
  srcs = {
    "x86_64-linux" = {
      file = "kotlin-server-${version}.tar.gz";
      hash = "sha256-AjLPlZ/1nhOMfOLoZlAYykYiytEIjWOqcn5bT2znNxc=";
    };
    "aarch64-linux" = {
      file = "kotlin-server-${version}-aarch64.tar.gz";
      hash = "sha256-oxg1dUkE+2KGqXS7QV7b3pcaGfuBZG/UMWAfV88z/1I=";
    };
  };

  platformSrc =
    srcs.${stdenvNoCC.hostPlatform.system}
      or (throw "kotlin-lsp: unsupported system ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "kotlin-lsp";
  inherit version;

  src = fetchurl {
    url = "${base}/${platformSrc.file}";
    inherit (platformSrc) hash;
  };

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  buildInputs = [ stdenv.cc.cc.lib ];

  # The archive carries a full JetBrains Runtime. Swapping it for the nixpkgs
  # build keeps autoPatchelf off ~700 ELF files and tracks nixpkgs' security
  # updates instead of pinning whatever JBR shipped in this release.
  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/kotlin-lsp
    cp -r ./* $out/share/kotlin-lsp/
    rm -rf $out/share/kotlin-lsp/jbr
    ln -s ${jetbrains.jdk.home} $out/share/kotlin-lsp/jbr

    # kotlin-lsp.sh is deprecated upstream; bin/intellij-server is the entry
    # point product-info.json names.
    rm -f $out/share/kotlin-lsp/kotlin-lsp.sh
    chmod +x $out/share/kotlin-lsp/bin/intellij-server

    # `kotlin-lsp' is stdio, because that is the only mode an editor uses and
    # lsp-mode's kotlin client runs the executable with no arguments at all.
    # The raw launcher stays reachable for socket mode and `--help'.
    makeWrapper $out/share/kotlin-lsp/bin/intellij-server $out/bin/kotlin-lsp \
      --add-flags --stdio
    makeWrapper $out/share/kotlin-lsp/bin/intellij-server $out/bin/intellij-server

    runHook postInstall
  '';

  # The launcher resolves its classpath relative to argv[0]; a bare patchShebangs
  # pass over the tree would rewrite vendored scripts we do not call.
  dontPatchShebangs = true;

  meta = {
    description = "JetBrains' official Kotlin language server, built from the standalone release archive";
    homepage = "https://github.com/Kotlin/kotlin-lsp";
    license = lib.licenses.unfree; # JetBrains Free Plugin License
    mainProgram = "kotlin-lsp";
    platforms = builtins.attrNames srcs;
  };
}
