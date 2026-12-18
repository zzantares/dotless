{
  config,
  lib,
  pkgs,
  ...
}:

# glab-tui is gh-dash for GitLab (and GitHub): it shells out to `glab` or `gh`
# depending on the remote, so only the CLI for the host you use needs auth.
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
    host = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "gitlab.haskell.org";
      description = ''
        The GitLab instance to work against, exported as GITLAB_HOST. Null
        leaves glab on gitlab.com.

        A self-managed instance has to be named: glab uses a git remote only
        once it knows the host, and refuses a repository whose remote does not
        match this one rather than querying the wrong instance. The project
        still comes from the remote.
      '';
    };

    tokenSecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "gitlab_auth_token";
      description = ''
        Name of the sops secret holding the API token, exported as
        GITLAB_TOKEN. The token needs GitLab's `api` scope: glab-tui approves,
        merges and comments, which `read_api` cannot do.

        Null declares no secret. Naming one that the profile's secrets.yaml
        does not hold fails activation, so add the key before switching.
      '';
    };
  };

  config = lib.mkMerge [
    {
      # Not a secret, so it travels as an ordinary session variable rather
      # than through the sops template the token uses.
      home.sessionVariables = lib.mkIf (cfg.host != null) { GITLAB_HOST = cfg.host; };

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
    }

    # The token is this module's to declare: the secret and the export travel
    # with what needs them, rather than in a list every consumer inherits.
    # `sops.templates.env.content` is `types.lines`, so this appends to the
    # devstation preset's exports instead of replacing them.
    (lib.mkIf (cfg.tokenSecret != null) {
      sops.secrets.${cfg.tokenSecret} = { };
      sops.templates.env.content = ''
        export GITLAB_TOKEN="${config.sops.placeholder.${cfg.tokenSecret}}"; # glab, glab-tui
      '';
    })
  ];
}
