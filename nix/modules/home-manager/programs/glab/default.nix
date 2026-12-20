{
  config,
  lib,
  pkgs,
  ...
}:

# glab-tui is gh-dash for GitLab (and GitHub): it shells out to `glab` or `gh`
# depending on the remote, so only the CLI for the host you use needs auth.
#
# A self-managed instance is named by GITLAB_HOST, which belongs in the
# consumer's `home.sessionVariables` beside any other host variable - glab
# uses a git remote only once it knows the host, and refuses a repository
# whose remote names a different one. The project still comes from the remote.
#
# Colemak navigation, the same permutation as gh-dash, tea-dash, diffnav and
# the editors: h = up, k = down, j = left/out, l = right/in. Since 0.9.5 a
# `[keybindings.<table>]` entry REPLACES the action's default keys rather than
# adding to them, so every key to keep has to be listed - which is how the
# arrow fallbacks survive here and not in gh-dash.

let
  cfg = config.dotless.programs.glab;

  tomlFormat = pkgs.formats.toml { };

  # The four motions, each keeping the arrow key it does not displace.
  up = [
    "h"
    "Up"
  ];
  down = [
    "k"
    "Down"
  ];
  left = [
    "j"
    "Left"
  ];
  right = [
    "l"
    "Right"
  ];
in
{
  options.dotless.programs.glab = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install glab and glab-tui, and authenticate them from the
        `gitlab_auth_token` secret. The token needs GitLab's `api` scope:
        glab-tui approves, merges and comments, which `read_api` cannot do.
      '';
    };

    hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "gitlab.example.com" ];
      description = ''
        Self-managed instances to register as known hosts in glab's own
        config.yml. The token is not written there; only the hostname is.

        GITLAB_HOST and the token are enough for every API call, but
        `glab auth status` enumerates the `hosts:` keys of config.yml and
        reports a host missing from them as unauthenticated without ever
        reading a token. Listing the host here is what makes it agree.

        gitlab.com needs no entry: glab ships it.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # glab owns config.yml: it has no merging (only the first file found is
    # used) and stores runtime state there, so the file cannot be built from
    # Nix. `config set` is its write API, and is idempotent.
    home.activation.glabHosts = lib.mkIf (cfg.hosts != [ ]) (
      lib.hm.dag.entryAfter [ "writeBoundary" ] (
        lib.concatMapStringsSep "\n" (
          host: "run ${lib.getExe pkgs.glab} config set --host ${host} api_protocol https"
        ) cfg.hosts
      )
    );

    # glab is what authenticates; glab-tui drives it and `gh`, picking the one
    # the remote names.
    home.packages = [
      pkgs.glab
      pkgs.glab-tui
    ];

    xdg.configFile."glab-tui/config.toml".source = tomlFormat.generate "glab-tui-config.toml" {
      keybindings = {
        # Tabs are the horizontal axis; the vertical one belongs to the list.
        # `scroll_*` move the detail pane, so they take the shifted motions.
        global = {
          prev_tab = left;
          next_tab = right;
          scroll_up = [ "H" ];
          scroll_down = [ "K" ];
        };

        list = {
          previous_row = up;
          next_row = down;
        };

        # `focus_files` collapses a directory then leaves for the tree, and
        # `focus_diff` expands then enters the diff: left/out and right/in, the
        # same pair as everywhere else.
        diff = {
          previous_line = up;
          next_line = down;
          focus_files = left;
          focus_diff = right;
          page_up = [ "H" ];
          page_down = [ "K" ];
          # Default `d`. `s` is the layout toggle in diffnav and diffview, and
          # is bound to nothing in this context.
          toggle_side_by_side = [ "s" ];
        };

        selector = {
          previous = up;
          next = down;
        };

        dialog = {
          previous_field = up;
          next_field = down;
          previous_button = left;
          next_button = right;
        };
      };
    };
  };
}
