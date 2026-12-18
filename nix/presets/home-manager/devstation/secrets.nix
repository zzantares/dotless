{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Agents whose Forgejo MCP needs the token. claude-code's MCP wraps its binary
  # (dies when package is null), so gate on that; Codex ships its own binary.
  usesForgejoMcp = config.programs.claude-code.package != null || config.programs.codex.enable;
in
{
  # opencode (OpenRouter provider) + pi
  sops.secrets.openrouter_api_key = lib.mkIf config.programs.opencode.enable { };

  # GitHub API access: gh and gh-dash authenticate from GITHUB_TOKEN, and so do
  # the agents that shell out to gh. Keyed to gh rather than to any one of them,
  # since every consumer goes through it.
  sops.secrets.github_auth_token = lib.mkIf config.programs.gh.enable { };

  # The same for GitLab: glab authenticates from GITLAB_TOKEN, and glab-tui
  # through glab.
  sops.secrets.gitlab_auth_token = lib.mkIf config.dotless.programs.glab.enable { };

  # Native OpenAI key for Codex. Add it with `sops secrets/<profile>/secrets.yaml`.
  sops.secrets.openai_api_key = lib.mkIf config.programs.codex.enable { };

  sops.secrets.forgejo_mcp_token = lib.mkIf usesForgejoMcp { };

  sops.templates.env.content =
    lib.optionalString config.programs.gh.enable ''
      export GITHUB_TOKEN="${config.sops.placeholder.github_auth_token}"; # gh, gh-dash, octo.nvim
    ''
    + lib.optionalString config.dotless.programs.glab.enable ''
      export GITLAB_TOKEN="${config.sops.placeholder.gitlab_auth_token}"; # glab, glab-tui
    ''
    + lib.optionalString config.programs.opencode.enable ''
      export OPENROUTER_API_KEY="${config.sops.placeholder.openrouter_api_key}"; # opencode, pi
    ''
    + lib.optionalString config.programs.codex.enable ''
      export OPENAI_API_KEY="${config.sops.placeholder.openai_api_key}"; # Codex
    ''
    + lib.optionalString usesForgejoMcp ''
      export FORGEJO_ACCESS_TOKEN="${config.sops.placeholder.forgejo_mcp_token}";
    '';

  # nix's github: fetcher hits api.github.com: 60 calls/hr per IP anonymously.
  # It reads credentials only from access-tokens, never $GITHUB_TOKEN. !include
  # keeps the token out of the store and no-ops before sops renders it.
  sops.templates.nix-access-tokens = lib.mkIf config.programs.gh.enable {
    content = "access-tokens = github.com=${config.sops.placeholder.github_auth_token}";
  };

  nix = lib.mkIf config.programs.gh.enable {
    # only used to validate the generated nix.conf at build time
    package = lib.mkDefault pkgs.nix;
    extraOptions = "!include ${config.sops.templates.nix-access-tokens.path}";
  };

  # Load the env secrets into the shell environment. .zshenv, not .zshrc: gh and
  # the agents also run from non-interactive shells, which read neither .zshrc
  # nor .zprofile. The guard covers the login where sops has yet to render.
  programs.zsh.envExtra = lib.mkBefore ''
    # source externally supplied env vars
    if [[ -f "${config.sops.templates.env.path}" ]]; then
      source "${config.sops.templates.env.path}"
    fi
  '';
}
