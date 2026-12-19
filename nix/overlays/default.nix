{ inputs, ... }:

final: prev:

let
  system = prev.stdenv.hostPlatform.system;

  hsLib = final.haskell.lib.compose;

  # nixpkgs generates its Haskell set from a Hackage snapshot pinned in
  # pkgs/data/misc/hackage/pin.json, months behind Hackage, so a recent
  # release is absent from every compiler's set. Overridden for this set
  # only, leaving pkgs.all-cabal-hashes and its other consumers alone.
  hackagePin = import ../hackage-snapshot.nix;

  hackageSnapshot = final.fetchurl {
    url = "https://github.com/commercialhaskell/all-cabal-hashes/archive/${hackagePin.rev}.tar.gz";
    inherit (hackagePin) hash;
  };

  # hs-bindgen and its Well-Typed siblings all postdate nixpkgs' snapshot,
  # so the whole family comes from the newer one above.
  haskellOverrides = hself: hsuper: {
    c-expr-runtime = hself.callHackage "c-expr-runtime" "0.2.0.0" { };
    c-expr-dsl = hself.callHackage "c-expr-dsl" "0.2.0.0" { };
    # Test-suite bound is QuickCheck <2.16; nixpkgs now ships 2.16.0.0.
    # Tests pass against it. Drop when upstream relaxes the bound.
    doxygen-parser = hsLib.doJailbreak (hself.callHackage "doxygen-parser" "0.1.2" { });
    hs-bindgen-runtime = hself.callHackage "hs-bindgen-runtime" "1.0.0.0" { };

    # Its test suite needs optics, whose own tests fail on ghc912 in
    # nixpkgs, and build-tool-depends on the hs-bindgen-cli it builds.
    hs-bindgen = hsLib.dontCheck (hself.callHackage "hs-bindgen" "1.0.0.0" { });

    # build-type: Configure; its script probes for llvm-config on PATH.
    # Its test suite pins tasty <1.5.4 against nixpkgs' 1.5.4.
    libclang-bindings = hsLib.dontCheck (
      hsLib.addBuildTool final.llvmPackages.llvm.dev (
        hsLib.addBuildDepends [
          final.llvmPackages.libclang.lib
          final.llvmPackages.libclang.dev
        ] (hself.callHackage "libclang-bindings" "0.2.0.0" { })
      )
    );

    # Unrelated to the above: a timing-sensitive concurrency suite that
    # fails at random, on 9.10 too, taking the batteries closure with it.
    threads = hsLib.dontCheck hsuper.threads;

    # Same QuickCheck <2.16 test bound as doxygen-parser, but these come
    # from nixpkgs itself, which has not jailbroken them yet. They all sit
    # in the batteries closure.
    debruijn = hsLib.doJailbreak hsuper.debruijn;
    fin = hsLib.doJailbreak hsuper.fin;
    skew-list = hsLib.doJailbreak hsuper.skew-list;
    vec = hsLib.doJailbreak hsuper.vec;
  };
in

