# Status-bar palette, written against tmux's own theme slots. tmux holds both
# sets at once and swaps which one the `themeX` names resolve to when the
# `theme` option changes, so `styles` is mode-agnostic and needs no re-source.
#
# The slot names are tmux's and cannot be renamed, so the role each carries is
# on the dark set. `red` and `dark-grey` are spare.
{
  palettes = {
    # Catppuccin
    dark = {
      black = "#1e1e28"; # canvas
      white = "#dadae8"; # text
      light-grey = "#332e41"; # status segments
      blue = "#a4b9ef"; # inactive window index, active pane border
      cyan = "#c2e7f0"; # messages
      green = "#b1e3ad"; # session name
      yellow = "#f9c096"; # current window index
      magenta = "#e5b4e2"; # copy-mode selection
    };

    # Solarized Light. base3 is the canvas, base2 the status segments; the
    # accents are Solarized's, unchanged.
    light = {
      black = "#fdf6e3";
      white = "#586e75";
      light-grey = "#eee8d5";
      blue = "#268bd2";
      cyan = "#2aa198";
      green = "#859900";
      yellow = "#cb4b16";
      magenta = "#d33682";
    };
  };

  # `agentStatus` is the path to the attention-marker script.
  styles = agentStatus: ''
    # status
    set -g status-position bottom
    set -g status "on"
    set -g status-style fg=themewhite,bg=themeblack
    set -g status-justify "left"
    set -g status-left-length "100"
    set -g status-right-length "100"

    # messages
    # Keep left-aligned: align=centre makes the rename prompt overlap the prompt.
    set -g message-style fg=themecyan,bg=themelightgrey
    set -g message-command-style fg=themecyan,bg=themelightgrey

    # panes
    set -g pane-border-style fg=themelightgrey
    set -g pane-active-border-style fg=themeblue

    # windows
    setw -g window-status-activity-style fg=themewhite,bg=themeblack,none
    setw -g window-status-separator ""
    setw -g window-status-style fg=themewhite,bg=themeblack,none

    # --------=== Statusline

    set -g status-left "#[fg=themegreen,bg=themelightgrey] #S "

    # `yellow` is the ANSI slot, so it tracks the terminal palette on its own.
    set -g status-right "#[fg=yellow]#(${agentStatus})#[default] %H:%M"

    # `@agent_attention` marks a window an agent is waiting on. Only the inactive
    # format carries it: focusing a window clears the flag anyway. Compare to 1
    # rather than testing emptiness, or a stale `0` on any scope marks the lot.
    setw -g window-status-format "#[fg=themeblack,bg=themeblue] #I #[fg=themewhite,bg=themelightgrey] #{?#{==:#{@agent_attention},1},● ,}#{?window_name,#{b:window_name},#{b:pane_current_command}} "
    setw -g window-status-current-format "#[fg=themeblack,bg=themeyellow] #I #[fg=themewhite,bg=themeblack] #{?window_name,#{b:window_name},#{b:pane_current_command}} "

    # --------=== Modes
    setw -g clock-mode-colour themeblue
    # The canvas on magenta both ways round: the old pink-on-grey pair left the
    # selection barely visible against a light background.
    setw -g mode-style "fg=themeblack bg=thememagenta bold"
  '';
}
