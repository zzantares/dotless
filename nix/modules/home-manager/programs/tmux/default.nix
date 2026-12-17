{
  inputs,
  config,
  lib,
  pkgs,
  ...
}:

let
  theme = import ./theme.nix;

  # Both palettes, as tmux's own theme colours. It keeps the pair and resolves
  # `themeX` from whichever the `theme` option names, so the stylesheet below
  # is written once and a switch is a single option away.
  themeColours = lib.concatLines (
    lib.concatLists (
      lib.mapAttrsToList (
        mode: palette:
        lib.mapAttrsToList (slot: colour: ''set -g ${mode}-theme-${slot} "${colour}"'') palette
      ) theme.palettes
    )
  );

  # Detection needs DEC mode 2031, which alacritty does not answer, and tmux
  # reads an unknown background as dark. The hook names the mode instead.
  themeConf = ''
    set -s theme dark
    ${themeColours}
    ${theme.styles "${tmux-agent-status}/bin/tmux-agent-status"}
  '';

  # NOTE see: https://github.com/joshmedeski/t-smart-tmux-session-manager
  # TODO need to separate live sessions from directories when picking tmux sessions `C-b T` (separated with a line)
  t-plugin = pkgs.tmuxPlugins.mkTmuxPlugin {
    pluginName = "t";
    rtpFilePath = "t-smart-tmux-session-manager.tmux";
    version = inputs.t.shortRev;
    src = inputs.t;
  };

  # This will add tmux sessions with an agent needing attention to the status
  # bar. Every waiting session, this one included: the pane-focus-in hook clears
  # the flag once you look at the window, so what is left is genuinely still
  # waiting. The flag lives on the window, so roll the windows up to one entry
  # per session, with a count when more than one window of it is waiting.
  tmux-agent-status = pkgs.writeShellScriptBin "tmux-agent-status" ''
    #!/usr/bin/env bash
    declare -A waiting
    order=()
    while IFS='|' read -r s flag; do
        [ "$flag" = "1" ] || continue
        [ -n "''${waiting[$s]:-}" ] || order+=("$s")
        waiting[$s]=$((''${waiting[$s]:-0} + 1))
    done < <(tmux list-windows -a -F '#{session_name}|#{@agent_attention}')

    sessions=""
    for s in ''${order[@]+"''${order[@]}"}; do
        if [ "''${waiting[$s]}" -gt 1 ]; then
            sessions="$sessions ● $s×''${waiting[$s]}"
        else
            sessions="$sessions ● $s"
        fi
    done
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
      (lib.mkAfter themeConf)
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

        # Creates a menu for tmux-fzf that exposes agent sessions (defined in overlays)
        bind o display-popup -E "${pkgs.tmux-agent-picker}/bin/tmux-agent-picker"

        # Clears a window's agent mark once you look at it. Focus enters a pane
        # both when its terminal window gains focus and when you select its tmux
        # window, so the mark goes away without switching. Needs focus-events on.
        set-hook -gw pane-focus-in 'set-option -w -u @agent_attention'
      '')
    ];
  };

  dotless.appearance.path = [ pkgs.tmux ];

  # A running server keeps its options until told otherwise, so set the mode in
  # every server on this machine; tmux repaints each attached client itself.
  # `secureSocket` points TMUX_TMPDIR at XDG_RUNTIME_DIR on linux; a mac has
  # neither and uses /tmp.
  dotless.appearance.hooks.tmux = ''
    for socket in "''${TMUX_TMPDIR:-''${XDG_RUNTIME_DIR:-/tmp}}"/tmux-"$(id -u)"/* /tmp/tmux-"$(id -u)"/*; do
      [ -S "$socket" ] || continue
      tmux -S "$socket" set -s theme "$mode" || true
    done
  '';
}
