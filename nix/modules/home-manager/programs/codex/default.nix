{
  inputs,
  lib,
  pkgs,
  ...
}:

let
  # Shared, harness-agnostic agent knowledge - the same skills, rules, and MCP
  # server Claude Code uses. See ../agentic/knowledge.nix.
  knowledge = import ../agentic/knowledge.nix { inherit pkgs inputs lib; };
in
{
  programs.codex = {
    enable = lib.mkDefault true;
    package = lib.mkDefault pkgs.codex;

    # Skills shared verbatim with Claude Code / opencode (same SKILL.md format)
    # -> $CODEX_HOME/skills/<name>/.
    skills = knowledge.skills;

    # Global rules via AGENTS.md (Codex reads $CODEX_HOME/AGENTS.md). One mechanism,
    # so the rule set is not duplicated into a separate rules/ tree.
    context = knowledge.agentsMd;

    # Codex writes its own keys back to config.toml (project trust_level,
    # migration prompts). An immutable store symlink makes that fail, so merge
    # declared settings into a real file at activation. Declared values win.
    mutableSettings = true;

    # config.toml. Native OpenAI: Codex uses its built-in `openai` provider and
    # reads OPENAI_API_KEY (exported from sops in the devstation preset). The model
    # is intentionally left unpinned so Codex tracks its own current default; pin it
    # here (e.g. model = "gpt-5.6";) if you want a fixed one.
    settings = {
      # Marks the tmux window / wezterm tab when Codex waits on a human, and
      # notifies on a finished turn. Codex hands the program one JSON payload
      # naming the event; the adapter is shared with Claude Code and opencode.
      notify = [ "${pkgs.codex-attention}/bin/codex-attention" ];

      # Forgejo MCP, the same server Claude Code uses. No `env` block: the
      # forgejo-mcp child inherits FORGEJO_ACCESS_TOKEN from Codex's environment,
      # which the sops-sourced shell exports.
      mcp_servers.forgejo = {
        command = knowledge.forgejo.bin;
        args = knowledge.forgejo.args;
      };

      tui = {
        # Inline, never the alternate screen: terminal scrollback survives, so
        # tmux copy mode scrolls the conversation. Same call as Claude Code's
        # `tui = "default"`.
        alternate_screen = "never";

        # Keyboard map. Undocumented upstream; the action inventory and defaults
        # come from codex-rs/tui/src/keymap.rs. Unknown action names are dropped
        # silently, conflicts abort startup.
        keymap = {
          global = {
            # Defaults sit on ctrl-t, which tmux owns as prefix2 - the transcript
            # was simply unreachable.
            open_transcript = "alt-t";

            # Agent command center: fork, resume, new task, new worktree. No
            # default binding at all.
            open_agents = "alt-a";

            find_transcript = [
              "f3"
              "leader f"
            ];

            # Composer vim mode, off by default and otherwise unreachable.
            toggle_vim_mode = "leader v";

            # `leader y` copies the reply, as in opencode. leader is ctrl-x.
            copy = [
              "ctrl-o"
              "leader y"
            ];
          };

          # Transcript overlay. h/k, not vim's j/k.
          pager = {
            scroll_up = [
              "up"
              "h"
            ];
            scroll_down = [
              "down"
              "k"
            ];
            # ctrl-b is the tmux prefix; alt-v/ctrl-v page as in Emacs.
            page_up = [
              "page-up"
              "alt-v"
              "shift-space"
            ];
            page_down = [
              "page-down"
              "ctrl-v"
              "space"
            ];
            close_transcript = "alt-t";
          };

          # Pickers and popups. ctrl-h/ctrl-k mirror the wezterm list_nav table.
          list = {
            move_up = [
              "up"
              "ctrl-h"
              "ctrl-p"
              "h"
            ];
            move_down = [
              "down"
              "ctrl-k"
              "ctrl-n"
              "k"
            ];
            move_left = [
              "left"
              "ctrl-j"
              "j"
            ];
            move_right = [
              "right"
              "ctrl-l"
              "l"
            ];
          };

          # `h` is list-up now, so hide moves off it. codex validates each
          # context alone, so this collision would have been silent.
          agents.hide = "m";

          vim_normal = {
            move_up = [
              "h"
              "up"
            ];
            move_down = [
              "k"
              "down"
            ];
            move_left = [
              "j"
              "left"
            ];
            move_right = [
              "l"
              "right"
            ];
          };

          vim_operator = {
            motion_up = "h";
            motion_down = "k";
            motion_left = "j";
            motion_right = "l";
          };
        };
      };
    };
  };
}