{
  nix = final.nixVersions.latest;

  # Our nixpkgs pin predates the fix for afew's `man` output, which sphinxHook
  # leaves empty, failing the build. Mirrors nixpkgs master (NixOS/nixpkgs#573479);
  # drop it on the next nixpkgs bump.
  afew = prev.afew.overrideAttrs (old: {
    sphinxRoot = "docs";
    postInstall = (old.postInstall or "") + ''
      sphinx-build -b man docs docs/build/man
      install -Dm644 docs/build/man/*.1 -t $man/share/man/man1/
    '';
  });

  # rustPlatform's cargoSetupHook now forces crates onto system libraries
  # (AWS_LC_SYS_USE_SYSTEM=1 and friends), and aws-lc-sys 0.45 panics when it
  # finds none. Mirrors nixpkgs master (NixOS/nixpkgs#584667); drop it on the
  # next nixpkgs bump.
  codex = prev.codex.overrideAttrs (old: {
    buildInputs = old.buildInputs ++ [
      final.aws-lc
      final.oniguruma
      final.sqlite
      final.zstd
    ];
  });

  myHaskellPackages = final.haskell.packages.ghc912.override {
    all-cabal-hashes = hackageSnapshot;
    overrides = haskellOverrides;
  };

  # nixpkgs' default set moved to GHC 9.12, whose bundled time and Cabal-syntax
  # outrun the bounds these two declare. hadolint needs both; they build fine.
  # Drop them once unstable catches up.
  haskellPackages = prev.haskellPackages.override (old: {
    overrides = final.lib.composeExtensions (old.overrides or (_: _: { })) (
      hself: hsuper: {
        language-docker = hsLib.doJailbreak hsuper.language-docker;
        spdx = hsLib.doJailbreak hsuper.spdx;
      }
    );
  });

  aspell-with-dicts = final.aspellWithDicts (
    ds: with ds; [
      en
      es
    ]
  );

  # nixpkgs pins 2.34.0, which only speaks tmux. Herdr landed upstream behind a
  # multiplexer interface (PR #550, 2026-12-02), so sesh can drive the herdr
  # this flake already ships. Drop the override once nixpkgs passes 2.38.0.
  sesh = prev.sesh.overrideAttrs (_: {
    version = "2.38.0";
    src = final.fetchFromGitHub {
      owner = "joshmedeski";
      repo = "sesh";
      tag = "v2.38.0";
      hash = "sha256-mcZzY8fTAAZvb7v3Z6Qj5gmK5KLWLZfykTp1tM/KEMg=";
    };
    vendorHash = "sha256-l7q2N97OYcb8ycUzyt2R40Tg6DXE1SQwjydUOlOgRZo=";
  });

  claude-code = final.callPackage ./../pkgs/claude-code { };

  boom = final.callPackage ./../pkgs/boom { doomRev = inputs.doomemacs.rev; };

  # Ship `nitpick' and `diffwalk' through the emacs package scope so any
  # consumer can pull them in with
  # `programs.emacs.extraPackages = epkgs: [ epkgs.nitpick ];'.
  emacsPackagesFor =
    emacs:
    (prev.emacsPackagesFor emacs).overrideScope (
      efinal: eprev: {
        # `gh' and `git' are passed from the top-level set: the emacs scope has
        # its own of each (elisp libraries), and neither is the command line
        # tool we shell out to.
        nitpick = efinal.callPackage ./../pkgs/emacs/nitpick {
          inherit (final) gh git;
          inherit (final.pr-tools) git-pr;
        };

        diffwalk = efinal.callPackage ./../pkgs/emacs/diffwalk { };

        # MELPA fetches kiwix.el from repo.or.cz, which geoblocks the UK since
        # 2025-07-25 and answers git with an HTML notice. Same commit, from the
        # emacsmirror copy. The rev follows MELPA, so an emacs-overlay bump
        # fails on the hash: re-prefetch it, or drop this if the block lifts.
        kiwix = eprev.kiwix.overrideAttrs (old: {
          src = final.fetchFromGitHub {
            owner = "emacsmirror";
            repo = "kiwix";
            inherit (old.src) rev;
            hash = "sha256-EYClMht/oe8ewTwRfVsu8W+0V5UbQfWjEWq+tJIFWqs=";
          };
        });
      }
    );

  emacsPackages = final.emacsPackagesFor final.emacs;

  # nixpkgs pins 0.9.1, which predates 0.9.5's keymap registry: there a
  # `[keybindings.<table>]` entry ADDED a key instead of moving the action, so
  # the Colemak remap in the home-manager module would leave h/j/k/l doubly
  # bound, and an uppercase key set from config never matched at all. Drop
  # this once nixpkgs catches up.
  glab-tui = prev.glab-tui.overrideAttrs (old: rec {
    version = "0.10.0";
    src = final.fetchFromGitHub {
      owner = "rcieri";
      repo = "glab-tui";
      tag = "v${version}";
      hash = "sha256-9NwXVgQi2gNMac9qxcXg2bt1JXi83Xr6lHBUz5A5f7w=";
    };
    cargoDeps = final.rustPlatform.fetchCargoVendor {
      inherit src;
      hash = "sha256-r8L4i2ZHhaktPHVWE0VWWUNmzXJ2M7fOLwdAYJkKd5w=";
    };
    # 0.10.0's unit tests shell out to git (the local PR diff, the command
    # logger, the repo-switch cache); nixpkgs' derivation has none on PATH, so
    # seven of them fail with ENOENT. Send it upstream with the version bump.
    nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ final.git ];

    # The e2e harness copies tests/mocks/{gh,glab} onto PATH to answer the API
    # calls, and both are `#!/bin/bash`, which the sandbox does not have: the
    # exec fails as ENOENT and every test waiting for a fixture times out.
    # patchShebangs skips a non-executable file, hence the chmod - the harness
    # only chmods its own copies.
    preCheck = (old.preCheck or "") + ''
      chmod +x tests/mocks/gh tests/mocks/glab
      patchShebangs tests/mocks
    '';
  });

  # herdr's copy mode, resize mode and overlay lists hard-code vim hjkl - only
  # the pane keybinds are configurable - so the Colemak directions have to be
  # patched in. Same guard and same --replace-fail discipline as diffnav below:
  # a bump that reworks these lines fails the build instead of silently
  # restoring vim. Arrow keys keep their true directions throughout.
  herdr = prev.herdr.overrideAttrs (old: {
    postPatch =
      (old.postPatch or "")
      + final.lib.optionalString (!(final.lib.hasInfix "dotless herdr keys" (old.postPatch or ""))) ''
        # dotless herdr keys

        # Copy mode. move_copy_cursor(row, col): h becomes up, j left, k down.
        substituteInPlace src/client/shell/copy_mode.rs \
          --replace-fail "'h' => self.move_copy_cursor(0, -1, outcome)," \
            "'h' => self.move_copy_cursor(-1, 0, outcome)," \
          --replace-fail "'j' => self.move_copy_cursor(1, 0, outcome)," \
            "'j' => self.move_copy_cursor(0, -1, outcome)," \
          --replace-fail "'k' => self.move_copy_cursor(-1, 0, outcome)," \
            "'k' => self.move_copy_cursor(1, 0, outcome),"

        # Resize mode, reached with prefix+r.
        substituteInPlace src/client/shell/input.rs \
          --replace-fail "KeyCode::Char('h') | KeyCode::Left => Some(crate::input::KeybindAction::ResizePaneLeft)," \
            "KeyCode::Char('j') | KeyCode::Left => Some(crate::input::KeybindAction::ResizePaneLeft)," \
          --replace-fail "KeyCode::Char('j') | KeyCode::Down => Some(crate::input::KeybindAction::ResizePaneDown)," \
            "KeyCode::Char('k') | KeyCode::Down => Some(crate::input::KeybindAction::ResizePaneDown)," \
          --replace-fail "KeyCode::Char('k') | KeyCode::Up => Some(crate::input::KeybindAction::ResizePaneUp)," \
            "KeyCode::Char('h') | KeyCode::Up => Some(crate::input::KeybindAction::ResizePaneUp),"

        # Every overlay list - the workspace navigator, help, announcements.
        # The file carries no 'h', so k -> h first leaves j -> k unambiguous.
        substituteInPlace src/client/shell/overlay_input.rs \
          --replace-fail "KeyCode::Char('k')" "KeyCode::Char('h')" \
          --replace-fail "KeyCode::Char('j')" "KeyCode::Char('k')"

        # Settings overlay: l/h walk sections, k/j walk rows. This one does
        # carry an 'h', hence the placeholder.
        substituteInPlace src/client/shell/settings.rs \
          --replace-fail "KeyCode::Char('h')" "KeyCode::Char('@')" \
          --replace-fail "KeyCode::Char('k')" "KeyCode::Char('h')" \
          --replace-fail "KeyCode::Char('j')" "KeyCode::Char('k')" \
          --replace-fail "KeyCode::Char('@')" "KeyCode::Char('j')"

        # The hints the UI prints, so they stop naming keys that moved.
        substituteInPlace src/client/shell/render.rs \
          --replace-fail '("j/k".to_owned(), key),' '("h/k".to_owned(), key),' \
          --replace-fail '("h/j/k/l w/b/e { }".to_owned(), key),' '("h/k/j/l w/b/e { }".to_owned(), key),'

        substituteInPlace src/client/shell/overlays.rs \
          --replace-fail '↑↓/j/k rows' '↑↓/h/k rows' \
          --replace-fail 'scroll j/k/↑↓/pgup/pgdn' 'scroll h/k/↑↓/pgup/pgdn'
      '';
  });

  # diffnav has no keybinding config hook (pkg/ui/keys.go is hardcoded), so the
  # only way to rebind it is to rewrite the source at build time.
  diffnav = prev.diffnav.overrideAttrs (old: {
    # `--replace-fail` makes the build fail loudly if upstream reworks these lines
    # on a `nix flake update` — the signal to re-sync this patch — rather than
    # silently reverting to vim defaults. The step-in and tab cases patch
    # behaviour, not just key strings, so a bump can also leave them matching
    # but change what surrounds them: re-read both switch cases.
    #
    # The append is guarded on a sentinel so it is idempotent: this overlay can
    # be composed onto the same pkgs set more than once (e.g. a NixOS config
    # that imports both the `nix` module and a base preset, each of which adds
    # dotless.overlays.default), which runs this overrideAttrs twice. Without
    # the guard the second pass re-appends the block and --replace-fail aborts,
    # because the first pass already rewrote 'k' -> 'h' etc.
    postPatch =
      (old.postPatch or "")
      + final.lib.optionalString (!(final.lib.hasInfix "dotless diffnav keys" (old.postPatch or ""))) ''
        # dotless diffnav keys

        # Colemak nav: h=up, k=down, j=left/out, l=right/in, as everywhere
        # else in this config (cf. gh-dash, aerospace).
        substituteInPlace pkg/ui/keys.go \
          --replace-fail 'key.WithKeys("up", "k"),' 'key.WithKeys("up", "h"),' \
          --replace-fail 'key.WithKeys("down", "j"),' 'key.WithKeys("down", "k"),' \
          --replace-fail 'key.WithKeys("h"),' 'key.WithKeys("j"),' \
          --replace-fail 'key.WithHelp("↑/k", "prev file"),' 'key.WithHelp("↑/h", "prev file"),' \
          --replace-fail 'key.WithHelp("↓/j", "next file"),' 'key.WithHelp("↓/k", "next file"),' \
          --replace-fail 'key.WithHelp("h", "collapse"),' 'key.WithHelp("j", "collapse / tree pane"),' \
          --replace-fail 'key.WithHelp("l", "expand"),' 'key.WithHelp("l", "expand / diff pane"),' \
          --replace-fail 'key.WithHelp("enter", "toggle"),' 'key.WithHelp("enter", "expand / diff pane"),' \
          --replace-fail 'key.WithHelp("tab", "switch panel"),' 'key.WithHelp("tab", "fold dir / switch panel"),'

        # `ctrl+w' is the window prefix evil gives Emacs, and the pane keys
        # above are the only way diffnav moves focus. Both, now: `C-w w'
        # toggles, `C-w j' is the tree, `C-w l' or `C-w enter' the diff.
        substituteInPlace pkg/ui/keys.go \
          --replace-fail '
        	SwitchPanel           key.Binding' '
        	SwitchPanel           key.Binding
        	WindowPrefix          key.Binding' \
          --replace-fail '
        	SwitchPanel: key.NewBinding(' '
        	WindowPrefix: key.NewBinding(
        		key.WithKeys("ctrl+w"),
        		key.WithHelp("ctrl+w", "pick pane: w/j/l"),
        	),
        	SwitchPanel: key.NewBinding('

        # Upstream leaves the three tree-navigation keys out of KeyGroups, so
        # they never reach the help panel. List them, now that they move focus.
        substituteInPlace pkg/ui/keys.go \
          --replace-fail '
        	return [][]key.Binding{{
        		keys.SwitchPanel,' '
        	return [][]key.Binding{{
        		keys.SwitchPanel,
        		keys.WindowPrefix,
        		keys.ExpandNode,
        		keys.CollapseNode,
        		keys.ToggleNode,'

        substituteInPlace pkg/ui/panes/filetree/keys.go \
          --replace-fail 'key.WithKeys("h"),' 'key.WithKeys("j"),' \
          --replace-fail 'key.WithHelp("h", "collapse"),' 'key.WithHelp("j", "collapse / tree pane"),' \
          --replace-fail 'key.WithHelp("l", "expand"),' 'key.WithHelp("l", "expand / diff pane"),' \
          --replace-fail 'key.WithHelp("enter", "toggle"),' 'key.WithHelp("enter", "expand / diff pane"),'

        # The diff pane scrolls through its own viewport keymap, not keys.go
        # above, so it needs the same Colemak nav.
        substituteInPlace pkg/ui/panes/diffviewer/diffviewer.go \
          --replace-fail 'key.WithKeys("up", "k", "ctrl+y"),' 'key.WithKeys("up", "h", "ctrl+y"),' \
          --replace-fail 'key.WithKeys("down", "j", "ctrl+e"),' 'key.WithKeys("down", "k", "ctrl+e"),' \
          --replace-fail 'key.WithHelp("↑/k", "prev file"),' 'key.WithHelp("↑/h", "prev file"),' \
          --replace-fail 'key.WithHelp("↓/j", "next file"),' 'key.WithHelp("↓/k", "next file"),'

        # StepIn and ToggleDir, for the step-in and tab cases below.
        substituteInPlace pkg/ui/panes/filetree/filetree.go \
          --replace-fail '
        func (m *Model) GetCurrNode() *tree.Node {
        	return m.t.NodeAtCurrentOffset()
        }' '
        func (m *Model) GetCurrNode() *tree.Node {
        	return m.t.NodeAtCurrentOffset()
        }

        // StepIn opens the selected dir if it is closed, and reports whether it
        // did. A file, or a dir already open, reports false: nothing left to
        // open here, so the caller steps right into the diff.
        func (m *Model) StepIn() bool {
        	node := m.t.NodeAtCurrentOffset()
        	if node == nil || node.IsOpen() {
        		return false
        	}
        	if _, isDir := node.GivenValue().(*dirnode.DirNode); !isDir {
        		return false
        	}
        	m.t.OpenCurrentNode()
        	return true
        }

        // ToggleDir folds or unfolds the selected dir, and reports whether the
        // selection was a dir at all.
        func (m *Model) ToggleDir() bool {
        	node := m.t.NodeAtCurrentOffset()
        	if node == nil {
        		return false
        	}
        	if _, isDir := node.GivenValue().(*dirnode.DirNode); !isDir {
        		return false
        	}
        	m.t.ToggleCurrentNode()
        	return true
        }'

        # The prefix is a mode of its own: the key after `ctrl+w' names a
        # pane rather than a command, and anything else cancels it.
        substituteInPlace pkg/ui/tui.go \
          --replace-fail '
        	activePanel       Panel' '
        	activePanel       Panel
        	windowPending     bool' \
          --replace-fail '
        		switch {
        		case key.Matches(msg, keys.OpenThemePicker):' '
        		switch {
        		case m.windowPending:
        			m.windowPending = false
        			if m.isShowingFileTree {
        				switch msg.String() {
        				case "l", "enter":
        					m.activePanel = DiffViewerPanel
        				case "j":
        					m.activePanel = FileTreePanel
        				case "w", "ctrl+w":
        					if m.activePanel == FileTreePanel {
        						m.activePanel = DiffViewerPanel
        					} else {
        						m.activePanel = FileTreePanel
        					}
        				}
        			}
        			return m, tea.Batch(cmds...)
        		case !m.helpOpen && !m.messageOpen && key.Matches(msg, keys.WindowPrefix):
        			m.windowPending = true
        			return m, tea.Batch(cmds...)
        		case key.Matches(msg, keys.OpenThemePicker):'

        # `l`, enter and `o` step inward - expand a closed dir, else move to
        # the diff pane; `j` steps back out of the diff pane to the tree. The
        # directional pair matches mini.files and treemacs, and upstream leaves
        # `l` and enter dead on a file or an open dir. `o` from the diff pane
        # still opens the editor.
        substituteInPlace pkg/ui/tui.go \
          --replace-fail '
        		case key.Matches(msg, keys.OpenInEditor):
        			cmd = m.openInEditor()
        			if cmd != nil {
        				cmds = append(cmds, cmd)
        			}' '
        		case key.Matches(msg, keys.OpenInEditor):
        			if m.activePanel == FileTreePanel {
        				if !m.fileTree.StepIn() {
        					m.activePanel = DiffViewerPanel
        				}
        			} else {
        				cmd = m.openInEditor()
        				if cmd != nil {
        					cmds = append(cmds, cmd)
        				}
        			}
        		case m.activePanel == FileTreePanel && key.Matches(msg, keys.ExpandNode, keys.ToggleNode):
        			if !m.fileTree.StepIn() {
        				m.activePanel = DiffViewerPanel
        			}
        		case m.activePanel == DiffViewerPanel && m.isShowingFileTree && !m.diffViewer.Filtering() && key.Matches(msg, keys.CollapseNode):
        			m.activePanel = FileTreePanel'

        # tab folds a directory, the way it does in mini.files and treemacs.
        # Upstream binds tab/shift+tab to the panel switch; shift+tab keeps
        # that job, and tab only switches when there is no dir to fold.
        substituteInPlace pkg/ui/tui.go \
          --replace-fail '
        		case key.Matches(msg, keys.SwitchPanel):
        			if m.isShowingFileTree {
        				if m.activePanel == FileTreePanel {
        					m.activePanel = DiffViewerPanel
        				} else {
        					m.activePanel = FileTreePanel
        				}
        			}' '
        		case key.Matches(msg, keys.SwitchPanel):
        			folded := false
        			if msg.String() == "tab" && m.activePanel == FileTreePanel {
        				folded = m.fileTree.ToggleDir()
        			}
        			if !folded && m.isShowingFileTree {
        				if m.activePanel == FileTreePanel {
        					m.activePanel = DiffViewerPanel
        				} else {
        					m.activePanel = FileTreePanel
        				}
        			}'

        # Delta styles the plus and minus line-number columns for the whole
        # hunk, so a 5-line removal under a 6-line addition paints an 11-row
        # green bar: the added count reads as 11. Drop the backgrounds and
        # keep the coloured digits, which is delta's own default.
        substituteInPlace pkg/ui/panes/diffviewer/diffviewer.go \
          --replace-fail 'fmt.Sprintf("--line-numbers-plus-style='"'"'\"%s\" \"%s\"'"'"'", plusLine, green),' 'fmt.Sprintf("--line-numbers-plus-style='"'"'\"%s\"'"'"'", plusLine),' \
          --replace-fail 'fmt.Sprintf("--line-numbers-minus-style=\"%s\" \"%s\"", minusLine, red),' 'fmt.Sprintf("--line-numbers-minus-style=\"%s\"", minusLine),' \
          --replace-fail 'fmt.Sprintf("--line-numbers-minus-style='"'"'\"%s\" \"%s\"", minusLine, red),' 'fmt.Sprintf("--line-numbers-minus-style='"'"'\"%s\"", minusLine),'

        # Upstream derives every shade as though the tint were dark, so a light
        # tint comes out inverted: near-black diff fills and near-white text on
        # a near-white canvas. bubbletint says which a tint is; these four read
        # it and pick the right end of the ramp.
        cat >pkg/ui/common/polarity.go <<'POLARITY'
        package common

        import (
        	"image/color"

        	"charm.land/lipgloss/v2"
        )

        // mix walks amount of the way from c to dst, so a blend keeps the hue it
        // started with. lipgloss.Lighten only adds white, which takes a
        // saturated accent to flat white well before amount reaches 0.8.
        func mix(c, dst color.Color, amount float64) color.Color {
        	cr, cg, cb, _ := c.RGBA()
        	dr, dg, db, _ := dst.RGBA()
        	at := func(from, to uint32) uint8 {
        		f := float64(from >> 8)
        		return uint8(f + (float64(to>>8)-f)*amount)
        	}
        	return color.RGBA{R: at(cr, dr), G: at(cg, dg), B: at(cb, db), A: 0xff}
        }

        // TowardBg shades a colour into the background: a diff fill, a dim line
        // number. AwayFromBg is the other direction, for text that has to carry
        // over it. The dark side keeps upstream's own calls, untouched.
        func TowardBg(c color.Color, amount float64) color.Color {
        	t := Themes.Current()
        	if t.Dark {
        		return lipgloss.Darken(c, amount)
        	}
        	return mix(c, t.Bg, amount)
        }

        func AwayFromBg(c color.Color, amount float64) color.Color {
        	t := Themes.Current()
        	if t.Dark {
        		return lipgloss.Lighten(c, amount)
        	}
        	return mix(c, t.Fg, amount)
        }

        // White and BrightWhite are a dark tint's text; a light tint keeps its
        // canvas there and its text in Fg. Panel is the same story for the
        // chrome BrightBlack backs.
        func Text() color.Color {
        	t := Themes.Current()
        	if t.Dark {
        		return t.White
        	}
        	return t.Fg
        }

        func BrightText() color.Color {
        	t := Themes.Current()
        	if t.Dark {
        		return t.BrightWhite
        	}
        	return t.Fg
        }

        func Panel() color.Color {
        	t := Themes.Current()
        	if t.Dark {
        		return t.BrightBlack
        	}
        	return t.SelectionBg
        }
        POLARITY

        # Every lipgloss call in styles.go is now a polarity one, and Go will
        # not compile an unused import.
        substituteInPlace pkg/ui/common/styles.go \
          --replace-fail '"charm.land/lipgloss/v2"' "" \
          --replace-fail 'selectionFg := lipgloss.Darken(t.Blue, 0.3)' 'selectionFg := AwayFromBg(t.Blue, 0.3)' \
          --replace-fail 'selectionBg := lipgloss.Darken(t.Blue, 0.6)' 'selectionBg := TowardBg(t.Blue, 0.6)' \
          --replace-fail 'DarkerSelectionBg: lipgloss.Darken(selectionBg, 0.3),' 'DarkerSelectionBg: TowardBg(selectionBg, 0.3),' \
          --replace-fail 'return lipgloss.Darken(t.Blue, 0.8)' 'return TowardBg(t.Blue, 0.8)'

        substituteInPlace pkg/ui/panes/diffviewer/diffviewer.go \
          --replace-fail 'Foreground(styles.Tint.White)' 'Foreground(common.Text())' \
          --replace-fail 'Foreground(styles.Tint.BrightWhite)' 'Foreground(common.BrightText())' \
          --replace-fail 'BorderForeground(styles.Tint.BrightBlack).' 'BorderForeground(common.Panel()).' \
          --replace-fail 'Background(styles.Tint.BrightBlack).' 'Background(common.Panel()).' \
          --replace-fail 'Background(lipgloss.Darken(styles.Tint.Yellow, 0.2)).' 'Background(common.TowardBg(styles.Tint.Yellow, 0.2)).' \
          --replace-fail 'Foreground(lipgloss.Lighten(styles.Tint.Yellow, 0.5))' 'Foreground(common.AwayFromBg(styles.Tint.Yellow, 0.5))' \
          --replace-fail 'Background(lipgloss.Lighten(styles.Colors.SelectionBg, 0.1)).' 'Background(common.AwayFromBg(styles.Colors.SelectionBg, 0.1)).' \
          --replace-fail 'Foreground(lipgloss.Lighten(styles.Tint.BrightWhite, 0.5))' 'Foreground(common.AwayFromBg(styles.Tint.BrightWhite, 0.5))' \
          --replace-fail 'white := common.LipglossColorToHex(theme.White)' 'white := common.LipglossColorToHex(common.Text())' \
          --replace-fail 'lipgloss.Darken(theme.Green, 0.8)' 'common.TowardBg(theme.Green, 0.8)' \
          --replace-fail 'lipgloss.Darken(theme.BrightGreen, 0.5),' 'common.TowardBg(theme.BrightGreen, 0.5),' \
          --replace-fail 'lipgloss.Darken(theme.Red, 0.8)' 'common.TowardBg(theme.Red, 0.8)' \
          --replace-fail 'lipgloss.Darken(theme.BrightRed, 0.5)' 'common.TowardBg(theme.BrightRed, 0.5)'

        substituteInPlace pkg/ui/tui.go \
          --replace-fail 'lipgloss.Lighten(m.styles.Tint.BrightWhite, 0.2)' 'common.AwayFromBg(m.styles.Tint.BrightWhite, 0.2)' \
          --replace-fail 'Foreground(m.styles.Tint.White)' 'Foreground(common.Text())' \
          --replace-fail 'base.Background(m.styles.Tint.BrightBlack).' 'base.Background(common.Panel()).'

        substituteInPlace pkg/ui/theme_picker/theme_item.go \
          --replace-fail 'Foreground(ti.t.Tint.BrightWhite).' 'Foreground(common.BrightText()).' \
          --replace-fail 'Foreground(ti.t.Tint.White),' 'Foreground(common.Text()),'
      '';
  });

  # nixpkgs has gnome-session clear the NixOS env marker before it re-execs
  # into a login shell; home-manager's marker survives, so hm-session-vars.sh
  # self-skips on a second login and the system EDITOR/PAGER/PATH win.
  gnome-session = prev.gnome-session.overrideAttrs (old: {
    # Sentinel-guarded like diffnav above: composed twice, the second
    # --replace-fail would abort on the already-rewritten line.
    postPatch =
      (old.postPatch or "")
      +
        final.lib.optionalString (!(final.lib.hasInfix "dotless hm session markers" (old.postPatch or "")))
          ''
            # dotless hm session markers
            substituteInPlace gnome-session/leader-main.c \
              --replace-fail 'g_unsetenv ("__NIXOS_SET_ENVIRONMENT_DONE");' \
                'g_unsetenv ("__NIXOS_SET_ENVIRONMENT_DONE"); g_unsetenv ("__HM_SESS_VARS_SOURCED"); g_unsetenv ("__HM_ZSH_SESS_VARS_SOURCED");'
          '';
  });

  pr-tools = final.callPackage ./../pkgs/pr-tools { };

  # `git diff | nitpick' - the shell front end for the emacs package above.
  nitpick-cli = final.callPackage ./../pkgs/nitpick-cli { };

  # `nit' - the learning-tip store the `nit' / `ousterhout' skills write to and
  # read back. Unrelated to nitpick, which reviews a diff.
  nit = final.callPackage ./../pkgs/nit { };

  tea-dash = final.callPackage ./../pkgs/tea-dash { };

  rust-batteries = final.callPackage ./../pkgs/rust-batteries { };

  kotlin-lsp = final.callPackage ./../pkgs/kotlin-lsp { };

  android-avd = final.callPackage ./../pkgs/android-avd { };

  # Nix owns the SDK, so it is read-only and Studio cannot install into it.
  # NDK is off - it is multi-GB and only Kotlin/Native Android targets need it.
  android-composition =
    let
      # The emulator is only usable when the guest ABI matches the host, so KVM
      # (or HVF) can run the image instead of qemu emulating another ISA.
      emulatorAbi = if final.stdenv.hostPlatform.isAarch64 then "arm64-v8a" else "x86_64";
    in
    final.androidenv.composeAndroidPackages {
      cmdLineToolsVersion = "latest";
      platformToolsVersion = "latest";
      buildToolsVersions = [ "latest" ];
      # `latest' (37.2) is what projects compile against, but it ships only the
      # 16 KB page-size system images. 37.0 carries the ordinary google_apis
      # one, so both are composed and the emulator boots the 37.0 image.
      platformVersions = [
        "37.0"
        "latest"
      ];
      includeEmulator = true;
      includeSystemImages = true;
      # google_apis, not _playstore: a Play Store image refuses `adb root',
      # which makes debugging a development build harder than it needs to be.
      systemImageTypes = [ "google_apis" ];
      abiVersions = [ emulatorAbi ];
      includeNDK = false;
      includeSources = false;
    };

  android-sdk = final.android-composition.androidsdk;
  cargo-warm = final.rust-batteries.warm;

  # Docs packed from the toolchains themselves, so the versions cannot drift
  # from the compilers. Upstream DevDocs ZIMs track their own release cadence -
  # its Haskell book follows the newest GHC 9.x, which is not the one here.
  toolchain-zims = final.callPackage ./../pkgs/toolchain-zims { };
  zim-rust = final.toolchain-zims.rust;
  zim-haskell = final.toolchain-zims.haskell;
  zim-postgresql = final.toolchain-zims.postgresql;
  zim-lua = final.toolchain-zims.lua;

  # jj at trunk, for `jj workspace add --colocate`: it gives each workspace a
  # real .git, so Nix resolves it git+file: instead of copying the tree (.jj
  # included) on every jj command. Released 0.45.1 has no such flag.
  # Drop this once nixpkgs ships a jj release carrying it (jj-vcs/jj#8052).
  #
  # Built from nixpkgs' derivation, not jj's flake: that one pins a nightly
  # toolchain and builds rustc first. Both hashes change with the rev.
  jujutsu =
    let
      src = final.fetchFromGitHub {
        owner = "jj-vcs";
        repo = "jj";
        rev = "030ecf22c56b98bf6507067dca0df3dffa6de498";
        hash = "sha256-nTNmmGpac4Kb0h0MYmqemil+5f7tlYD7Xa4HqmU864s=";
      };
    in
    prev.jujutsu.overrideAttrs (_: {
      version = "0.45.1-unstable-2026-09-30";
      inherit src;

      cargoDeps = final.rustPlatform.fetchCargoVendor {
        inherit src;
        hash = "sha256-Hv/cHlbpo41uhVHDxkI7tURfDjjBnxbjx7hzsnESCSw=";
      };

      # `jj --version` still prints 0.45.1 on a trunk build, so the version
      # check cannot match the rev-qualified name above.
      doInstallCheck = false;
    });

  # v0.1.7 has a dbus screensaver-inhibit ref-counting bug (logs "BUG THIS:
  # inhibit locks < 0: -1", triggered by apps like Firefox rapidly toggling
  # inhibit during video playback). Once it fires, listener state gets
  # corrupted and some timeout listeners — e.g. a "dpms off" rule shortly
  # after a lock rule — silently stop firing for the rest of the session, so
  # the screen locks but the display never turns off. Fixed upstream in
  # hyprwm/hypridle#175 ("core: fix dbus inhibit lock counting"), merged
  # 2025-11-01, not yet in a tagged release. Track main until v0.1.8 ships.
  hypridle = prev.hypridle.overrideAttrs (_: {
    version = "0.1.7-unstable-2026-07-25";
    src = final.fetchFromGitHub {
      owner = "hyprwm";
      repo = "hypridle";
      rev = "6c119c280e19522b61d28e74626ef2134acd39d5";
      hash = "sha256-MbOcUbVyZ8bfhe5rKKzax2VVBgLXZOJJHlQnOXJKwhM=";
    };
  });

  # Bun standalone executables embed their JS bundle as a blob appended after
  # the ELF sections, so patchelf cannot touch this binary: adding RPATH
  # resizes ELF segments, shifts the blob and corrupts it.
  #
  # Build-time checks (smoke test, shell completions, version check) run the
  # binary in the Nix sandbox - skip them.
  opencode =
    if prev.stdenv.hostPlatform.isLinux then
      (inputs.opencode.packages.${system}.default).overrideAttrs (old: {
        # Sentinel-guarded so the append stays idempotent when this overlay is
        # composed onto the same pkgs set twice (see the diffnav note above):
        # a second pass would re-run --replace-fail on a patched build.ts.
        postPatch =
          (old.postPatch or "")
          +
            final.lib.optionalString
              (!(final.lib.hasInfix "opencode cross-platform build patch" (old.postPatch or "")))
              ''
                # opencode cross-platform build patch
                substituteInPlace packages/opencode/script/build.ts \
                  --replace-fail \
                    'if (item.os === process.platform && item.arch === process.arch && !item.abi) {' \
                    'if (false) {'
              '';

        postInstall = "";
        doInstallCheck = false;
      })
    else
      inputs.opencode.packages.${system}.default;

  # Attach to the tmux server's most-recently-used session if one exists,
  # otherwise start a fresh one named after the current user and host.
  tux = final.writeShellScriptBin "tux" ''
    #!/usr/bin/env bash
    if ${final.tmux}/bin/tmux -q has-session 2>/dev/null; then
      exec ${final.tmux}/bin/tmux attach-session -d
    else
      exec ${final.tmux}/bin/tmux new-session -s "$USER@$HOSTNAME"
    fi
  '';

  # Flags the waiting window as needing input. `$1` is the harness label, used
  # for the notification title and the wezterm tab title; `--mark-only` leaves
  # the notification to a harness that already sends its own. herdr: its own
  # notification, which prefix+shift+O then focuses. tmux: a window option the
  # status bar reads, cleared by the pane-focus-in hook. wezterm: a tab title
  # marker, cleared by wezterm.lua on a workspace switch.
  #
  # herdr comes first: it runs inside a terminal, so WEZTERM_PANE is set there too.
  agent-attention = final.writeShellScriptBin "agent-attention" ''
    #!/usr/bin/env bash
    agent=''${1:-agent}
    mark_only=0
    [ "''${2:-}" = --mark-only ] && mark_only=1

    if [ "''${HERDR_ENV:-}" = 1 ] && command -v herdr >/dev/null 2>&1; then
      [ "$mark_only" = 1 ] && exit 0
      herdr notification show "$agent - Needs Input" --sound request >/dev/null 2>&1
    elif [ -n "''${TMUX:-}" ] && command -v tmux >/dev/null 2>&1; then
      # Skip the mark when this pane is already on screen in a focused terminal:
      # no focus event follows, so pane-focus-in would never clear it. On screen
      # means the window is current and the pane is not hidden behind a zoom.
      # -t is required; without it tmux resolves the client's pane, not ours.
      onscreen=$(tmux display-message -p -t "$TMUX_PANE" \
        '#{&&:#{window_active},#{||:#{pane_active},#{==:#{window_zoomed_flag},0}}}')
      flags=$(tmux list-clients -t "$TMUX_PANE" -F '#{client_flags}')
      if [ "$onscreen" = 1 ] && [[ $flags == *focused* ]]; then
        exit 0
      fi
      # Window scope, not session: switching to a sibling window must not clear
      # a mark you never looked at. The window itself names the agent, through
      # `window-status-format`'s fallback to `pane_current_command`.
      tmux set-option -w -t "$TMUX_PANE" @agent_attention 1
    elif [ -n "''${WEZTERM_PANE:-}" ] && command -v wezterm >/dev/null 2>&1; then
      title=$(wezterm cli list --format json 2>/dev/null |
        ${final.jq}/bin/jq -r --argjson p "$WEZTERM_PANE" \
          '.[] | select(.pane_id == $p) | .tab_title' 2>/dev/null)
      case "$title" in
        "● "*) ;;
        *) wezterm cli set-tab-title --pane-id "$WEZTERM_PANE" "● ''${title:-$agent}" ;;
      esac
    fi
  '';

  # Desktop notification for any agent harness: `agent-notify <sound> <message>
  # [icon]`. Notifications replace rather than pile up, keyed per project and
  # per message title, so two harnesses in one project do not overwrite each
  # other. Sound themes are not always at the FHS path, so check the profile
  # locations first and fall back to /usr/share.
  agent-notify = final.writeShellScriptBin "agent-notify" ''
    #!/usr/bin/env bash
    sound=''${1:-message}
    message=''${2:-An agent needs attention}
    icon=''${3:-dialog-information}

    project=''${CLAUDE_PROJECT_DIR:-$PWD}
    id_dir=''${XDG_RUNTIME_DIR:-/tmp}/agent_notify
    mkdir -p "$id_dir"
    key=$(printf '%s' "$project/$message" | ${final.coreutils}/bin/tr -c 'A-Za-z0-9' '_')
    id_file=$id_dir/$key.id

    prev_id=""
    [ -f "$id_file" ] && prev_id=$(< "$id_file")

    # Name the session that wants you, not just the directory: the tmux session
    # or wezterm workspace, falling back to the project directory's name.
    session=$(${final.tmux}/bin/tmux display-message -p '#S' 2>/dev/null)
    if [ -z "$session" ] && [ -n "''${WEZTERM_PANE:-}" ]; then
      session=$(wezterm cli list --format json 2>/dev/null |
        ${final.jq}/bin/jq -r --argjson p "$WEZTERM_PANE" \
          '.[] | select(.pane_id == $p) | .workspace' 2>/dev/null)
    fi
    [ -n "$session" ] || session=$(${final.coreutils}/bin/basename "$project")

    ${final.libnotify}/bin/notify-send --urgency=normal --expire-time 10000 \
      --icon "$icon" ''${prev_id:+--replace-id="$prev_id"} --print-id \
      "$message" "Project: $session" > "$id_file"

    sound_file=""
    for dir in \
      "$HOME/.nix-profile/share/sounds/freedesktop/stereo" \
      "/run/current-system/sw/share/sounds/freedesktop/stereo" \
      "${final.sound-theme-freedesktop}/share/sounds/freedesktop/stereo" \
      "/usr/share/sounds/freedesktop/stereo"
    do
      if [ -f "$dir/$sound.oga" ]; then
        sound_file=$dir/$sound.oga
        break
      fi
    done
    [ -n "$sound_file" ] || exit 0

    # paplay first: that is the working path on the PulseAudio-compat machines.
    # pw-play needs no server discovery, so it covers pure-PipeWire ones.
    if command -v pactl >/dev/null 2>&1 && command -v paplay >/dev/null 2>&1; then
      socket=$(pactl info 2>/dev/null | ${final.gnused}/bin/sed -n 's/^Server String: //p')
      paplay ''${socket:+--server="unix:$socket"} "$sound_file" 2>/dev/null || true
    elif command -v pw-play >/dev/null 2>&1; then
      pw-play "$sound_file" 2>/dev/null || true
    fi
  '';

  # Codex's `notify` program. Codex hands it one JSON payload; the docs do not
  # pin argv or stdin, so read either. Only the two events that wait on a human
  # mark the window - a finished turn just notifies, like Claude Code's Stop.
  codex-attention = final.writeShellScriptBin "codex-attention" ''
    #!/usr/bin/env bash
    payload=''${1:-}
    [ -n "$payload" ] || payload=$(cat)
    event=$(printf '%s' "$payload" | ${final.jq}/bin/jq -r '.type // empty' 2>/dev/null)

    case "$event" in
      approval-requested | async-question)
        ${final.agent-attention}/bin/agent-attention Codex --mark-only
        ${final.agent-notify}/bin/agent-notify message "Codex - Needs Input" codex
        ;;
      agent-turn-complete)
        ${final.agent-notify}/bin/agent-notify complete "Codex - Task Completed" codex
        ;;
    esac
  '';

  # opencode has no shell hook, only plugins, so this is the adapter. Declared
  # through `programs.opencode.settings.plugin`; opencode also auto-loads
  # ~/.config/opencode/plugin/*.ts. Store paths are baked in, so the plugin
  # needs nothing on PATH.
  opencode-attention-plugin = final.writeTextFile {
    name = "opencode-attention-plugin";
    destination = "/attention.ts";
    text = ''
      const attention = "${final.agent-attention}/bin/agent-attention"
      const notify = "${final.agent-notify}/bin/agent-notify"

      export const Attention = async ({ $ }) => ({
        event: async ({ event }) => {
          if (event.type === "permission.asked") {
            await $`''${attention} opencode --mark-only`.nothrow()
            await $`''${notify} message "opencode - Needs Input" opencode`.nothrow()
          } else if (event.type === "session.idle") {
            await $`''${notify} complete "opencode - Task Completed" opencode`.nothrow()
          }
        },
      })
    '';
  };

  # Creates a menu for tmux-fzf that exposes agent sessions. A session is marked
  # when any of its windows is waiting, with a count when more than one is, and
  # picking it lands on the first waiting window rather than wherever the
  # session was left.
  tmux-agent-picker = final.writeShellScriptBin "tmux-agent-picker" ''
    #!/usr/bin/env bash
    menu=$(tmux list-windows -a -F '#{session_name}|#{@agent_attention}' | awk -F'|' '
      { waiting[$1] += ($2 == 1); order[++n] = $1 }
      END {
        for (i = 1; i <= n; i++) {
          s = order[i]
          if (seen[s]++) continue
          if (waiting[s] > 1) print "● " s " ×" waiting[s]
          else if (waiting[s] == 1) print "● " s
          else print "  " s
        }
      }')

    selected=$(printf '%s\n' "$menu" | sort -r | fzf --ansi --reverse --no-sort)
    [ -n "$selected" ] || exit 0

    session=$(printf '%s' "$selected" | sed -e 's/^[● ]*//' -e 's/ ×[0-9]*$//')
    tmux switch-client -t "$session" || exit 1

    window=$(tmux list-windows -t "$session" -F '#{window_index}|#{@agent_attention}' |
      awk -F'|' '$2 == 1 { print $1; exit }')
    [ -n "$window" ] && tmux select-window -t "$session:$window"
  '';

  fonts = final.callPackage ./../pkgs/fonts { };

  wallpapers = final.callPackage ./../pkgs/wallpapers { };

  doom-icon = final.callPackage ./../pkgs/doom-icon { };

  # Anthropic's plugin marketplace, exposed so home-manager modules can point at
  # a plugin subdirectory without the consumer mirroring the input with
  # `follows` - the overlay closes over dotless's own inputs. See dotless#25.
  # Source tree, not a derivation; consumed as a store path.
  claude-plugins-official = inputs.claude-plugins-official;

  # nixpkgs installs the binary as `zeditor'; `zed' is what people type, and
  # an alias would not cover EDITOR, a desktop file or any script that execs
  # it. Linked over the built store path, so it costs no rebuild.
  #
  # nixpkgs' build is the stable release channel. The zed flake's own build
  # hardcodes nightly, which is why it is not used here.
  zed-editor = final.symlinkJoin {
    name = "zed-editor-${prev.zed-editor.version}";
    paths = [ prev.zed-editor ];
    postBuild = ''
      ln -s zeditor "$out/bin/zed"
    '';
    inherit (prev.zed-editor) version meta;
  };

  toolchains = {
    c = final.buildEnv {
      name = "c-toolchain";
      paths = with final; [
        gcc
        gnumake
        cmake
        clang-tools
      ];
    };

    nix = final.buildEnv {
      name = "nix-toolchain";
      paths = with final; [
        cachix
        nil
        nixd
        # Offline docs for nixpkgs lib functions, which noogle only serves
        # online. Options are already covered by the configuration.nix(5) and
        # home-configuration.nix(5) manpages.
        nix-doc
        nixfmt
      ];
    };

    kotlin = final.buildEnv {
      name = "kotlin-toolchain";
      paths = with final; [
        detekt
        # gradle_9, not `gradle': that alias is still 8.14.7, and AGP 9 - the
        # only line that compiles against SDK 37 - refuses anything below
        # Gradle 9.6.0.
        gradle_9
        jdk
        kotlin
        ktlint
        # JetBrains' own server, not `kotlin-language-server': the community one
        # is weak on Gradle multiplatform projects. Needs `--stdio' - it listens
        # on a socket otherwise.
        kotlin-lsp
      ];
    };

    android = final.buildEnv {
      name = "android-toolchain";
      paths = [
        final.android-sdk
        final.android-avd
      ]
      ++ prev.lib.optionals prev.stdenv.hostPlatform.isLinux (
        with final;
        [
          (symlinkJoin {
            name = "android-studio-wrapped";
            paths = [ android-studio ];
            buildInputs = [ makeWrapper ];
            postBuild = ''
              wrapProgram $out/bin/android-studio \
                --prefix PATH : ${glib}/bin
            '';
          })
        ]
      );
    };

    shell = final.buildEnv {
      name = "shell-toolchain";
      paths = with final; [
        bash-language-server
        shellcheck
        shfmt
      ];
    };

    rust = final.buildEnv {
      name = "rust-toolchain";
      paths = with final; [
        rustc-with-src
        rust-analyzer
      ];
    };

    ocaml = final.buildEnv {
      name = "ocaml-toolchain";
      paths = with final; [
        ocaml
        dune
        opam
        ocamlPackages.ocaml-lsp
        ocamlPackages.merlin
      ];
    };

    python =
      let
        python-with-batteries = final.python3.withPackages (
          ps: with ps; [
            pyflakes
            pytest
          ]
        );
      in
      final.buildEnv {
        name = "python-toolchain";
        paths = with final; [
          python-with-batteries
          isort
          pipenv
          pyright
          black
        ];
      };

    lisp = final.buildEnv {
      name = "lisp-toolchain";
      paths = with final; [
        guile
        sbcl
        scheme-manpages
      ];
    };

    lua = final.buildEnv {
      name = "lua-toolchain";
      paths = with final; [
        lua
        stylua
        lua-language-server
        selene
      ];
    };

    lean = final.buildEnv {
      name = "lean-toolchain";
      # `lake' ships inside the lean4 derivation. The scoped `lean4' is the
      # binary-patched one, so `lake serve' (the LSP) resolves the wrapped
      # `lake' - that patch is what makes the InfoView work.
      paths = [ final.leanPackages.lean4 ];
    };

    ops = final.buildEnv {
      name = "ops-toolchain";
      paths =
        with final;
        [
          opentofu
          tofu-ls
          terragrunt
          ansible-lint
          hadolint
          hclfmt
          atlas
        ]
        ++ prev.lib.optionals prev.stdenv.hostPlatform.isLinux [
          # CGO_ENABLED=1 builds — require Linux/Darwin SDK; primarily server-side daemons
          nomad
          consul
          vault
          qemu_kvm
          virt-manager
        ];
    };

    network = final.buildEnv {
      name = "network-toolchain";
      paths =
        with final;
        [
          wireshark
          tcpdump
          iperf
          nmap
        ]
        ++ prev.lib.optionals prev.stdenv.hostPlatform.isLinux [
          iproute2
          wirelesstools
          aircrack-ng
          traceroute
          tcptraceroute
          netcat
        ];
    };

    haskell = final.buildEnv {
      name = "haskell-toolchain";
      paths =
        with final.myHaskellPackages;
        [
          cabal-fmt
          # HLS drags cabal-add in, and with it an older cabal-install whose
          # `cabal` collides here. Priority picks this newer one.
          (final.lib.hiPrio cabal-install)
          cabal-plan
          ghcid
        ]
        ++ [ final.ghc-with-batteries ];
    };

    typescript = final.buildEnv {
      name = "typescript-toolchain";
      paths = with final; [
        typescript
        typescript-language-server
        graphql-language-service-cli
        vscode-langservers-extracted
        biome
        bun
      ];
    };

    clojure = final.buildEnv {
      name = "clojure-toolchain";
      paths = with final; [
        # graalvm 25.6 breaks babashka + neil (bb script) re-enable once nixpkgs fixes bb.
        clj-kondo
        cljfmt
        clojure
        clojure-lsp
        jdk
        jet
        leiningen
      ];
    };

    web = final.buildEnv {
      name = "html-toolchain";
      paths = with final; [
        html-tidy
        stylelint
      ];
    };

    markdown = final.buildEnv {
      name = "markdown-toolchain";
      paths = with final; [
        discount
        markdownlint-cli
        mdbook
        mdbook-mermaid
      ];
    };

    postgresql = final.buildEnv {
      name = "postgresql-toolchain";
      paths = with final; [
        pgformatter
        postgresql-client
        sqls
      ];
    };
  };

  bat-extras = prev.bat-extras // {
    batman =
      let
        theme = "Solarized (dark)";
      in
      prev.bat-extras.batman.overrideAttrs (old: {
        postFixup = ''
          wrapProgram $out/bin/batman --set BAT_THEME "${theme}"
        '';
      });
  };

  linear-cli = final.callPackage ./../pkgs/linear-cli { };

  latex-with-packages = final.texliveMedium.withPackages (
    ps: with ps; [
      capt-of
      environ
      fontspec
      fvextra
      iftex
      listings
      listingsutf8
      minted
      pdfcol
      tcolorbox
      ucs
      unicode-math
      upquote
      wrapfig
    ]
  );

  # rust-src lands in the sysroot, which is how rust-analyzer resolves std
  # offline (goto-definition, hover). The `default` profile omits it.
  # Named separately so zim-rust documents this exact compiler, not a
  # second evaluation of the same expression.
  rustc-with-src = final.rust-bin.stable.latest.default.override {
    extensions = [ "rust-src" ];
  };

  # Pinned to the major isildur serves (its services.postgresql.package is
  # postgresql_17_jit), so the client and its ZIM both describe the server we
  # actually talk to rather than whatever nixpkgs defaults to.
  postgresql-pinned = final.postgresql_17;

  postgresql-client = final.callPackage ./../pkgs/postgresql-client {
    postgresql = final.postgresql-pinned;
  };

  # One list, consumed twice: ghcWithHoogle for the compiler plus its search
  # database, hoogleWithPackages for the same haddock trees on their own, which
  # is what zim-haskell packs. Sharing the function is what makes the ZIM
  # describe exactly the GHC and packages installed.
  haskell-batteries =
    hpkgs: with hpkgs; [
      # GHC boot libraries: these ship with the compiler so listing them is
      # redundant but I like to be explicit
      Cabal
      base
      binary
      bytestring
      containers
      directory
      mtl
      parsec
      process
      stm
      template-haskell
      text
      time
      transformers

      # Other libraries not included by default with GHC added explicitly by
      # listing them here
      HUnit
      QuickCheck
      accelerate
      aeson
      async
      attoparsec
      base16-bytestring
      base64-bytestring
      bifunctors
      bytes
      cassava
      cereal
      criterion
      crypton
      dns
      doctest
      fast-logger
      free
      happstack-server
      happy
      hashable
      haskell-language-server
      haskell-src-exts
      hedgehog
      hs-bindgen
      hspec
      hspec-expectations
      hspec-wai
      http-client
      http-client-tls
      io-streams
      jose
      megaparsec
      monad-logger
      monad-par
      network
      optparse-applicative
      parallel
      postgresql-simple
      pretty-simple
      prettyprinter
      primitive
      profunctors
      quickcheck-instances
      random
      resource-pool
      retry
      say
      scientific
      servant
      servant-auth
      servant-client
      servant-server
      sqlite-simple
      tar
      tasty
      tasty-hedgehog
      tasty-hunit
      tasty-quickcheck
      text-show
      tls
      unliftio
      unordered-containers
      uuid
      vector
      void
      wai
      wai-extra
      warp
      warp-tls
      websockets
      yaml
      zlib
    ];

  ghc-with-batteries = final.myHaskellPackages.ghcWithHoogle final.haskell-batteries;
  hoogle-batteries = final.myHaskellPackages.hoogleWithPackages final.haskell-batteries;
}
// prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
  gnomeExtensions = prev.gnomeExtensions // {
    # nixpkgs pins forge 50.1-development, whose metadata caps at shell 50.1;
    # on mutter 51 its unconditional set_unmaximize_flags() segfaults the shell
    # whenever a window dies before forge's 200 ms window-create timer fires.
    # Upstream fix (forge-ext/forge#594, for #592) is still unmerged.
    forge = prev.gnomeExtensions.forge.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (final.fetchpatch {
          name = "forge-gnome-51-unmaximize-crash.patch";
          url = "https://github.com/forge-ext/forge/commit/f01e530b580053e3854b63c8a2226bd1c95f6ec2.patch";
          hash = "sha256-vhl4kpOqzloymuDtVDg7ySL6GUbvgpkeFAtSzswAkIg=";
        })
      ];
    });

    # auto-move-windows only *assigns* a window to its workspace: it moves the
    # window but leaves you on the current one (i3 `assign`). Patch it to also
    # activate the target workspace after the move, so focus follows the app to
    # its slot (like Hyprland launching onto its bound workspace). Upstream exposes
    # no gsetting for this — the move lives in WindowMover._moveWindow's
    # change_workspace_by_index call.
    auto-move-windows-follow = prev.gnomeExtensions.auto-move-windows.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace extension.js --replace-fail \
          'window.change_workspace_by_index(workspaceNum, false);' \
          'window.change_workspace_by_index(workspaceNum, false);
                global.workspace_manager.get_workspace_by_index(workspaceNum).activate(global.get_current_time());'
      '';
    });
  };

  firefox = prev.firefox.override {
    nativeMessagingHosts = with final; [
      gnome-browser-connector
      tridactyl-native
    ];
  };

  librewolf = prev.librewolf.override {
    nativeMessagingHosts = with final; [
      gnome-browser-connector
      tridactyl-native
    ];
  };
}
// prev.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
  # Emacs 31 + emacs-plus's macOS patches, and the applet that hands files and
  # org-protocol URLs to the daemon. Both are darwin-only, so Linux consumers
  # keep stock `pkgs.emacs`; the emacs home module wires them up per platform.
  emacs-plus = final.callPackage ./../pkgs/emacs-plus { };

  # `emacs` defaults to the unwrapped build here; the module overrides it with
  # `programs.emacs.finalPackage` so the applet talks to the emacsclient that
  # actually ships the user's packages.
  emacs-client = final.callPackage ./../pkgs/emacs-client { emacs = final.emacs-plus; };
}
