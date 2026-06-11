# osu-lazer-bin-nix

Declaratively manage **osu!lazer** beatmaps and skins with Nix. Provides a
`programs.osu` option set for both **home-manager** and **NixOS**, wrapping
[`osu-lazer-bin`](https://github.com/NixOS/nixpkgs/tree/nixos-26.05/pkgs/by-name/os/osu-lazer-bin)
so the maps/skins you list are imported into the game on launch.

## How it works (and the one important caveat)

osu!lazer does **not** have drop-in `Songs/` and `Skins/` folders like osu!stable.
Everything you import lives in a Realm database (`~/.local/share/osu/client.realm`),
with the file contents stored content-addressed under `files/`. You therefore
**cannot** populate it by symlinking files into place — content has to be
*imported through the running game*.

osu! imports any `.osz`/`.osk` file passed as a launch argument (this is how
double-click / file-association imports work). So this module:

1. **Fetches** each map/skin you list (at build time, via `fetchurl`).
2. **Wraps `osu!`** with a launcher that hands any not-yet-imported files to the
   game on startup. It tracks what it has already imported in
   `~/.local/share/osu/.nix-imported` (keyed by Nix store path), so files are
   imported once; changing a file's content gives it a new store path and it is
   re-imported. The first launch after adding maps will show import progress in
   the game; subsequent launches start normally.

Both CLI (`osu!`) and the desktop/app-menu entry go through this launcher.

> **Platform note:** automatic import is wired up on **Linux** only (it relies on
> the `bin/osu!` layout). On macOS the module installs osu! unmodified.

## Usage

Add the flake as an input:

```nix
{
  inputs.osu-lazer-bin-nix.url = "github:KangaZero/osu-lazer-bin-nix";
}
```

### home-manager

```nix
{ inputs, ... }:
{
  imports = [ inputs.osu-lazer-bin-nix.homeManagerModules.osu ];

  programs.osu = {
    enable = true;

    maps = [
      { url = "https://catboy.best/d/1234567"; sha256 = "..."; name = "blue-zenith.osz"; }
      { url = "https://catboy.best/d/7654321"; hash  = "sha256-..."; }
    ];

    skins = [
      { url = "https://example.com/skins/seoul.osk"; sha256 = "..."; }
    ];
  };
}
```

### NixOS

```nix
{ inputs, ... }:
{
  imports = [ inputs.osu-lazer-bin-nix.nixosModules.osu ];

  nixpkgs.config.allowUnfree = true; # osu-lazer-bin is unfree-redistributable

  programs.osu = {
    enable = true;
    maps  = [ { url = "https://catboy.best/d/1234567"; sha256 = "..."; } ];
    skins = [ { url = "https://example.com/skins/seoul.osk"; sha256 = "..."; } ];
  };
}
```

## Options

`programs.osu`:

| Option    | Type            | Description |
| --------- | --------------- | ----------- |
| `enable`  | bool            | Install osu!lazer with declarative content. |
| `package` | package         | Package to wrap. Default `pkgs.osu-lazer-bin`. For Wayland: `pkgs.osu-lazer-bin.override { nativeWayland = true; }`. |
| `maps`    | list of entries | Beatmap sets (`.osz`) to import. |
| `skins`   | list of entries | Skins (`.osk`) to import. |

Each `maps`/`skins` entry:

| Field    | Type   | Description |
| -------- | ------ | ----------- |
| `url`    | str    | Direct download URL. |
| `hash`   | str    | SRI hash, e.g. `"sha256-..."`. Set this **or** `sha256`. |
| `sha256` | str    | sha256 (base32/hex). Alternative to `hash`. |
| `name`   | str    | Store file name; must end in `.osz`/`.osk`. Defaults to the URL basename (override if the URL has no clean basename or has query parameters). |

## Getting hashes

```sh
# prints the store path and an SRI hash you can paste into `hash = ...`
nix store prefetch-file --name blue-zenith.osz https://catboy.best/d/1234567
```

Make sure `name` (or the URL basename) ends in `.osz` for beatmaps or `.osk`
for skins so osu! picks the right importer.

## Notes & limits

- **Mirrors:** osu! does not host direct beatmap downloads without auth; use a
  mirror (e.g. catboy.best / beatconnect / nerinyan). URLs must be stable —
  pinning the `hash` makes the build reproducible regardless.
- **Removing** a map/skin from the list does *not* delete it from osu! — the
  Realm DB is owned by the game. Delete it in-game.
- The `.nix-imported` state file lives in your osu data dir; deleting it makes
  the launcher re-offer all listed files for import (osu! deduplicates by hash).
