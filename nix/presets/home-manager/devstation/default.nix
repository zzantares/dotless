{
  profile,
  pkgs,
  lib,
  config,
  ...
}:

let
  diffnavConfigs =
    lib.mapAttrs
      (
        mode: theme:
        pkgs.writeText "diffnav-config-${mode}.yml" ''
          ui:
            sideBySide: false
            theme: ${theme}
        ''
      )
      {
        dark = "nord";
        light = "builtin_solarized_light";
      };

  diffnavActive = "${config.xdg.configHome}/diffnav/config.yml";
in
{
  imports = [
    ./../base
    ./../../../modules/home-manager/appearance
    ./../../../modules/home-manager/dotfiles
    ./../../../modules/home-manager/programs/git
    ./../../../modules/home-manager/programs/git-wt
    ./../../../modules/home-manager/programs/jujutsu
    ./../../../modules/home-manager/programs/tmux
    ./../../../modules/home-manager/programs/herdr
    ./../../../modules/home-manager/programs/sesh
    ./../../../modules/home-manager/programs/zsh
    ./../../../modules/home-manager/programs/bat
    ./../../../modules/home-manager/email
    ./../../../modules/home-manager/programs/alacritty
    ./../../../modules/home-manager/programs/wezterm
    ./../../../modules/home-manager/programs/ghostty
    ./../../../modules/home-manager/programs/emacs
    ./../../../modules/home-manager/programs/zed
    ./../../../modules/home-manager/programs/doom
    ./../../../modules/home-manager/programs/nvim
    ./../../../modules/home-manager/programs/fourmolu
    ./../../../modules/home-manager/programs/glab
    ./../../../modules/home-manager/programs/claude-code
    ./../../../modules/home-manager/programs/opencode
    ./../../../modules/home-manager/programs/codex
    ./../../../modules/home-manager/programs/pi
    ./clojure.nix
    ./packages.nix
    ./secrets.nix
  ];

  # Light/dark palette switching. Both platforms have a provider; anything
  # else has none, so it would have nothing to follow.
  dotless.appearance.enable = lib.mkDefault (
    pkgs.stdenv.hostPlatform.isLinux || pkgs.stdenv.hostPlatform.isDarwin
  );

  fonts.fontconfig = {
    enable = true;
    defaultFonts = {
      serif = [
        "Noto Serif"
        "DejaVu Serif"
      ];

      sansSerif = [
        "Overpass, Light"
        "Ubuntu Sans, Light"
        "Overpass"
        "Ubuntu Sans"
        "Ubuntu"
      ];

      monospace = [
        "JetBrains Mono"
        "Overpass Mono"
        "Cascadia Code"
        "Inconsolata, Regular"
        "Ubuntu Mono"
      ];
    };
  };

  home.sessionPath = [
    "${config.xdg.configHome}/emacs/bin"
    "${config.home.homeDirectory}/.cargo/bin"
    "${config.home.homeDirectory}/.local/bin"
  ];

  # gh-dash reads this path instead of its default, so the switch hook can own
  # a copy. Guarded: with no hook to write it, the path would not exist.
  home.sessionVariables =
    lib.optionalAttrs config.dotless.appearance.enable {
      GH_DASH_CONFIG = "${config.xdg.configHome}/gh-dash/config-active.yml";
    }
    // {
      DOTFILES_FLAKE_ROOT = lib.mkDefault "${config.home.homeDirectory}/${profile.flakeRoot}";
      ASPELL_CONF = lib.mkDefault "data-dir ${pkgs.aspell-with-dicts}/lib/aspell";

      # Improves Ansible interaction
      ANSIBLE_FORCE_COLOR = lib.mkDefault "True";
      ANSIBLE_STDOUT_CALLBACK = lib.mkDefault "yaml";
      ANSIBLE_SSH_ARGS = lib.mkDefault "-o ControlMaster=auto -o ControlPersist=60s -F ${config.home.homeDirectory}/.ssh/config";
      ANSIBLE_REMOTE_USER = lib.mkDefault config.home.username;

      # Speed up Emacs LSP: https://emacs-lsp.github.io/lsp-mode/page/performance/#use-plists-for-deserialization
      LSP_USE_PLISTS = lib.mkDefault "true";

      # AGP resolves the SDK from ANDROID_HOME when a project has no
      # local.properties, so a fresh checkout builds with no per-project setup.
      # ANDROID_SDK_ROOT is the name older tooling still looks for.
      ANDROID_HOME = lib.mkDefault "${pkgs.android-sdk}/libexec/android-sdk";
      ANDROID_SDK_ROOT = lib.mkDefault "${pkgs.android-sdk}/libexec/android-sdk";
      JAVA_HOME = lib.mkDefault pkgs.jdk.home;
    };

  # Crates pinned for offline use (pkgs.rust-batteries), reachable two ways.
  # `cargo-warm` pre-fetches them into ~/.cargo so plain `cargo` resolves them
  # offline; `cargo-offline` serves them from the nix store, which survives a
  # wiped ~/.cargo and a fresh machine. The store route needs its own
  # CARGO_HOME: Cargo source replacement is all-or-nothing, so in ~/.cargo it
  # would stop undeclared crates resolving even with a connection.
  home.file.".cargo-offline/config.toml".source = pkgs.rust-batteries;

  home.shellAliases = {
    cargo-offline = "CARGO_HOME=${config.home.homeDirectory}/.cargo-offline cargo";
  }
  // (profile.shellAliases or { });

  # `gh dash` resolves only via ~/.local/share/gh/extensions, not PATH.
  # programs.gh-dash already declares itself in programs.gh.extensions, so
  # enabling gh wires the dispatch - and installs the gh CLI.
  programs.gh = {
    enable = true;

    # Stacked PRs, from github/gh-stack. gh-dash adds itself to this list from
    # its own module, and the lists merge.
    extensions = [ pkgs.gh-stack ];

    # github remotes here are ssh: the https-only helper is dead weight.
    gitCredentialHelper.enable = false;
    settings.git_protocol = "ssh";
  };

  # diffnav reads config.yml and overrides only the keys it names, so the rest
  # of its defaults stand. Unified beats side-by-side at this terminal width;
  # `s` still toggles per session.
  #
  # The theme also picks the diff colours: added lines take the tint's Green
  # darkened 80%, removed its Red, changed words the Bright pair halved.
  # tokyo_night's `Green` is a teal; dracula's is neon.
  #
  # config.yml is written by the switch hook rather than linked, since diffnav
  # reads it once at startup - only a new run picks up a change.
  xdg.configFile = lib.mkMerge [
    (lib.mapAttrs' (mode: file: {
      name = "diffnav/config-${mode}.yml";
      value.source = file;
    }) diffnavConfigs)

    # gh-dash's light side: the sections and keybindings below, with a
    # Solarized Light palette merged in. Its dark side is the config.yml
    # home-manager already writes, whose default palette suits a dark
    # terminal.
    {
      "gh-dash/config-light.yml".source = (pkgs.formats.yaml { }).generate "gh-dash-light.yml" (
        lib.recursiveUpdate config.programs.gh-dash.settings {
          theme.colors = {
            text = {
              primary = "#586e75";
              secondary = "#657b83";
              inverted = "#fdf6e3";
              faint = "#93a1a1";
              warning = "#b58900";
              success = "#859900";
            };
            background.selected = "#eee8d5";
            border = {
              primary = "#657b83";
              secondary = "#93a1a1";
              faint = "#eee8d5";
            };
          };
        }
      );
    }
  ];

  dotless.appearance.fallbacks.diffnav = {
    source = diffnavConfigs.dark;
    target = diffnavActive;
  };

  dotless.appearance.hooks.diffnav = ''
    install -m644 "${config.xdg.configHome}/diffnav/config-$mode.yml" \
      ${lib.escapeShellArg diffnavActive}
  '';

  # Startup-read as well.
  dotless.appearance.hooks.gh-dash = ''
    if [ "$mode" = light ]; then
      source="${config.xdg.configHome}/gh-dash/config-light.yml"
    else
      source="${config.xdg.configHome}/gh-dash/config.yml"
    fi

    install -m644 "$source" \
      ${lib.escapeShellArg "${config.xdg.configHome}/gh-dash/config-active.yml"}
  '';

  programs.gh-dash.enable = true;
  programs.gh-dash.settings = {
    # Render the `D` diff view through diffnav: a GitHub-style pager with a file
    # tree for navigating large PRs per-file/per-directory. diffnav renders through
    # delta, but passes its own styles, so only keys it omits read `[delta]`.
    # (Its keybindings are patched to Colemak via nix/overlays/default.nix, matching
    # the universal keys below.) Swap back to `delta` for a plain scrolling diff.
    pager.diff = "diffnav";

    # Colemak-flavored navigation (cf. the aerospace workspace bindings):
    #   h = up, k = down, j = left (prev section), l = right (next section).
    # gh-dash rebinds a builtin by *replacing* its key list, so these four form a
    # clean permutation of the defaults. Trade-off: only one key per builtin is
    # settable, so the arrow-key fallback for these actions is dropped.
    keybindings.universal = [
      {
        key = "h";
        builtin = "up";
      }
      {
        key = "k";
        builtin = "down";
      }
      {
        key = "j";
        builtin = "prevSection";
      }
      {
        key = "l";
        builtin = "nextSection";
      }
      # R is worth more as "review" than as "refresh all" - r already refreshes
      # the current section, and ctrl+r sits next to it.
      {
        key = "ctrl+r";
        builtin = "refreshAll";
      }
    ];

    # R - review the highlighted PR in nvim (pr-review, from pkgs.pr-tools):
    # octo.nvim for inline comments, suggestions and approve, run inside the
    # same worktree `d` diffs, so both keys read one checkout at the PR head.
    # octo is the one piece a consumer wires up themselves - dotless owns no
    # neovim config to put it in - so `R` opens nvim with `Octo` undefined
    # until they do.
    #
    # b and B drive src/bin/pr-brief (Phase 1 of the review flow), which no
    # consumer has yet - it is unwritten, so both keys fail today:
    #   b — generate/refresh the briefing for the highlighted PR into the local
    #       inbox (idempotent: skips if the PR is unchanged since last brief), then
    #       show it in a pager. gh-dash runs these via tea.ExecProcess, which hands
    #       pr-brief the real terminal, so the pager takes over the screen — quit
    #       it (q) to drop back to the dashboard.
    #   B — same, then open the briefing file in the editor (-o) instead of paging.
    # gh-dash runs these with the row's template vars; {{.RepoName}} is owner/repo
    # and {{.PrNumber}} is the PR number, which pr-brief accepts as owner/repo#123.
    prs = [
      # diffnav opens `o` against its working directory, which is wherever
      # gh-dash was launched - the wrong revision for every PR. pr-diff runs it
      # from the PR's own sibling worktree instead, so `o` lands on the file as
      # the PR leaves it, editable. `D` keeps the plain `gh pr diff` pipe, for
      # a look that needs no worktree, and for a repo with no local clone.
      {
        key = "D";
        builtin = "diff";
      }
      {
        key = "d";
        name = "diff at PR head";
        command = "pr-diff {{.RepoName}}#{{.PrNumber}}";
      }
      {
        key = "R";
        name = "review in nvim";
        command = "pr-review {{.RepoName}}#{{.PrNumber}}";
      }
      # The Emacs half of `R`, via pkgs.pr-tools: the forge's diff opens at
      # once, and the first file asked for checks the PR out - the worktree `d`
      # and `R` already share. Needs the emacs module's daemon running.
      {
        key = "e";
        name = "review in Emacs";
        command = "pr-nitpick {{.RepoName}}#{{.PrNumber}}";
      }
      {
        key = "b";
        name = "brief PR";
        command = "pr-brief {{.RepoName}}#{{.PrNumber}}";
      }
      {
        key = "B";
        name = "brief + open";
        command = "pr-brief -o {{.RepoName}}#{{.PrNumber}}";
      }
    ];

    # Starter sections (mirror gh-dash's own defaults); edit to taste.
    prSections = [
      {
        title = "My Pull Requests";
        filters = "is:open author:@me";
      }
      {
        title = "Needs My Review";
        filters = "is:open review-requested:@me";
      }
      {
        title = "Involved";
        filters = "is:open involves:@me -author:@me";
      }
    ];

    issuesSections = [
      {
        title = "My Issues";
        filters = "is:open author:@me";
      }
      {
        title = "Assigned";
        filters = "is:open assignee:@me";
      }
      {
        title = "Involved";
        filters = "is:open involves:@me -author:@me";
      }
    ];
  };

  # A systemd service to update tldr cache
  systemd.user.services.tldr-cache-update = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit = {
      Description = "Update tldr cache.";
      After = [ "network.target" ];
    };

    Service = {
      # Skip the update if the cache was refreshed within the last day
      ExecCondition = pkgs.writeShellScript "tldr-cache-age-check" ''
        cache_dir="${config.xdg.cacheHome}/tealdeer"
        if [[ -d "$cache_dir" ]] && [[ -z "$(find "$cache_dir" -maxdepth 0 -mmin +1440)" ]]; then
          exit 1
        fi
      '';
      ExecStart = "${pkgs.tealdeer}/bin/tldr --update";
      Type = "oneshot";
      TimeoutStartSec = 10;
    };

    Install.WantedBy = [ "default.target" ];
  };

  # A systemd timer to constantly trigger the service that updates the tldr cache
  systemd.user.timers.tldr-cache-update = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit.Description = "Keep tldr cache fresh.";
    Timer.OnCalendar = "12:30";
    Install.WantedBy = [ "timers.target" ];
  };

  programs.gpg.enable = true;

  services.gpg-agent = {
    enable = true;
    maxCacheTtl = 14400;
    defaultCacheTtl = 1200;
    enableZshIntegration = true;
    grabKeyboardAndMouse = lib.mkIf pkgs.stdenv.hostPlatform.isLinux true;
    pinentry.package = lib.mkDefault (
      if pkgs.stdenv.hostPlatform.isDarwin then pkgs.pinentry_mac else pkgs.pinentry-curses
    );
  };

  programs.zellij = {
    enable = true;
    enableZshIntegration = false; # see: https://github.com/zellij-org/zellij/discussions/1721
    settings = {
      simplified_ui = true;
      default_shell = "${config.programs.zsh.package}/bin/zsh";
      mouse_mode = false;
      scroll_buffer_size = 10000;
      copy_command = lib.mkIf pkgs.stdenv.hostPlatform.isLinux "xclip -selection clipboard";

      # pane_frames = true;
      theme = "one-half-dark";
      default_layout = "compact";
    };
  };

  programs.pgcli = {
    # TODO apparently after an update the package is broken but since we don't use it much can be disabled
    enable = false;
    settings = {
      main = {
        timing = true;
        multi_line = true;
        generate_aliases = true;
        smart_completion = true;
        use_local_timezone = false;
        destructive_warning = true;
        destructive_statements_require_transaction = true;
        log_file = "${config.xdg.cacheHome}/pgcli/log";
        casing_file = "${config.xdg.cacheHome}/pgcli/casing";
        history_file = "${config.xdg.cacheHome}/pgcli/history";
      };
    };
  };

  # The database is a nix store artifact from ghcWithHoogle, so it only changes
  # on rebuild - there is nothing for a refresh timer to do.
  systemd.user.services.hoogle = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit = {
      Description = "Start a local Hoogle server.";
      After = [ "network.target" ];
    };

    Service = {
      Type = "simple";
      Restart = "always";
      WorkingDirectory = "/tmp";
      ExecStart = "${pkgs.toolchains.haskell}/bin/hoogle server --port 8123 --local --haskell";
      StandardOutput = "journal";
      StandardError = "journal";
    };

    Install.WantedBy = [ "default.target" ];
  };

  # AGP downloads its own aapt2 from Google Maven and that binary cannot start
  # on NixOS. The override has to be a *Gradle* property: a line in
  # local.properties is ignored, and nixpkgs' GRADLE_OPTS recipe does not work
  # (NixOS/nixpkgs#402297). GRADLE_USER_HOME's gradle.properties outranks a
  # project's own, so every build picks this up; `-P' on the command line still
  # wins if a project needs a different aapt2.
  home.file.".gradle/gradle.properties".text =
    let
      buildToolsVersion = lib.getVersion (lib.head pkgs.android-composition.build-tools);
      sdk = "${pkgs.android-sdk}/libexec/android-sdk";
    in
    ''
      android.aapt2FromMavenOverride=${sdk}/build-tools/${buildToolsVersion}/aapt2

      # AGP calls the override above an unsupported project option and warns on
      # every build and every Studio sync. The warning is about the line above,
      # which is not optional here, so it is noise - suppressed beside the
      # cause rather than in each project's own gradle.properties.
      android.sync.suppressAgpWarnings=UNSUPPORTED_PROJECT_OPTION_USE
    '';

  # We put this here because it only makes sense on devstations
  programs.opencode.settings = {
    # Mirrors the set declared for claude-code's lspServers, so both harnesses
    # see the same languages. Store paths, not bare names, so a server resolves
    # without its toolchain in the profile - hls stays a bare wrapper call on
    # purpose, since it picks the GHC the project asks for.
    lsp = {
      hls = {
        command = [
          "haskell-language-server-wrapper"
          "--lsp"
        ];
        extensions = [
          ".hs"
        ];
      };

      typescript = {
        command = [
          (lib.getExe' pkgs.typescript-language-server "typescript-language-server")
          "--stdio"
        ];
        extensions = [
          ".ts"
          ".tsx"
          ".mts"
          ".cts"
          ".js"
          ".jsx"
          ".mjs"
          ".cjs"
        ];
      };

      rust-analyzer = {
        command = [ (lib.getExe' pkgs.rust-analyzer "rust-analyzer") ];
        extensions = [ ".rs" ];
      };

      kotlin = {
        command = [ (lib.getExe' pkgs.kotlin-lsp "kotlin-lsp") ];
        extensions = [
          ".kt"
          ".kts"
        ];
      };

      lua = {
        command = [ (lib.getExe' pkgs.lua-language-server "lua-language-server") ];
        extensions = [ ".lua" ];
      };

      pyright = {
        command = [
          (lib.getExe' pkgs.pyright "pyright-langserver")
          "--stdio"
        ];
        extensions = [
          ".py"
          ".pyi"
        ];
      };

      nixd = {
        command = [ (lib.getExe' pkgs.nixd "nixd") ];
        extensions = [ ".nix" ];
      };

      lean = {
        command = [
          (lib.getExe' pkgs.toolchains.lean "lake")
          "serve"
        ];
        extensions = [ ".lean" ];
      };
    };
  };

  # Workaround for: https://github.com/Mic92/sops-nix/issues/687
  systemd.user.services.sops-nix-starter = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit = {
      Description = "Trigger sops-nix after login (decryption at startup workaround)";
      After = [ "default.target" ];
    };

    Service = {
      Type = "oneshot";
      RemainAfterExit = "yes";
      ExecStart = "${pkgs.systemd}/bin/systemctl --user start sops-nix.service";
    };

    Install.WantedBy = [ "default.target" ];
  };
}
