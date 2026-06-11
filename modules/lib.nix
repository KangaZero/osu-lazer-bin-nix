# Shared internals for the home-manager and NixOS `programs.osu` modules.
#
# osu!lazer has no drop-in Songs/Skins folders: everything lives in a Realm
# database (~/.local/share/osu/client.realm) with files stored content-addressed
# under files/. Content therefore has to be *imported through the running game*.
#
# osu! imports any .osz/.osk passed as a launch argument (this is how
# double-click / file-association imports work; see osu.Desktop/Program.cs).
# So we Nix-fetch the files and wrap `osu!` with a launcher that feeds any
# not-yet-imported files to the game on startup, tracking what it has already
# handed over in a per-user state file keyed by store path.
{ lib }:
let
  inherit (lib) types mkOption mkEnableOption;

  # A single downloadable beatmap set (.osz) or skin (.osk).
  contentSubmodule =
    ext:
    types.submodule (
      { config, ... }: {
        options = {
          url = mkOption {
            type = types.str;
            description = "Direct download URL to the ${ext} file.";
            example =
              if ext == ".osz" then "https://catboy.best/d/1234567" else "https://example.com/skins/my-skin.osk";
          };

          hash = mkOption {
            type = types.str;
            default = "";
            description = ''
              SRI hash of the file, e.g. "sha256-AAAA...". Recommended.
              Set exactly one of {option}`hash` or {option}`sha256`.
              Get it with: `nix store prefetch-file --name <name>${ext} <url>`.
            '';
          };

          sha256 = mkOption {
            type = types.str;
            default = "";
            description = ''
              sha256 hash (base32 or hex). Alternative to {option}`hash`.
            '';
          };

          name = mkOption {
            type = types.str;
            default =
              let
                base = baseNameOf config.url;
              in
              if lib.hasSuffix ext base then base else "${base}${ext}";
            defaultText = lib.literalMD "derived from the URL, ending in `${ext}`";
            description = ''
              Store file name. Must end in `${ext}` so osu! recognises the
              archive type. Override this when the URL has no clean basename
              (e.g. a mirror download endpoint or one with query parameters).
            '';
          };
        };
      }
    );
in
rec {
  # Option set shared by both modules, mounted at `programs.osu`.
  mkOptions = { pkgs }: {
    enable = mkEnableOption "osu!lazer with declaratively managed beatmaps and skins";

    package = mkOption {
      type = types.package;
      default = pkgs.osu-lazer-bin;
      defaultText = lib.literalExpression "pkgs.osu-lazer-bin";
      description = ''
        The osu!lazer package to wrap. For Wayland, override it, e.g.
        `pkgs.osu-lazer-bin.override { nativeWayland = true; }`.
      '';
    };

    maps = mkOption {
      type = types.listOf (contentSubmodule ".osz");
      default = [ ];
      description = ''
        Beatmap sets (.osz) to import into osu! on launch. Each entry is
        fetched at build time and handed to the game the first time it is seen.
      '';
      example = lib.literalExpression ''
        [
          { url = "https://catboy.best/d/1234567"; sha256 = "..."; name = "blue-zenith.osz"; }
        ]
      '';
    };

    skins = mkOption {
      type = types.listOf (contentSubmodule ".osk");
      default = [ ];
      description = ''
        Skins (.osk) to import into osu! on launch. Same fetch/import model as
        {option}`programs.osu.maps`.
      '';
      example = lib.literalExpression ''
        [
          { url = "https://example.com/skins/seoul.osk"; hash = "sha256-..."; }
        ]
      '';
    };
  };

  # Assertions to surface a friendly error instead of a raw fetchurl failure.
  mkAssertions =
    cfg:
    let
      missingHash = builtins.filter (e: e.hash == "" && e.sha256 == "") (cfg.maps ++ cfg.skins);
    in
    [
      {
        assertion = missingHash == [ ];
        message =
          "programs.osu: every map/skin needs a `hash` or `sha256`. Missing for: "
          + lib.concatMapStringsSep ", " (e: e.url) missingHash;
      }
    ];

  # Build the package the modules actually install.
  mkPackage =
    { pkgs, cfg }:
    let
      fetch =
        spec:
        pkgs.fetchurl (
          {
            inherit (spec) url name;
          }
          // (if spec.hash != "" then { inherit (spec) hash; } else { inherit (spec) sha256; })
        );

      allFiles = map fetch (cfg.maps ++ cfg.skins);

      # One store path per line; consumed by the launcher at runtime.
      importList = pkgs.writeText "osu-nix-import-list" (
        lib.concatStringsSep "\n" (map toString allFiles)
      );

      realPkg = cfg.package;

      # The import logic lives in osu-launch.sh (single source of truth, shared
      # with tests/launcher-test.sh). We just inject the two inputs and run it.
      launcher = pkgs.writeShellScript "osu-launch" ''
        export OSU_IMPORT_LIST=${importList}
        export OSU_REAL_BIN=${lib.escapeShellArg "${realPkg}/bin/osu!"}
        exec ${pkgs.runtimeShell} ${./osu-launch.sh} "$@"
      '';

      wrapped = pkgs.symlinkJoin {
        name = "${realPkg.name or "osu-lazer-bin"}-with-content";
        paths = [ realPkg ];
        postBuild = ''
          # Route every launch (CLI and .desktop) through the import launcher.
          rm -f "$out/bin/osu!"
          ln -s ${launcher} "$out/bin/osu!"

          # Rewrite desktop entries so launching from the app menu also imports.
          if [ -d "$out/share/applications" ]; then
            for d in "$out/share/applications"/*.desktop; do
              [ -e "$d" ] || continue
              real=$(readlink -f "$d")
              rm -f "$d"
              sed -E "s|^Exec=.*|Exec=$out/bin/osu! %U|" "$real" > "$d"
            done
          fi
        '';
        meta = realPkg.meta or { };
      };
    in
    # The wrapper assumes the Linux $out/bin/osu! layout. On Darwin the package
    # ships an .app bundle instead, so fall back to the unmodified package.
    if !pkgs.stdenv.isLinux then
      lib.warnIf (cfg.maps != [ ] || cfg.skins != [ ])
        "programs.osu: automatic map/skin import is only wired up on Linux; installing osu! without it on this platform."
        realPkg
    else if cfg.maps == [ ] && cfg.skins == [ ] then
      realPkg
    else
      wrapped;
}
