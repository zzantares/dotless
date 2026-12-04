# Proves a profile can name a palette dotless ships, point at an alacritty
# theme file, or pass the `colors` table itself, and that every shipped name
# generates a config alacritty will parse.
{
  pkgs,
  ...
}:

let
  inherit (pkgs) lib;
  inherit (import ../nix/modules/home-manager/programs/alacritty/colors.nix { inherit lib; })
    palettes
    resolve
    resolveModes
    ;

  tomlFormat = pkgs.formats.toml { };
  generate = name: tomlFormat.generate "alacritty-${name}.toml" { colors = resolve name; };

  # The two kanagawa variants differ only by canvas, so a swapped file is easy
  # to miss: pin each background.
  backgrounds = {
    kanagawa-wave = "#1f1f28";
    kanagawa-dragon = "#181616";
  };

  wrongBackground = lib.filterAttrs (
    name: want: (resolve name).primary.background != want
  ) backgrounds;

  # Every palette must carry the two keys alacritty needs to paint a window.
  incomplete = lib.filterAttrs (
    _: palette: !(palette ? primary.background && palette ? primary.foreground)
  ) palettes;

  themeFile = builtins.toFile "custom.toml" ''
    [colors.primary]
    background = "#101010"
    foreground = "#f0f0f0"
  '';

  fromAttrs = resolve { primary.background = "#010203"; };
  fromFile = resolve themeFile;

  unknown = builtins.tryEval (resolve "no-such-palette");

  # An unset profile still has to paint both modes.
  bothModes = resolveModes { };

  # The shape nesting exists to disambiguate: a `colors` table at the top
  # level is a mode name as far as the attribute is concerned, so it must say
  # so rather than silently painting nothing.
  topLevelColors = builtins.tryEval (resolveModes {
    primary.background = "#000000";
  });
  bareSpec = builtins.tryEval (resolveModes "kanagawa-wave");
in
assert lib.assertMsg (
  wrongBackground == { }
) "alacritty palette backgrounds moved: ${toString (lib.attrNames wrongBackground)}";
assert lib.assertMsg (
  incomplete == { }
) "alacritty palettes missing primary colors: ${toString (lib.attrNames incomplete)}";
assert lib.assertMsg (
  fromAttrs.primary.background == "#010203"
) "an inline colors attrset is not passed through";
assert lib.assertMsg (
  fromFile.primary.background == "#101010"
) "a theme file's colors are not read";
assert lib.assertMsg (!unknown.success) "an unknown palette name does not fail evaluation";
assert lib.assertMsg (
  bothModes.dark.primary.background == "#181616" && bothModes.light.primary.background == "#fdf6e3"
) "the default dark/light pair is not dragon over solarized-light";
assert lib.assertMsg (
  !topLevelColors.success
) "a `colors` table at the top level is accepted as a mode";
assert lib.assertMsg (!bareSpec.success) "a bare palette outside dark/light is accepted";

pkgs.runCommand "alacritty-palette-check"
  {
    generated = lib.mapAttrsToList (name: _: generate name) palettes;
  }
  ''
    for file in $generated; do
      if ! grep -q '^\[colors\.primary\]$' "$file"; then
        echo "alacritty-palette: $file has no [colors.primary] table" >&2
        exit 1
      fi
    done

    touch $out
  ''
