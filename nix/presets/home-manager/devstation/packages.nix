{
  pkgs,
  lib,
  osConfig ? null,
  ...
}:

# NOTE Some packages listed here are defined at the flake overlay
#   and thus may not appear when looked them up in nixpkgs.

{
  home.packages =
    with pkgs;
    [
      aspell-with-dicts
      diffnav
      entr
      fonts
      forgejo-cli
      fzf
      git
      git-extras
      git-lfs
      just
      man-pages-posix
      latex-with-packages # needed for org-export commands in emacs
      libfaketime
      pass # TODO check out bitwarden-cli?
      pre-commit

      # git pr, pr-diff, pr-review - what the gh-dash `d`/`R` keys call.
      # hiPrio because git-extras ships its own, lesser `git-pr` (it only checks
      # a PR out); ours supersedes it deliberately, and buildEnv refuses to
      # guess between two bin/git-pr.
      (lib.hiPrio pr-tools)
      tree-sitter
      # glab-tui is gh-dash for GitLab and GitHub; it calls out to whichever of
      # these two the remote names, so both travel with it.
      glab
      glab-tui
      tea-dash
      tealdeer
      # lowPrio: the emulator bundles its own qemu-img, which collides with the
      # general one in toolchains.ops. Everything else here is unique, so the
      # ops build wins and the rest of the SDK is unaffected.
      (lib.lowPrio toolchains.android)
      toolchains.kotlin
      toolchains.lean
      toolchains.lisp
      toolchains.lua
      toolchains.markdown
      toolchains.ops
      toolchains.postgresql
      toolchains.python
      toolchains.rust
      cargo-warm # pre-fetches pkgs.rust-batteries into ~/.cargo
      toolchains.shell
      toolchains.typescript
      toolchains.web
      yq
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [
      linux-manual
      man-pages
      wikiman # TODO see how to install it with additional sources (tldr, arch)
      wol
      xclip
      xsel
    ]
    # HomeManager doesn't uses `nix.enable` so we have to add it manually (from the overlay)
    # but on NixOS systems we do have Nix at the system level so we don't want to add it
    ++ (if osConfig != null then [ ] else [ nix ]);
}
