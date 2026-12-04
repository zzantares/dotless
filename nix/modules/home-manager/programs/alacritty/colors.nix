{ lib }:

let
  fromFile = name: (builtins.fromTOML (builtins.readFile (./themes + "/${name}.toml"))).colors;

  palettes = {
    yorumi-abyss = fromFile "yorumi-abyss";
    yorumi-mist = fromFile "yorumi-mist";
    solarized-light = fromFile "solarized-light";
    kanagawa-wave = fromFile "kanagawa-wave";
    kanagawa-dragon = fromFile "kanagawa-dragon";

    iterm = {
      # Default colors
      primary = {
        background = "0x101421";
        foreground = "0xfffbf6";
      };

      # Normal colors
      normal = {
        black = "0x2e2e2e";
        red = "0xeb4129";
        green = "0xabe047";
        yellow = "0xf6c744";
        blue = "0x47a0f3";
        magenta = "0x7b5cb0";
        cyan = "0x64dbed";
        white = "0xe5e9f0";
      };

      # Bright colors
      bright = {
        black = "0x565656";
        red = "0xec5357";
        green = "0xc0e17d";
        yellow = "0xf9da6a";
        blue = "0x49a4f8";
        magenta = "0xa47de9";
        cyan = "0x99faf2";
        white = "0xffffff";
      };
    };

    modus-operandi = {
      normal = {
        black = "#d7d7d7";
        blue = "#2544bb";
        cyan = "#30517f";
        green = "#315b00";
        magenta = "#8f0075";
        red = "#972500";
        white = "#000000";
        yellow = "#70480f";
      };

      cursor = {
        cursor = "#282828";
        text = "#d7d7d7";
      };

      bright = {
        black = "#505050";
        blue = "#0031a9";
        cyan = "#00538b";
        green = "#005e00";
        magenta = "#721045";
        red = "#a60000";
        white = "#595959";
        yellow = "#813e00";
      };

      primary = {
        background = "#ffffff";
        foreground = "#000000";
      };

      selection = {
        background = "#bcbcbc";
        text = "#000000";
      };
    };

    modus-operandi-tinted = {
      normal = {
        black = "#efe9dd";
        red = "#a60000";
        green = "#006800";
        yellow = "#6f5500";
        blue = "#0031a9";
        magenta = "#721045";
        cyan = "#005e8b";
        white = "#000000";
      };

      bright = {
        black = "#c9b9b0";
        red = "#a0132f";
        green = "#00663f";
        yellow = "#7a4f2f";
        blue = "#0000b0";
        magenta = "#531ab6";
        cyan = "#005f5f";
        white = "#595959";
      };

      cursor = {
        cursor = "#dfa0f0";
        text = "#fbf7f0";
      };

      primary = {
        background = "#fbf7f0";
        foreground = "#000000";
      };

      selection = {
        background = "#c2bcb5";
        text = "#000000";
      };
    };

    modus-operandi-deuteranopia = {
      normal = {
        black = "#f2f2f2";
        red = "#a60000";
        green = "#006800";
        yellow = "#695500";
        blue = "#0031a9";
        magenta = "#721045";
        cyan = "#005e8b";
        white = "#000000";
      };

      bright = {
        black = "#c4c4c4";
        red = "#a0132f";
        green = "#00663f";
        yellow = "#77492f";
        blue = "#0000b0";
        magenta = "#531ab6";
        cyan = "#005f5f";
        white = "#595959";
      };

      cursor = {
        cursor = "#dfa0f0";
        text = "#ffffff";
      };

      primary = {
        background = "#ffffff";
        foreground = "#000000";
      };

      selection = {
        background = "#bdbdbd";
        text = "#000000";
      };
    };
  };

  # A palette is the name of one dotless ships, a TOML file in alacritty's own
  # theme format, or the `colors` table itself as an attrset.
  isFile = spec: lib.isPath spec || (lib.isString spec && lib.hasPrefix "/" spec);

  resolve =
    spec:
    if lib.isAttrs spec then
      spec
    else if isFile spec then
      (builtins.fromTOML (builtins.readFile spec)).colors
    else if palettes ? ${spec} then
      palettes.${spec}
    else
      throw "alacritty: unknown palette ${toString spec}. Pass an absolute path, a `colors` attrset, or one of: ${lib.concatStringsSep ", " (lib.attrNames palettes)}.";

  defaults = {
    dark = "kanagawa-dragon";
    light = "solarized-light";
  };

  # The two modes are one attribute so a profile sets both in one place, and
  # the keys here are the only two: a `colors` table at this level would read
  # as a mode name, which is the one shape `resolve` could not tell apart.
  resolveModes =
    spec:
    let
      unknown = lib.subtractLists (lib.attrNames defaults) (lib.attrNames spec);
    in
    if !lib.isAttrs spec then
      throw "alacritty: alacrittyColors takes { dark = …; light = …; }; move ${toString spec} under `dark`."
    else if unknown != [ ] then
      throw "alacritty: alacrittyColors has no key ${lib.concatStringsSep ", " unknown}, only `dark` and `light`. A `colors` table goes under one of them."
    else
      lib.mapAttrs (mode: default: resolve (spec.${mode} or default)) defaults;

in
{
  inherit palettes resolve resolveModes;
}
