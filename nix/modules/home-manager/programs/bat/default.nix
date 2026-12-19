{ lib, pkgs, ... }:

let
  batpipeBin = "${pkgs.bat-extras.batpipe}/bin/batpipe";
  batmanBin = "${pkgs.bat-extras.batman}/bin/batman";

  catppuccinFlavor = name: {
    file = "themes/${name}.tmTheme";
    src = pkgs.fetchFromGitHub {
      owner = "catppuccin";
      repo = "bat";
      rev = "699f60fc8ec434574ca7451b444b880430319941";
      sha256 = "sha256-6fWoCH90IGumAMc4buLRWL0N61op+AuMNN9CAR9/OdI=";
    };
  };

  tokyonightFlavor = name: {
    file = "extras/sublime/${name}.tmTheme";
    src = pkgs.fetchFromGitHub {
      owner = "folke";
      repo = "tokyonight.nvim";
      rev = "5598215fa06572048bc857c9c71378a5433ec070";
      sha256 = "sha256-0/PgFKjxFdgS7M8bW2N0d6Gzyl4tyVD3+ocsjcKVsiM=";
    };
  };

in
{
  # `batpipe` and `batman --export-env` only print these assignments, and each
  # call forks ~33 processes. Set them directly instead of per shell.
  home.sessionVariables = {
    PAGER = lib.mkDefault "bat";
    MANPAGER = lib.mkDefault "env BATMAN_IS_BEING_MANPAGER=yes ${batmanBin}";
    MANROFFOPT = lib.mkDefault "-c";
    LESSOPEN = "|${batpipeBin} %s";
    LESS = lib.mkDefault "-R";
    BATPIPE = "color";
  };

  home.shellAliases = {
    cat = "bat --paging=never";
    man = "batman";
  };

  # Bat replaces cat
  programs.bat = {
    enable = lib.mkDefault true;
    extraPackages = with pkgs.bat-extras; [
      batman
      batgrep
      batwatch
      batpipe
    ];
    config = {
      # bat asks the terminal for its background color (it understands tmux's
      # passthrough) and picks one of the two below, so it needs no hook.
      # Quoted because bat splits config lines on whitespace.
      theme = "auto";
      theme-dark = "1337";
      theme-light = ''"Solarized (light)"'';
      pager = "less"; # add "less -XFRS" for explicit behavior
      style = "auto";
      decorations = "auto";
    };

    themes = {
      catppuccin-frape = catppuccinFlavor "Catppuccin Frappe";
      catppuccin-late = catppuccinFlavor "Catppuccin Latte";
      catppuccin-macchiato = catppuccinFlavor "Catppuccin Macchiato";
      catppuccin-mocha = catppuccinFlavor "Catppuccin Mocha";
      tokyonight-day = tokyonightFlavor "tokyonight_day";
      tokyonight-moon = tokyonightFlavor "tokyonight_moon";
      tokyonight-night = tokyonightFlavor "tokyonight_night";
      tokyonight-storm = tokyonightFlavor "tokyonight_storm";
    };
  };
}
