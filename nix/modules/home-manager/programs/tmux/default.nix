{
  inputs,
  config,
  lib,
  pkgs,
  ...
}:

let
  theme = import ./theme.nix;

  themeConf =
    mode:
    pkgs.writeText "tmux-theme-${mode}.conf" (
      theme.styles theme.palettes.${mode} "${tmux-claude-status}/bin/tmux-claude-status"
    );

  activeTheme = "${config.xdg.configHome}/tmux/theme-active.conf";

  # NOTE see: https://github.com/joshmedeski/t-smart-tmux-session-manager
  # TODO need to separate live sessions from directories when picking tmux sessions `C-b T` (separated with a line)
  t-plugin = pkgs.tmuxPlugins.mkTmuxPlugin {
    pluginName = "t";
    rtpFilePath = "t-smart-tmux-session-manager.tmux";
    version = inputs.t.shortRev;
    src = inputs.t;
  };

  # This will add tmux claude sessions needing attention to the tmux status bar.
  # Every flagged session, this one included: the pane-focus-in hook clears the
  # flag once you look at the window, so what is left is genuinely still waiting.
  # The flag lives on the window, so roll the windows up to one name per session.
  tmux-claude-status = pkgs.writeShellScriptBin "tmux-claude-status" ''
    #!/usr/bin/env bash
    declare -A seen
    sessions=""
    while IFS='|' read -r s flag; do
        [ "$flag" = "1" ] || continue
        [ -n "''${seen[$s]:-}" ] && continue
        seen[$s]=1
        sessions="$sessions ● $s"
    done < <(tmux list-windows -a -F '#{session_name}|#{@claude_attention}')
    echo "$sessions"
  '';
in
{
  # Brings the `dotless.appearance` options this module sets.
  imports = [ ./../../appearance ];

  home.sessionVariables = {
    T_SESSION_USE_GIT_ROOT = lib.mkDefault "true";
  };

  # Put Medeski's session manager on PATH under its upstream name `t`. The plugin
  # installs the script under share/…/bin rather than a top-level bin/, so add that
  # directory directly (no writeShellScriptBin wrapper needed once we keep the `t` name).
  home.sessionPath = [ "${t-plugin}/share/tmux-plugins/t/bin" ];

  home.packages = [ pkgs.tux ];

  programs.tmux = {
    enable = lib.mkDefault true;
    mouse = lib.mkDefault true; # allows to use the wheel to scroll (one never knows)
    aggressiveResize = lib.mkDefault true;
    baseIndex = 0;
    focusEvents = lib.mkDefault true;
    clock24 = false;
    escapeTime = 10;
    # 10k lines is a few minutes of a Claude Code session; keep enough
    # scrollback that copy-mode can still reach the start of a conversation.
    historyLimit = 50000;
    keyMode = "vi";
    # Linux only, which is home-manager's own default: it points TMUX_TMPDIR
    # at /run/user, and macOS has no /run. tmux ignores an unusable value and
    # falls back to /tmp, so forcing it on was harmless but wrong.
    secureSocket = lib.mkDefault pkgs.stdenv.hostPlatform.isLinux;
    terminal = "tmux-256color";
    prefix = "C-b";
    shell = "${config.programs.zsh.package}/bin/zsh";

    plugins = [
      {
        plugin = t-plugin;
        extraConfig = ''
          set -g detach-on-destroy off
          set -g @t-bind "B"
          # The plugin only auto-binds one key (@t-bind). Add prefix+T as a second
          # alias to the same picker — `bin/t` ignores which key launched it, so
          # prefix+B and prefix+T are interchangeable.
          bind-key T run-shell "${t-plugin}/share/tmux-plugins/t/bin/t"
        '';
      }
      pkgs.tmuxPlugins.resurrect
      # TODO see: https://github.com/tmux-plugins/tmux-resurrect/blob/master/docs/restoring_vim_and_neovim_sessions.md
      # {
      #   plugin = tmuxPlugins.resurrect;
      #   extraConfig = "set -g @resurrect-strategy-nvim 'session'";
      # }
      {
        plugin = pkgs.tmuxPlugins.continuum;
        extraConfig = ''
          set -g @continuum-restore 'on'
          set -g @continuum-save-interval '60' # minutes
        '';
      }
      pkgs.tmuxPlugins.yank # allow copying text to the clipboard by just selecting text
    ];

    extraConfig = lib.mkMerge [
      (lib.mkBefore (lib.readFile ./tmux.conf))
      (lib.mkAfter ''
        # Second prefix: C-t, in ADDITION to C-b. Its effect is terminal-dependent
        # by design (and self-adapting — same config everywhere):
        #   - WezTerm/Ghostty own C-t as their leader (native workspaces/splits), so
        #     it never reaches tmux; this line is inert (shadowed) in those terminals,
        #     and C-b remains the tmux prefix when nested inside them.
        #   - A passthrough terminal like Alacritty forwards C-t to tmux, where it acts
        #     as a prefix — making tmux the "workspace" layer (prefix+T/B = `t` picker),
        #     a WezTerm-workspaces-like experience without a native multiplexer.
        # `send-prefix -2` lets <prefix> C-t emit a literal C-t to apps running inside.
        set -g prefix2 C-t
        bind C-t send-prefix -2

        # Creates a menu for tmux-fzf that exposes Claude Code sessions (defined in overlays)
        bind o display-popup -E "${pkgs.tmux-claude-picker}/bin/tmux-claude-picker"

        # Clears a window's Claude mark once you look at it. Focus enters a pane
        # both when its terminal window gains focus and when you select its tmux
        # window, so the mark goes away without switching. Needs focus-events on.
        set-hook -gw pane-focus-in 'set-option -w -u @claude_attention'
      '')
    ];
  };

  xdg.configFile = {
    "tmux/theme-dark.conf".source = themeConf "dark";
    "tmux/theme-light.conf".source = themeConf "light";
  };

  dotless.appearance.path = [
    pkgs.tmux
    pkgs.coreutils
  ];

  # `source-file -q` in tmux.conf means a missing file costs the whole theme
  # in silence, leaving tmux's stock status bar.
  dotless.appearance.fallbacks.tmux = {
    source = themeConf "dark";
    target = activeTheme;
  };

  # A running server keeps its options until told otherwise, so re-source the
  # file in every server on this machine. `secureSocket` points TMUX_TMPDIR at
  # XDG_RUNTIME_DIR on linux; a mac has neither and uses /tmp.
  dotless.appearance.hooks.tmux = ''
    install -m644 "${config.xdg.configHome}/tmux/theme-$mode.conf" ${lib.escapeShellArg activeTheme}

    for socket in "''${TMUX_TMPDIR:-''${XDG_RUNTIME_DIR:-/tmp}}"/tmux-"$(id -u)"/* /tmp/tmux-"$(id -u)"/*; do
      [ -S "$socket" ] || continue
      tmux -S "$socket" source-file ${lib.escapeShellArg activeTheme} || true
    done
  '';
}
