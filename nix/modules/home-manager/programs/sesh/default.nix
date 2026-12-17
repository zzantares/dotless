{
  lib,
  pkgs,
  ...
}:

let
  # sesh hands `{}` to preview_command as a resolved absolute path, and execs it
  # without a shell - so one command, no pipes. Hence a script.
  sesh-preview = pkgs.writeShellApplication {
    name = "sesh-preview";
    runtimeInputs = [
      pkgs.git
      pkgs.tree
      pkgs.coreutils
    ];
    text = ''
      dir=''${1:-.}
      [ -d "$dir" ] || { printf '%s is gone\n' "$dir"; exit 0; }

      if git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git -C "$dir" --no-pager status --short --branch
        printf '\n'
        git -C "$dir" --no-pager log --color=always --oneline --decorate -8
        printf '\n'
      fi

      tree -C -a -L 2 --dirsfirst -I .git "$dir" 2>/dev/null || ls -A "$dir"
    '';
  };

  # `s` for sesh: the same one-list flow as `t` (prefix+B / prefix+T), over
  # sesh's own sources. Bound to prefix+S below, and `s` in the shell.
  #
  # fzf, not `sesh picker`: that TUI's keys are fixed vim hjkl.
  sesh-pick = pkgs.writeShellApplication {
    name = "sesh-pick";
    runtimeInputs = [
      pkgs.sesh
      pkgs.fzf
      pkgs.zoxide
      pkgs.git
      pkgs.gh
      pkgs.fd
      pkgs.tmux
      pkgs.herdr
    ];
    text = ''
      # ^t is tmux's prefix2, so a popup never sees it: the tmux filter lives on
      # ^s, not upstream's ^t. The Colemak directions are repeated from
      # programs.fzf.defaultOptions - a popup may not inherit FZF_DEFAULT_OPTS.
      selected=$(
        sesh list --icons |
          fzf --ansi --no-sort --reverse \
            --border-label=' sesh ' --prompt='⚡  ' \
            --header='^a all  ^s running  ^g configs  ^x zoxide  ^f find  ^d kill' \
            --bind='ctrl-h:up,ctrl-k:down' \
            --bind='ctrl-a:change-prompt(⚡  )+reload(sesh list --icons)' \
            --bind='ctrl-s:change-prompt(🪟  )+reload(sesh list --icons -t)' \
            --bind='ctrl-g:change-prompt(⚙  )+reload(sesh list --icons -c)' \
            --bind='ctrl-x:change-prompt(📁  )+reload(sesh list --icons -z)' \
            --bind='ctrl-f:change-prompt(🔎  )+reload(fd -H -d 2 -t d -E .Trash . ~)' \
            --bind='ctrl-d:execute(sesh kill {2..})+change-prompt(⚡  )+reload(sesh list --icons)' \
            --preview-window='right:55%' \
            --preview='sesh preview {}' || true
      )
      [ -n "$selected" ] || exit 0

      sesh connect "$selected"
    '';
  };
in
{
  home.packages = [ sesh-pick ];

  # `t` keeps `t`; sesh answers to `s`, the name upstream gives it.
  home.shellAliases.s = lib.mkDefault "sesh-pick";

  programs.sesh = {
    enable = lib.mkDefault true;

    # Upstream's alias is a bare `sesh list | fzf` with no preview and no
    # remapped keys; sesh-pick above is the picker both entry points use.
    enableAlias = lib.mkDefault false;

    # Its tmux binding asserts programs.fzf.tmux.enableShellIntegration, which
    # the zsh module leaves off for Emacs terminals, and defaults to prefix+s -
    # already split-window here. Bound below instead.
    enableTmuxIntegration = lib.mkDefault false;

    icons = lib.mkDefault true;

    # Each top-level key carries its own mkDefault: a freeform option is one
    # option per key, so a priority nested deeper would be written out verbatim.
    settings = {
      # Catches a typo in this file rather than ignoring the key.
      strict_mode = lib.mkDefault true;

      # Drives herdr from inside a herdr pane and tmux everywhere else, off the
      # env vars each sets. Needs the overlay's sesh: 2.34.0 knows only tmux.
      multiplexer = lib.mkDefault "auto";

      default_session = lib.mkDefault {
        preview_command = "${lib.getExe sesh-preview} {}";
      };

      # `sesh picker` and `sesh connect` run the native TUI; match the fzf
      # pointer from the zsh module so both pickers look alike.
      tui = lib.mkDefault {
        pointer = "→";
        preview = true;
        show_icons = true;
      };
    };
  };

  programs.tmux.extraConfig = lib.mkAfter ''
    # prefix+S is sesh, beside prefix+B and prefix+T for `t`. Popup, like the
    # agent picker on prefix+o; tmux binds nothing to S by default.
    bind-key S display-popup -E -w 80% -h 70% "${lib.getExe sesh-pick}"
  '';
}
