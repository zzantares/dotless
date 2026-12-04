{
  lib,
  stdenv,
  writeShellApplication,
  android-sdk,
  jdk,
  coreutils,
  bash,
}:

let
  sdkRoot = "${android-sdk}/libexec/android-sdk";

  # Must match the abiVersions the SDK was composed with, or avdmanager has no
  # image to point the AVD at.
  abi = if stdenv.hostPlatform.isAarch64 then "arm64-v8a" else "x86_64";

  # The image dir is named android-37.0, and avdmanager wants that exact
  # spelling - "android-37" is rejected as an invalid package path.
  package = "system-images;android-37.0;google_apis;${abi}";

  # A current, ordinary phone profile. `avdmanager list device' has the rest.
  device = "pixel_8";
in
writeShellApplication {
  name = "android-avd";

  # avdmanager is a shell script that shells out, so bash and coreutils are not
  # optional here. See the no-`sh` trap in writeShellApplication's PATH.
  runtimeInputs = [
    android-sdk
    jdk
    coreutils
    bash
  ];

  text = ''
    # One command to a running emulator: create the AVD if it is missing, then
    # boot it. Extra arguments go through to `emulator'.
    name="''${ANDROID_AVD_NAME:-dotless}"
    avd_home="''${ANDROID_AVD_HOME:-$HOME/.android/avd}"

    export ANDROID_HOME="${sdkRoot}"
    export ANDROID_SDK_ROOT="${sdkRoot}"
    export JAVA_HOME="${jdk.home}"
    export ANDROID_AVD_HOME="$avd_home"

    if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
      echo "android-avd: /dev/kvm is not accessible; the emulator will fall back" >&2
      echo "             to software rendering and be unusably slow." >&2
    fi

    if [ ! -d "$avd_home/$name.avd" ]; then
      echo "android-avd: creating AVD '$name' from ${package}" >&2
      mkdir -p "$avd_home"
      # --device matters for more than the screen size: without it avdmanager
      # prompts for a custom hardware profile and dies on a closed stdin.
      # --force replaces a half-created AVD from an interrupted run rather than
      # refusing forever.
      avdmanager create avd --force \
        --name "$name" \
        --package '${package}' \
        --abi '${abi}' \
        --device '${device}'
    fi

    # -no-snapshot-load: a snapshot taken against an older image is the usual
    # cause of a boot that hangs after a toolchain bump.
    exec emulator -avd "$name" -no-snapshot-load "$@"
  '';

  meta = {
    description = "Create (if needed) and boot a ready-to-use Android emulator";
    mainProgram = "android-avd";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
