{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  unzip,
  jetbrains,
}:

let
  version = "271.3588.0";
  base = "https://download.jetbrains.com/language-server/kotlin-server/${version}";

  # Hashes are JetBrains' own published .sha256 files, converted to SRI. The
  # macOS `.sit' is a zip despite the extension, so unzip reads it; the two
  # platforms otherwise ship the same tree.
  #
  # x86_64-darwin is deliberately absent: nixpkgs 26.11 dropped the platform,
  # so nothing can evaluate there, and this flake builds for x86_64-linux and
  # aarch64-darwin only. aarch64-linux stays - nixpkgs supports it, and the
  # overlay reaches further than this flake's own outputs.
  srcs = {
    "x86_64-linux" = {
      file = "kotlin-server-${version}.tar.gz";
      hash = "sha256-AjLPlZ/1nhOMfOLoZlAYykYiytEIjWOqcn5bT2znNxc=";
    };
    "aarch64-linux" = {
      file = "kotlin-server-${version}-aarch64.tar.gz";
      hash = "sha256-oxg1dUkE+2KGqXS7QV7b3pcaGfuBZG/UMWAfV88z/1I=";
    };
    "aarch64-darwin" = {
      file = "kotlin-server-${version}-aarch64.sit";
      hash = "sha256-23LwK0pwk2Ez1m/751QLvtHaN0CrSCLcZoTt0E5RspY=";
    };
  };

  inherit (stdenvNoCC.hostPlatform) isDarwin;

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

  # The extension is .sit, so stdenv has no unpacker for it by name.
  unpackCmd = lib.optionalString isDarwin "unzip -qq $curSrc";
  sourceRoot = "kotlin-server-${version}";

  nativeBuildInputs = [
    makeWrapper
  ]
  ++ lib.optionals isDarwin [ unzip ]
  ++ lib.optionals (!isDarwin) [ autoPatchelfHook ];

  buildInputs = lib.optionals (!isDarwin) [ stdenv.cc.cc.lib ];

  # On Linux the bundled JetBrains Runtime is swapped for the nixpkgs build:
  # it keeps autoPatchelf off ~700 ELF files and tracks nixpkgs' JDK updates.
  # jetbrains.jdk has no darwin platforms, and a Mach-O JDK needs no patching,
  # so darwin keeps the runtime that shipped in the archive.
  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/kotlin-lsp
    cp -r ./* $out/share/kotlin-lsp/
  ''
  + lib.optionalString (!isDarwin) ''
    rm -rf $out/share/kotlin-lsp/jbr
    ln -s ${jetbrains.jdk.home} $out/share/kotlin-lsp/jbr
  ''
  + ''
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
