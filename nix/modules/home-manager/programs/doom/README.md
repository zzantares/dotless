# doom

Ships the dotless Doom config into `doom-user-dir` as individual files. This
file covers the terminal, which is the one part whose wiring is spread across
Doom's own modules, Nix, and `parts/`. For everything else, read the options in
`default.nix`.

## The terminal

ghostel is the only terminal: Doom's `:term` module, `SPC o t`, `SPC o T`, and
claude-code-ide all run on it. It is an Emacs terminal powered by libghostty-vt,
the VT engine behind Ghostty, through a native module.

It replaced vterm because vterm and eat both corrupt Claude Code's TUI, and the
upstream issues are open: scroll jumps that grow with session length
(claude-code-ide.el#181, #171), a prompt that drifts off the cursor because the
reflow filter caches per selected frame (#197), and an alt-screen renderer whose
scrollback never reaches the buffer (#202).

ghostel and `evil-ghostel` come from nixpkgs, declared in
`../emacs/default.nix`, not from Doom's own pins. nixpkgs builds
`ghostel-module.so` with zig into the store, so nothing is downloaded at first
use. ghostel would otherwise fetch a prebuilt binary into its own package
directory, which under Nix is read-only. `parts/ghostel.el` sets
`ghostel-module-auto-install` to nil for the same reason.

Doom's `:term ghostel` module declares both packages from GitHub at its own pin.
Those declarations are inert: `packages.el` declares each as `:built-in t`,
which sets `:ignore`, and Doom's installer branches on `:ignore` before it looks
at a recipe. Read order does not matter.

## `+everywhere`

The module is enabled as `(ghostel +everywhere)`. The flag is three independent
pieces:

1. `compilation-start` is advised, so `compile`, `recompile`,
   `projectile-compile-project` and `haskell-compile` all run in a real PTY.
   Progress bars, colour and curses tools behave as they do in a shell. When the
   command finishes, the buffer becomes `ghostel-compile-view-mode`, which
   derives from `compilation-mode`, so `next-error` and RET-to-source still work.
2. `ghostel-comint-mode` goes on `comint-mode-hook`, so comint buffers (sly, sql,
   python, gud) render output through libghostty instead of `ansi-color`.
3. eshell visual commands route through ghostel. Inert while `:term eshell` is
   off.

Two escape hatches, if either of the first two gets in the way:

- a compile caller that does not suit a PTY goes in
  `ghostel-compile-global-mode-excluded-modes`. `grep-mode` is there by default.
- the comint piece is a plain `add-hook`, so one line in `parts/ghostel.el`
  drops it and leaves the compile piece alone:
  `(remove-hook 'comint-mode-hook #'ghostel-comint-mode)`

## Things that are not obvious

`evil-ghostel` is loaded by Doom's module, gated on
`(modulep! :editor evil +everywhere)`. Dropping `+everywhere` from
`:editor evil` in `modules` would silently take the terminal's evil integration
with it.

Keys need no per-map porting. evil-ghostel binds through `[remap evil-*]`, so
the Colemak definitions in `parts/evil.el` are the only place those keys are
set. `parts/ghostel.el` adds only what evil-ghostel leaves vanilla (`0`) and
ghostel's own link navigation.

`ghostel-shell` reads `$SHELL` from the default `process-environment`, and falls
back to `/bin/sh` when that is unset. Nothing here pins a shell path.

`C-u SPC o t` hits an upstream bug: `+ghostel/toggle` reads `buffer-name` as a
variable where its `dlet` bound `ghostel-buffer-name`, so the prefix argument
errors instead of re-rooting the terminal. `parts/ghostel.el` advises around it.

That advice is removable the moment it stops being needed, which is not yet.
The bug is fixed upstream in `doomemacs/modules` `093669bd0`
([#81](https://github.com/doomemacs/modules/issues/81)), but the module tree is
a git submodule of Doom core at `sources/doom+`, so the version you run is the
commit Doom core's gitlink names, not whatever `doomemacs/modules` master holds.
Doom core has not bumped that pin past the fix, so `boom upgrade` brings newer
Doom with the same bug.

To tell whether the advice can go, compare the pin against the fix:

```sh
git -C ~/.config/emacs ls-tree HEAD sources/doom+
# then, in a doomemacs/modules checkout:
git merge-base --is-ancestor 093669bd0 <that sha> && echo "fix present, drop the advice"
```

## Composing this module

```nix
dotless.editors.doom = {
  # init.el's doom! form, as a flat list
  modules = lib.mkForce (lib.filter (m: m != "zen") options.dotless.editors.doom.modules.default);

  # chunks of dotless's config.el, loaded in this order
  parts = lib.mkForce (lib.filter (p: p != "notmuch") options.dotless.editors.doom.parts.default);

  extraConfig = "(setopt doom-theme 'modus-vivendi)";
  extraPackages = "(package! nov)";
  extraFiles."modules/config/mine/config.el".source = ./doom/mine.el;
};
```

`profile.liveOverrides.doom` takes a list of paths relative to `doom-user-dir`,
each symlinked out-of-store with dotless's version dropped, or `true` to hand
over the whole directory.

`test/doom-terminal.nix` asserts the wiring above: ghostel in the `doom!` block
with no vterm left, every terminal-owning part in the load list, and the elisp
loading against this module's Emacs in batch.
