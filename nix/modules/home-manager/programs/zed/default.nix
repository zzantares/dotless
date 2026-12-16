{
  profile,
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotless.editors.zed;
  jsonFormat = pkgs.formats.json { };

  # Live override; replaces dotless's version, never merges with it.
  #   profile.liveOverrides.zed = true;              # whole ~/.config/zed
  #   profile.liveOverrides.zed = [ "keymap.json" ]; # that file only
  userDir = "${config.home.homeDirectory}/${profile.flakeRoot}/config/zed";
  live = profile.liveOverrides.zed or false;
  liveDir = live == true;
  liveItem = rel: liveDir || (lib.isList live && builtins.elem rel live);

  # Zed accepts a context-less block (global bindings), so context is nullable;
  # drop the null instead of emitting `"context": null`.
  keymapJSON = map (block: lib.filterAttrs (_: v: v != null) block) cfg.keymap;

  # dotless's base layer. Shipped as JSONC verbatim: Zed parses comments, so
  # they stay with the settings they explain.
  globalSettings = ./../../../../../config/zed/global_settings.json;

  fileFor =
    rel: baked:
    if liveItem rel then
      { source = config.lib.file.mkOutOfStoreSymlink "${userDir}/${rel}"; }
    else
      { source = baked; };
in
{
  options.dotless.editors.zed = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Render Zed's global_settings.json and keymap.json, and install
        `package` when it is not null.
      '';
    };

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = pkgs.zed-editor;
      defaultText = lib.literalExpression "pkgs.zed-editor";
      description = ''
        The Zed to install. Tracks nixpkgs, which builds the stable release
        channel. Set to null to install no binary and keep the configuration,
        for a Zed that comes from apt, Homebrew or Zed's own installer.
      '';
    };

    userSettings = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Link <flakeRoot>/config/zed/settings.json into ~/.config/zed, out of
        the store, so it stays editable without a rebuild and Zed's own UI can
        write it. Zed merges it over dotless's global_settings.json, per field
        and recursively.

        Declared, not detected: dotless cannot probe your home purely. Leave it
        false to manage the path yourself, or not at all.
      '';
    };

    keymap = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          freeformType = jsonFormat.type;
          options = {
            context = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Zed context predicate the block applies to.";
            };

            bindings = lib.mkOption {
              type = lib.types.attrsOf jsonFormat.type;
              default = { };
              description = "Keystroke to action. A null action unbinds the key.";
            };
          };
        }
      );
      default = [ ];
      example = lib.literalExpression ''
        lib.mkAfter [
          {
            context = "Editor";
            bindings."ctrl-h" = "editor::Backspace";
          }
        ]
      '';
      description = ''
        Rendered to ~/.config/zed/keymap.json. Definitions concatenate; Zed
        gives precedence to later blocks, so append with lib.mkAfter to
        override a binding dotless sets.
      '';
    };
  };

  config = {
    # Plain, so consumer blocks concatenate. mkDefault would drop these the
    # moment a consumer appends one.
    dotless.editors.zed.keymap = [
      {
        context = "Workspace";
        # bindings."shift shift" = "file_finder::Toggle";
        bindings = { };
      }
      {
        context = "Editor && vim_mode == insert && !menu";
        # bindings."j k" = "vim::SwitchToNormalMode";
        bindings = { };
      }
      {
        context = "Pane";
        bindings = {
          "alt-}" = "pane::ActivateNextItem";
          "alt-{" = "pane::ActivatePreviousItem";
        };
      }

      # Colemak navigation: k down, h up, j left, l right. Real motions, and
      # `operator` in the context, so counts (5k) and operator+motion (dk, yk)
      # compose. SendKeystrokes drops both.
      {
        context = "vim_mode == normal || vim_mode == visual || vim_mode == operator";
        bindings = {
          "k" = "vim::Down";
          "h" = "vim::Up";
          "j" = "vim::Left";
          "l" = "vim::Right";
        };
      }
      # `z v` parks the line 13 rows down, like Doom's scroll-line-to-quarter.
      # Keystrokes, not an action: Zed has no scroll-to-offset. Replayed
      # through this keymap, so h is up and k is down.
      {
        context = "vim_mode == normal || vim_mode == visual";
        bindings."z v" = [
          "workspace::SendKeystrokes"
          "1 3 h z t 1 3 k"
        ];
      }
      {
        context = "vim_mode == normal || vim_mode == visual";
        bindings = {
          "s" = "vim::PushSneak";
          "shift-s" = "vim::PushSneakBackward";
        };
      }
      {
        context = "vim_mode == visual";
        bindings."shift-x" = "vim::Exchange";
      }
      {
        context = "Editor && !menu";
        bindings."ctrl-s" = "workspace::Save";
      }

      # Neovim's yank behavior: yank to end of line.
      {
        context = "vim_mode == normal && !menu";
        bindings."shift-y" = [
          "workspace::SendKeystrokes"
          "y $"
        ];
      }
      {
        context = "ProjectPanel && not_editing";
        bindings = {
          "k" = "menu::SelectNext";
          "h" = "menu::SelectPrevious";
          "j" = "project_panel::CollapseSelectedEntry";
          "l" = "project_panel::ExpandSelectedEntry";
          "space o p" = "project_panel::ToggleFocus";

          # Third leg of `space t t`: from inside the tree it hides the panel.
          # Not ToggleFocus - that only hides when close_panel_on_toggle is
          # set, which defaults false and is workspace-wide.
          "space t t" = "project_panel::Toggle";
        };
      }
      # Emacs line-editing reflexes. Zed's own Emacs base keymap binds these,
      # but base_keymap defaults to VSCode, so they do not arrive on their own.
      {
        context = "vim_mode == insert";
        bindings = {
          "ctrl-a" = "editor::MoveToBeginningOfLine";
          "ctrl-e" = "editor::MoveToEndOfLine";
          "ctrl-b" = "editor::MoveLeft";
          "ctrl-f" = "editor::MoveRight";
          "ctrl-d" = "editor::Delete";
        };
      }
      {
        context = "vim_mode == normal";
        bindings = {
          # Keystrokes split on "-": "ctrl+tab" names a key that does not exist.
          "g b" = [
            "workspace::SendKeystrokes"
            "ctrl-tab"
          ];
          "space o p" = "project_panel::ToggleFocus";

          # Doom's `SPC t t` and nvim's `<leader>tt` open a file browser at
          # the current file. RevealInProjectPanel shows the panel, selects the
          # current file and focuses the tree, in one action. Pressing it again
          # from inside the tree hides it - see the ProjectPanel block.
          "space t t" = "pane::RevealInProjectPanel";
        };
      }

      # Zed's default puts ] e / [ e on MoveLine, which relocates code.
      {
        context = "vim_mode == normal";
        bindings = {
          "] e" = "editor::GoToDiagnostic";
          "[ e" = "editor::GoToPreviousDiagnostic";
        };
      }

      # SPC leader map, mirroring Doom and nvim. Bare space (default: move
      # right) is given up to the prefix, as in both editors.
      {
        context = "vim_mode == normal";
        bindings = {
          "space space" = "file_finder::Toggle";
          "space ." = "file_finder::Toggle";
          "space ," = "tab_switcher::Toggle";
          "space /" = "pane::DeploySearch";
          "space :" = "command_palette::Toggle";

          "space f f" = "file_finder::Toggle";
          "space f s" = "workspace::Save";
          "space f r" = "projects::OpenRecent";

          "space b b" = "tab_switcher::Toggle";
          "space b k" = "pane::CloseActiveItem";
          "space b d" = "pane::CloseActiveItem";

          "space p f" = "file_finder::Toggle";
          "space p p" = "projects::OpenRecent";

          "space s s" = "outline::Toggle"; # symbols in this buffer
          "space s p" = "project_symbols::Toggle"; # project-wide
          "space s /" = "pane::DeploySearch";

          "space c r" = "editor::Rename";
          "space c a" = "editor::ToggleCodeActions";
          "space c f" = "editor::Format";
          "space c d" = "editor::GoToDefinition";
          "space c shift-d" = "editor::FindAllReferences";
          "space c j" = "editor::GoToDiagnostic";

          # magit / neogit muscle memory
          "space g g" = "git_panel::ToggleFocus";
          "space g b" = "git::Blame";
          "space g d" = "git::Diff";
          "space g shift-p" = "git::Push";
          "space g p" = "git::Pull";

          # windows, colemak directions, mirroring ctrl-w below
          "space w v" = "pane::SplitRight";
          "space w s" = "pane::SplitDown";
          "space w h" = "workspace::ActivatePaneUp";
          "space w k" = "workspace::ActivatePaneDown";
          "space w j" = "workspace::ActivatePaneLeft";
          "space w l" = "workspace::ActivatePaneRight";
          "space w o" = "workspace::CloseInactiveTabsAndPanes";

          "space o t" = "terminal_panel::Toggle";

          "space q q" = "workspace::CloseWindow";
          "space q shift-q" = "zed::Quit";
        };
      }

      # ctrl-w windows, colemak. Context copied from the block these override
      # in Zed's vim.json: an Editor-only context drops the remap on panels,
      # where the QWERTY defaults then take over. Zed's vim layer unbinds bare
      # ctrl-w, which keeps the sequences alive on Linux (default closes tab).
      {
        context = "VimControl && !menu || !Editor && !Terminal";
        bindings = {
          "ctrl-w h" = "workspace::ActivatePaneUp";
          "ctrl-w k" = "workspace::ActivatePaneDown";
          "ctrl-w j" = "workspace::ActivatePaneLeft";
          "ctrl-w l" = "workspace::ActivatePaneRight";
          "ctrl-w v" = "pane::SplitRight";
          "ctrl-w s" = "pane::SplitDown";
        };
      }
    ];

    home.packages = lib.mkIf (cfg.enable && cfg.package != null) [ cfg.package ];

    # Per-file entries, so ~/.config/zed stays a real directory: Zed writes
    # settings.json and other state there.
    xdg.configFile = lib.mkIf cfg.enable (
      if liveDir then
        { "zed".source = config.lib.file.mkOutOfStoreSymlink userDir; }
      else
        {
          "zed/global_settings.json" = fileFor "global_settings.json" globalSettings;
          "zed/keymap.json" = fileFor "keymap.json" (jsonFormat.generate "zed-keymap.json" keymapJSON);
        }
        # The consumer's layer, which Zed merges over dotless's. dotless never
        # generates it; opting in only links their repo's copy.
        // lib.optionalAttrs cfg.userSettings {
          "zed/settings.json".source = config.lib.file.mkOutOfStoreSymlink "${userDir}/settings.json";
        }
    );
  };
}
