# dotless

A composable, opinionated Home Manager and NixOS distribution. Think of it as
the [Doom Emacs](https://github.com/doomemacs/doomemacs) of dotfiles: batteries
included, but designed to be extended with your own private layer.

> [!WARNING]
> this part of my personal dotfiles configuration, therefore expect this to be
> opinionated, unstable, or broken at times.

## What it provides

- **Home Manager presets** — composable role bundles (`base`, `devstation`, `workstation`, `server`)
- **Home Manager modules** — individual modules you can opt into à la carte (`git`, `zsh`, `ssh`, `sops`, `emacs`, [`doom`](nix/modules/home-manager/programs/doom/README.md), …)
- **NixOS presets** — system-level role bundles (`base`, `bare-metal`, `server`, `desktop`, `node`)
- **NixOS modules** — opt-in system services (`sops`, `syncthing`, `tailscale`, `gnome`, `kde`) and an opt-in nix daemon module (`nix`) usable on any platform
- **nix-darwin presets** — system-level foundation (`base`) that unblocks Home Manager integration
- **Appearance** — one GNOME toggle repaints every terminal, editor and TUI, light or dark ([docs](nix/modules/home-manager/appearance/README.md))
- **Overlay** — curated toolchain groupings (`haskell`, `rust`, `python`, `ops`, `network`, …) and the [`nitpick`](nix/pkgs/emacs/nitpick/README.md) and [`diffwalk`](nix/pkgs/emacs/diffwalk/README.md) Emacs packages
- **Lib** — flake discovery utilities (`discoverHome`, `discoverDarwin`, `discoverNixos`)

## Setup

### Add dotless as a flake input

Your flake owns the pins for foundational inputs; dotless follows them.
This ensures a single unified nixpkgs evaluation across your whole system.

```nix
# Your flake owns these pins
inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

inputs.home-manager.url = "github:nix-community/home-manager";
inputs.home-manager.inputs.nixpkgs.follows = "nixpkgs";

inputs.sops-nix.url = "github:Mic92/sops-nix";          # required by sops modules
inputs.sops-nix.inputs.nixpkgs.follows = "nixpkgs";

inputs.nixGL.url = "github:nix-community/nixGL";         # required by generic-linux module
inputs.nixGL.inputs.nixpkgs.follows = "nixpkgs";

# nix-darwin users only:
# inputs.nix-darwin.url = "github:nix-darwin/nix-darwin";
# inputs.nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

# dotless follows your pins
inputs.dotless.url = "codeberg.org/youruser/dotless";
inputs.dotless.inputs.nixpkgs.follows      = "nixpkgs";
inputs.dotless.inputs.home-manager.follows = "home-manager";
inputs.dotless.inputs.sops-nix.follows     = "sops-nix";
inputs.dotless.inputs.nixGL.follows        = "nixGL";
# inputs.dotless.inputs.nix-darwin.follows = "nix-darwin";  # nix-darwin users only

# dotless-internal source inputs — follow dotless
inputs.t.follows       = "dotless/t";
inputs.zsh-hist.follows = "dotless/zsh-hist";
```

### Standalone Home Manager

For generic Linux or macOS without NixOS or nix-darwin:

```nix
# flake.nix
home-manager.lib.homeManagerConfiguration {
  pkgs = nixpkgs.legacyPackages.${system};
  extraSpecialArgs = { inherit inputs profile; };
  modules = [
    { nixpkgs.overlays = [ inputs.dotless.overlays.default ]; }
    inputs.dotless.homeModules.devstation
  ];
}
```

Optionally include the nix module for opinionated nix daemon configuration
(experimental features, binary caches, registry pinning):

```nix
modules = [
  { nixpkgs.overlays = [ inputs.dotless.overlays.default ]; }
  inputs.dotless.nixosModules.nix      # opt-in: manages the nix daemon
  inputs.dotless.homeModules.devstation
];
```

> **Note:** `nixosModules.nix` works in both the HM module system and the
> NixOS/nix-darwin system module system — import it wherever is appropriate
> for your setup (see the NixOS and nix-darwin sections below).

### NixOS + Home Manager

The NixOS presets create the system user and apply the overlay automatically.
Home Manager derives `home.homeDirectory` from `users.users.${login}.home`,
which the `bare-metal` preset sets correctly.

```nix
# flake.nix
nixpkgs.lib.nixosSystem {
  specialArgs = { inherit inputs profile; };
  modules = [
    ./hardware-configuration.nix
    inputs.dotless.nixosModules.bare-metal   # or server / desktop
    inputs.home-manager.nixosModules.home-manager
    {
      home-manager.extraSpecialArgs = { inherit inputs profile; };
      home-manager.users.${profile.login}.imports = [
        inputs.dotless.homeModules.devstation
      ];
    }
  ];
}
```

Optional system-level modules to compose in:

```nix
imports = [
  inputs.dotless.nixosModules.sops       # age/sops secret decryption
  inputs.dotless.nixosModules.syncthing  # Syncthing file sync service
  inputs.dotless.nixosModules.tailscale  # Tailscale VPN
  inputs.dotless.nixosModules.gnome      # GNOME desktop environment
  inputs.dotless.nixosModules.kde        # KDE Plasma desktop environment
];
```

Optionally include the nix module for opinionated nix daemon configuration
(binary caches, registry pinning, experimental features). Import it at the
system level so nix is configured once for the whole machine, not per user:

```nix
nixpkgs.lib.nixosSystem {
  specialArgs = { inherit inputs profile; };
  modules = [
    ./hardware-configuration.nix
    inputs.dotless.nixosModules.bare-metal
    inputs.dotless.nixosModules.nix          # opt-in: system-level nix config
    inputs.home-manager.nixosModules.home-manager
    {
      home-manager.extraSpecialArgs = { inherit inputs profile; };
      home-manager.users.${profile.login}.imports = [
        inputs.dotless.homeModules.devstation
      ];
    }
  ];
}
```

### nix-darwin + Home Manager

The `darwinModules.base` preset sets `users.users.${login}.home` so that
Home Manager can correctly derive `home.homeDirectory` when used as a
nix-darwin module.

```nix
# flake.nix
nix-darwin.lib.darwinSystem {
  specialArgs = { inherit inputs profile; };
  modules = [
    inputs.dotless.darwinModules.base
    inputs.home-manager.darwinModules.home-manager
    {
      home-manager.extraSpecialArgs = { inherit inputs profile; };
      home-manager.users.${profile.login}.imports = [
        inputs.dotless.homeModules.devstation
      ];
    }
  ];
}
```

Optionally include the nix module for opinionated nix daemon configuration
(binary caches, registry pinning, experimental features). Import it at the
system level so nix is configured once for the whole machine, not per user:

```nix
nix-darwin.lib.darwinSystem {
  specialArgs = { inherit inputs profile; };
  modules = [
    inputs.dotless.darwinModules.base
    inputs.dotless.nixosModules.nix          # opt-in: system-level nix config
    inputs.home-manager.darwinModules.home-manager
    {
      home-manager.extraSpecialArgs = { inherit inputs profile; };
      home-manager.users.${profile.login}.imports = [
        inputs.dotless.homeModules.devstation
      ];
    }
  ];
}
```

## The `profile` interface

All dotless modules receive a `profile` specialArg that carries your private
configuration. Your flake defines this and passes it via `specialArgs` or
`extraSpecialArgs`:

```nix
profile = {
  # Identity (required by most modules)
  name           = "Your Name";
  user           = "github-username";
  login          = "system-login";
  email          = "you@example.com";
  emailAddresses = [ "you@example.com" ];
  sshKeys        = [ "ssh-ed25519 AAAA... comment" ];
  identityFile   = ".ssh/id_ed25519.pub";
  flakeRoot      = "path/to/dotfiles/from/home";
  sensitive      = import ./secrets/myuser/sensitive.nix;

  # System configuration (optional)
  timeZone  = "America/New_York";  # sets time.timeZone on NixOS and nix-darwin
  flakeUrl  = "git+ssh://git@github.com/you/dotfiles";  # enables auto-upgrade on node preset

  # Private config consumed by specific modules
  sshMatchBlocks      = { "myserver" = { port = 2222; }; };
  gpgKey              = "FINGERPRINT";
  smtpTlsFingerprint  = "AA:BB:...";
  emailAfewRules      = "";
  shellAliases        = { terraform = "tofu"; };

  # Aesthetics (optional — dotless provides defaults)
  alacrittyColors  = {              # see "Alacritty" below
    dark  = "kanagawa-dragon";
    light = "solarized-light";
  };
  gnomeAccentColor = "blue";
  ohMyZshTheme     = "sorin";
  wallpaper        = null;

  # User-provided resources (optional — used by the resources module)
  fontsPath      = null;  # "${inputs.self}/resources/fonts"
  wallpapersPath = null;  # "${inputs.self}/resources/wallpapers"
  iconsPath      = null;  # "${inputs.self}/resources/icons"
};
```

## Secrets

dotless uses [sops-nix](https://github.com/Mic92/sops-nix) for secret management. Secrets are
read from your own flake at:

```
${inputs.self}/secrets/${profile.login}/secrets.yaml
```

The file must be encrypted with the keys configured in your `.sops.yaml`. dotless itself never
ships secrets — the file lives in your private repo.

The Home Manager sops module decrypts using GPG (`~/.gnupg`). The NixOS sops module uses age,
deriving keys from your SSH host key (`/etc/ssh/ssh_host_ed25519_key`) and your profile SSH key
(`~/.ssh/id_ed25519`).

### Secret inventory

All secrets are conditional — they are only required when the module that needs them is enabled.
If you hit a `key cannot be found` error, either populate the secret or disable the relevant module.

| Secret key | Required when | Purpose |
|---|---|---|
| `openrouter_api_key` | `programs.opencode.enable = true` (default on) | OpenRouter API key used by opencode and the `q` (qwen-code) alias |
| `github_auth_token` | `programs.opencode.enable = true` (default on) | GitHub personal access token exported as `GITHUB_TOKEN` |
| `forgejo_mcp_token` | `programs.claude-code.enable = true` (default on supported platforms) | Access token for the Forgejo MCP server |

**To opt out of a secret**, disable the module that requires it:

```nix
# disable all three secrets
programs.claude-code.enable = false;
programs.opencode.enable    = false;

# disable only the forgejo token
programs.claude-code.enable = false;

# disable only the openrouter + github tokens
programs.opencode.enable = false;
```

**Minimum `secrets.yaml` structure** (when all modules are enabled):

```yaml
openrouter_api_key: <your OpenRouter API key>
github_auth_token: <your GitHub personal access token>
forgejo_mcp_token: <your Forgejo access token>
```

## Extending dotless

Use `disabledModules` to opt out of any sub-module:

```nix
disabledModules = [ inputs.dotless.homeModules."claude-code" ];
```

Add your own private modules alongside dotless ones:

```nix
imports = [
  inputs.dotless.homeModules.devstation
  ./my-private-module.nix
];
```

Override any option using the standard NixOS module system:

```nix
programs.git.settings.github.user = lib.mkForce "my-github-user";
```

Override an overlay package's arguments with `.override`, for the few packages
that take one. `boom` takes the Doom revision that way:

```nix
nixpkgs.overlays = [ (final: prev: { boom = prev.boom.override { doomRev = "…"; }; }) ];
```

Or repoint the input it comes from, which is usually what you want:

```nix
inputs.dotless.inputs.doomemacs.url = "github:doomemacs/doomemacs/<rev>";
```

### Alacritty

`alacrittyColors.dark` and `alacrittyColors.light` are the palettes for the
desktop's two appearance modes. Set either alone; the other keeps its default,
`kanagawa-dragon` and `solarized-light`. They are the only two keys the
attribute takes.

Each one takes any of three forms. A name dotless ships:

```nix
alacrittyColors.dark = "kanagawa-wave";
```

`kanagawa-wave`, `kanagawa-dragon`, `yorumi-abyss`, `yorumi-mist`,
`solarized-light`, `iterm`, `modus-operandi`, `modus-operandi-tinted`,
`modus-operandi-deuteranopia`.

A theme file in alacritty's own format, so any published theme works unchanged:

```nix
alacrittyColors.dark = "${inputs.self}/themes/gruvbox-dark.toml";
```

Or the `colors` table itself:

```nix
alacrittyColors.dark = {
  primary = { background = "#101010"; foreground = "#f0f0f0"; };
  normal.red = "#c4746e";
};
```

That last form is why the modes are nested: a `colors` table written directly
under `alacrittyColors` would be indistinguishable from a pair of modes, so
the attribute rejects any key but `dark` and `light`.

Whichever form, dotless writes the palette to `colors-dark.toml` and
`colors-light.toml` and the appearance switch copies the live one over
`colors-active.toml`, which alacritty imports and reloads. Don't write those
files yourself - the switch owns them.

### Zed

Zed's two config files layer differently, so dotless ships them differently.

Settings go to `~/.config/zed/global_settings.json`. Zed merges that *below*
your own `settings.json`, per field and recursively, so override one leaf there
and its siblings survive:

```jsonc
// ~/.config/zed/settings.json - yours, never written by dotless
{ "theme": { "dark": "Ayu Dark" } }   // theme.light and theme.mode still apply
```

That file stays hand-editable with no rebuild, and Zed's own UI keeps writing
to it. `base_keymap` is a setting too, so pick a preset there.

To keep that file in your own repo, put it at `config/zed/settings.json` and
opt in - dotless links it out of the store from your `flakeRoot`:

```nix
dotless.editors.zed.userSettings = true;
```

It is declared rather than detected because probing your home with
`builtins.pathExists` is impure and fails in CI. Leave it `false` to manage
`~/.config/zed/settings.json` yourself, or not at all.

If your Zed comes from apt, Homebrew or Zed's own installer, take the config
without the binary:

```nix
dotless.editors.zed.package = null;   # enable stays true
```

Keybindings have no such tier - Zed reads one `keymap.json` - so dotless
generates it from `dotless.editors.zed.keymap`. Zed gives precedence to later
blocks, so append:

```nix
dotless.editors.zed.keymap = lib.mkAfter [
  {
    context = "Editor && !menu";
    bindings."ctrl-s" = "workspace::SaveAll";
  }
];
```

### Doom Emacs

The `doom` module ships dotless's Doom config into `doom-user-dir` as individual
files, so the directory stays writable (Emacs owns `<login>-custom.el` there).
The config is split into `parts/`, loaded by a list in the module's own
`config.el`; both are elisp, so Nix only places them. Compose it instead of
forking it:

```nix
dotless.editors.doom = {
  # init.el's doom! form, as a flat list
  modules = lib.mkForce (lib.filter (m: m != "zen") options.dotless.editors.doom.modules.default);

  # elisp appended to config.el, which loads after every part
  extraConfig = "(setopt doom-theme 'modus-vivendi)";

  extraPackages = "(package! nov)";
  extraFiles."modules/config/mine/config.el".source = ./doom/mine.el;
};
```

For live editing, `profile.liveOverrides.doom` takes a list of paths relative to
`doom-user-dir` (each symlinked out-of-store, dotless's version dropped), or
`true` to hand over the whole directory.

ghostel is the only terminal in it, for Doom's `:term` and for claude-code-ide
alike. The [module README](nix/modules/home-manager/programs/doom/README.md)
covers that wiring and the escape hatches in `+everywhere`.

That module ships the config. Doom itself is a git checkout, which Nix cannot
own, so `boom` manages it: `boom install` clones it, `boom upgrade` re-clones
and reinstalls, rolling back on failure. Both land on PATH with the `emacs`
module.

Which Doom you get is pinned by the `doomemacs` flake input, taken source-only
for its revision alone. So it moves like any other input:

```sh
nix flake update doomemacs   # bump the pin
boom upgrade                 # realize it on this machine
```

Those are two steps on purpose, because the second one re-clones, recompiles and
restarts your Emacs daemon. Until it runs, the lock names a newer Doom than the
disk, the way `flake.lock` outruns a system you have not switched yet. A switch
warns when the two differ rather than acting on its own.

`boom upgrade` therefore means "reinstall at the pinned revision", not "take
upstream's latest". Two consequences worth knowing: the checkout is left
detached, so Doom's own `doom upgrade` does not work there, and `DOOM_REF=<ref>`
overrides the pin for one run, accepting a revision, tag or branch.

### NeoVim

dotless ships its Lua tree as a store path prepended to `runtimepath` and
generates `~/.config/nvim/init.lua` from it, one `require` per piece.
`~/.config/nvim` stays a real directory, so `:Lazy sync` still writes
`lazy-lock.json` into it; dotless seeds that file once, when absent.

```nix
dotless.editors.nvim = {
  modules.diagnostics.enable = false;   # drop one piece
  plugins.octo.enable = false;          # drop one plugin spec file
  lsp.servers = [ "lua_ls" "nixd" ];    # replace the vim.lsp.enable list

  lazy.extraSpecs = [                   # append lazy.nvim specs
    ''{ "ibhagwan/fzf-lua", opts = { defaults = { file_icons = true } } }''
  ];

  extraConfig = ''                      # Lua, after dotless's requires
    vim.keymap.set("n", "<leader>tt", ":Explore .<cr>")
  '';
};
```

`~/.config/nvim/after/**` is sourced last, so a consumer `after/ftplugin/*.lua`
or `after/lsp/*.lua` wins over dotless's without editing it.

To hand-edit files with no rebuild, list them in `profile.liveOverrides.nvim`
as paths under `<flakeRoot>/config/nvim`; `true` takes over the whole
directory. Either way `$DOTLESS_NVIM_RTP` holds dotless's tree, so a
hand-written `init.lua` can still layer on it:

```lua
vim.opt.rtp:prepend(vim.env.DOTLESS_NVIM_RTP)
require("dotless.options").setup()
```

## License

GNU General Public License v3.0 or later — see [LICENSE](LICENSE).
