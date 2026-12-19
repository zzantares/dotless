{
  config,
  lib,
  pkgs,
  ...
}:

let
  # C-g is the terminal-emulator prefix here and in WezTerm; C-t belongs to the
  # multiplexers, and ghostty binds nothing to it, so tmux and herdr receive it
  # untouched. C-g is the cheapest key to swallow: nvim leaves it on file info
  # and zsh on send-break, which C-c covers. `C-g C-g` sends it back anyway.
  seq = key: action: "ctrl+g>${key}=${action}";

  # Colemak-DH: h=up, j=left, k=down, l=right. Ghostty binds none of these by
  # default, so there is nothing to unbind first.
  colemak = {
    h = "up";
    j = "left";
    k = "down";
    l = "right";
  };

  arrows = {
    arrow_up = "up";
    arrow_down = "down";
    arrow_left = "left";
    arrow_right = "right";
  };

  dirs = colemak // arrows;

  # Resize mode, the analog of WezTerm's resize_pane key table. Ghostty gives no
  # cue that a table is active, so catch_all drops you out on the first key that
  # isn't a direction instead of leaving you stuck in an invisible mode.
  resizeMode = [
    "resize/" # defines and clears the table
    "resize/catch_all=deactivate_key_table"
  ]
  ++ lib.mapAttrsToList (key: dir: "resize/${key}=resize_split:${dir},20") dirs;
in
{
  programs.ghostty = {
    enable = lib.mkDefault true;

    # nixpkgs builds ghostty from source on Linux only; the mac gets the signed
    # upstream build (same 1.4.0, MIT, aarch64 only).
    package =
      if pkgs.stdenv.hostPlatform.isDarwin then pkgs.ghostty-bin else config.lib.nixGL.wrap pkgs.ghostty;

    enableZshIntegration = lib.mkDefault true;

    settings = {
      # Ghostty reads the desktop appearance itself and repaints live, so the
      # light/dark pair is all this module needs - no appearance-switch hook.
      theme = "dark:Kanagawa Dragon,light:iTerm2 Solarized Light";

      # Say it rather than inherit it: `auto` would pick the mode from the
      # background's luminance, and GNOME's Light button sets no-preference,
      # which libadwaita resolves as dark under that. A pair downgrades `auto`
      # to `system` at finalize anyway - this keeps it true if the pair goes.
      window-theme = "system";

      font-family = "CaskaydiaCove Nerd Font";
      font-size = 12;
      adjust-cell-height = "20%"; # WezTerm's line_height = 1.2

      background-opacity = 1.0;
      window-padding-x = 16;
      window-padding-y = 12;
      window-decoration = "none";
      gtk-tabs-location = "bottom";
      cursor-style = "block";
      cursor-style-blink = false;

      # Opaque everywhere: the default dims unfocused splits to 0.7, which is an
      # alpha blend on every frame.
      unfocused-split-opacity = 1.0;

      # Default feature list minus `cursor`, which lets the shell integration
      # override the block cursor at the prompt.
      shell-integration-features = "no-cursor,no-sudo,title,no-ssh-env,no-ssh-terminfo,path";

      # Alacritty's selection.save_to_clipboard.
      copy-on-select = "clipboard";

      # macOS-only; inert on Linux, where nothing is restored on relaunch.
      window-save-state = "always";

      # One process for every window: `detect` turns it off whenever CLI args are
      # passed, so pin it. Linux-only - macOS is single-instance natively.
      gtk-single-instance = true;

      # Linux default is to exit with the last window, so the next one pays the
      # ~205 ms cold start. Stay warm for a while, then exit. macOS never exits.
      quit-after-last-window-closed = true;
      quit-after-last-window-closed-delay = "10m";

      # The size popup renders and animates on every resize, and Forge resizes
      # every window it tiles.
      resize-overlay = "never";

      # Per surface, so the 50 MB default is a 1.5 GB ceiling across 30 windows.
      # Compression keeps this worth tens of thousands of lines.
      scrollback-limit-bytes = 16000000;

      keybind = [
        # Prefix then prefix sends a literal C-g to the program (0x07).
        (seq "ctrl+g" "text:\\x07")

        # Splits. tmux names the divider (% vertical, " horizontal); v/s are the
        # vim aliases, :vsplit and :split.
        (seq "%" "new_split:right")
        (seq "\"" "new_split:down")
        (seq "v" "new_split:right")
        (seq "s" "new_split:down")
        (seq "o" "goto_split:next")
        (seq "z" "toggle_split_zoom")
        (seq "x" "close_surface")
        (seq "=" "equalize_splits")
        (seq "r" "activate_key_table:resize")

        # Tabs are tmux windows. t/b are tmux's last-window keys; ghostty has no
        # MRU tab, so they land on the rightmost one.
        (seq "c" "new_tab")
        (seq "n" "next_tab")
        (seq "p" "previous_tab")
        (seq "t" "last_tab")
        (seq "b" "last_tab")
        (seq "," "prompt_tab_title")
        (seq "&" "close_tab:this")
        # Shifted t/b is the picker, where WezTerm puts its workspace picker.
        (seq "shift+t" "toggle_tab_overview")
        (seq "shift+b" "toggle_tab_overview")

        # Windows are the coarsest container ghostty has - it has no sessions,
        # so these stand in for WezTerm's workspace keys.
        (seq "shift+n" "new_window")
        (seq "(" "goto_window:previous")
        (seq ")" "goto_window:next")

        # Copy/paste/search. There is no keyboard copy mode, so prefix+[ dumps
        # the scrollback to a file and opens it instead.
        (seq "[" "write_scrollback_file:open,plain")
        (seq "]" "paste_from_clipboard")
        (seq "/" "start_search")
      ]
      ++ lib.mapAttrsToList (key: dir: seq key "goto_split:${dir}") dirs
      ++ resizeMode
      # prefix+<n> selects a tab, 1-indexed like tmux with base-index 1.
      ++ map (n: seq (toString n) "goto_tab:${toString n}") (lib.range 1 9);
    };
  };
}
