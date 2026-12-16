{
  profile,
  config,
  pkgs,
  lib,
  ...
}:

let
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;

  enabled = config.programs.emacs.enable;

  # Doom's config.el reads this at init time. Neither systemd nor launchd sources
  # the shell, so home.sessionVariables never reaches the daemon.
  flakeRoot = "${config.home.homeDirectory}/${profile.flakeRoot}";

  # The Doom revision boom will clone, read off the package so this module does
  # not need `inputs'. Set from the doomemacs flake input in nix/overlays.
  doomRev = pkgs.boom.doomRev;
  doomRevShort = builtins.substring 0 9 doomRev;
in

{
  # TODO Should look into keeping these files on the dotfiles repo
  # - per-machine projects: projectile-known-projects-file (~/.config/emacs/.local/cache/projectile.projects)
  # - custom dictionary: spell-fu-directory (~/.config/emacs/.local/etc/spell-fu)
  programs.emacs = {
    enable = lib.mkDefault true;

    # macOS gets the emacs-plus patch stack (undecorated frame, system
    # appearance, NS colors, Doom icon).
    #
    # Linux defaults to pgtk, a native Wayland client: pkgs.emacs is GTK3+X11, so
    # every Wayland session runs it through XWayland, which costs a synchronous
    # app_id (workspace pinning) and correct fractional scaling. X11 sessions
    # override this back to pkgs.emacs - see the xmonad module.
    package = lib.mkDefault (if isDarwin then pkgs.emacs-plus else pkgs.emacs-pgtk);

    extraPackages =
      epkgs: with epkgs; [
        # The terminal, for Doom's :term module and claude-code-ide alike.
        # nixpkgs builds ghostel-module.so with zig, so nothing is fetched at
        # runtime, which ghostel otherwise does on first use. Doom's own :term
        # ghostel pin stays inert: `:built-in t' in packages.el sets :ignore.
        ghostel
        evil-ghostel

        # Doom's :tools pdf otherwise compiles epdfinfo on first use; the
        # nixpkgs build ships it prebuilt against poppler.
        pdf-tools

        # Queries the local kiwix-serve over HTTP, so it reads the same pinned
        # ZIMs as the browser instead of a second copy of the docs. Configured
        # in the dotless Doom module's kiwix part.
        kiwix

        # Curated, not `with-all-grammars`: that builds 290+ grammars and breaks
        # whenever a single upstream tarball 404s. Covers every language our Doom
        # :lang modules enable, plus the config formats we read.
        (treesit-grammars.with-grammars (
          g: with g; [
            tree-sitter-bash
            tree-sitter-c
            tree-sitter-clojure
            tree-sitter-commonlisp
            tree-sitter-cpp
            tree-sitter-css
            tree-sitter-dhall
            tree-sitter-dockerfile
            tree-sitter-elisp
            tree-sitter-erlang
            tree-sitter-fennel
            tree-sitter-fsharp
            tree-sitter-gherkin
            tree-sitter-ghostty
            tree-sitter-go
            tree-sitter-graphql
            tree-sitter-haskell
            tree-sitter-hcl # Terraform / HCL
            tree-sitter-html
            tree-sitter-javascript
            tree-sitter-jinja2
            tree-sitter-json
            tree-sitter-kotlin
            tree-sitter-latex
            tree-sitter-lua
            tree-sitter-make
            tree-sitter-markdown
            tree-sitter-markdown-inline
            tree-sitter-mermaid
            tree-sitter-nginx
            tree-sitter-nix
            tree-sitter-ocaml
            tree-sitter-odin
            tree-sitter-opam
            tree-sitter-org
            tree-sitter-purescript
            tree-sitter-python
            tree-sitter-rust
            tree-sitter-scheme # Guile / Scheme
            tree-sitter-sql
            tree-sitter-sshclientconfig
            tree-sitter-toml
            tree-sitter-tsx
            tree-sitter-typescript
            tree-sitter-xml
            tree-sitter-yaml
            tree-sitter-zig
          ]
        ))

        # Batched PR reviews from Emacs; see nix/pkgs/emacs/nitpick. Its default
        # bindings are opt-in: `(nitpick-mode 1)' in your own config.
        nitpick

        # nitpick's file list, parsing and folding, on its own.
        diffwalk
      ];
  };

  # The daemon runs on both platforms: systemd user service on Linux, launchd
  # agent on darwin, both from home-manager's services.emacs. `package` is left
  # at its default, programs.emacs.finalPackage, so the daemon carries
  # extraPackages - pinning it to programs.emacs.package dropped them.
  services.emacs = {
    enable = lib.mkDefault enabled;

    # Pin the daemon's user-emacs-directory to Doom's XDG dir. Emacs falls back
    # to ~/.emacs.d whenever that exists, and the daemon starts at login - before
    # Doom is installed - creating it and permanently shadowing ~/.config/emacs.
    extraOptions = [ "--init-directory=${config.xdg.configHome}/emacs" ];
  };

  systemd.user.services.emacs.Service.Environment = lib.mkIf isLinux [
    "DOTFILES_FLAKE_ROOT=${flakeRoot}"
  ];

  launchd.agents.emacs.config = lib.mkIf (isDarwin && config.services.emacs.enable) {
    # Start the daemon through the .app bundle rather than bin/emacs: macOS reads
    # GUI app identity from the bundle, and the daemon's frames inherit it.
    ProgramArguments = lib.mkForce (
      [
        "${config.services.emacs.package}/Applications/Emacs.app/Contents/MacOS/Emacs"
        "--fg-daemon"
      ]
      ++ config.services.emacs.extraOptions
    );

    # Ask macOS for the interactive QoS scheduling tier.
    ProcessType = "Interactive";

    EnvironmentVariables = {
      DOTFILES_FLAKE_ROOT = flakeRoot;
    };
  };

  # boom owns the Doom checkout Nix cannot. nitpick-cli is `git diff | nitpick',
  # the shell front end for the nitpick package above - a binary, so it goes on
  # PATH rather than into extraPackages. The darwin extra hands files and
  # org-protocol URLs to the daemon, built against finalPackage; doom-icon makes
  # the desktop entry's `Icon=doom` resolve.
  home.packages = lib.optionals enabled (
    [
      pkgs.boom
      pkgs.nitpick-cli
    ]
    ++ lib.optionals isDarwin [
      (pkgs.emacs-client.override { emacs = config.programs.emacs.finalPackage; })
    ]
    ++ lib.optionals isLinux [ pkgs.doom-icon ]
  );

  # A bumped pin is inert until `boom upgrade' runs, and nothing else would say
  # it moved. Notice, not action: running the upgrade here would put a network
  # clone and a full `doom sync' inside every switch, rebuild the checkout
  # unattended, and restart the daemon out from under a live session.
  home.activation.doomPinCheck = lib.mkIf enabled (
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      doomDir="${config.xdg.configHome}/emacs"
      if [[ -e "$doomDir/.git" ]]; then
        have=$(${lib.getExe pkgs.git} -C "$doomDir" rev-parse HEAD 2>/dev/null || true)
        if [[ -n "$have" && "$have" != "${doomRev}" ]]; then
          warnEcho "Doom pin is ${doomRevShort}, checkout is ''${have:0:9}. Run 'boom upgrade' to apply."
        fi
      fi
    ''
  );

  # Add our own desktop entry in order to use Emacs Doom icon
  xdg.desktopEntries.emacs = lib.mkIf isLinux {
    name = "Emacs";
    genericName = "Text Editor";
    comment = "An extensible, customizable, free/libre text editor";
    type = "Application";
    exec = "emacsclient -c -a emacs %F";
    icon = "doom";
    terminal = false;

    settings = {
      StartupWMClass = "Emacs";
    };

    categories = [
      "Development"
      "TextEditor"
    ];

    mimeType = [
      "text/english"
      "text/plain"
      "text/x-makefile"
      "text/x-c++hdr"
      "text/x-c++src"
      "text/x-chdr"
      "text/x-csrc"
      "text/x-java"
      "text/x-moc"
      "text/x-pascal"
      "text/x-tcl"
      "text/x-tex"
      "application/x-shellscript"
      "text/x-c"
      "text/x-c++"
    ];
  };
}
