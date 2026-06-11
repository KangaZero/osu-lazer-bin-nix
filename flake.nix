{
  description = "Declarative osu!lazer beatmaps & skins via Nix (programs.osu)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = lib.genAttrs systems;

      # Exactly the files we lint/test, so the check derivations have a stable
      # input hash (no .git, result symlinks, .direnv, etc).
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./flake.nix
          ./modules
          ./tests
        ];
      };
    in
    {
      homeManagerModules = rec {
        osu = import ./modules/home-manager.nix;
        default = osu;
      };

      nixosModules = rec {
        osu = import ./modules/nixos.nix;
        default = osu;
      };

      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.osu-lazer-bin;
          inherit (pkgs) osu-lazer-bin;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          # `nixfmt --check` over every tracked .nix file.
          formatting = pkgs.runCommand "check-formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            cd ${src}
            nixfmt --check flake.nix modules/*.nix
            touch $out
          '';

          # Dead/unused code.
          deadnix = pkgs.runCommand "check-deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
            cd ${src}
            deadnix --fail flake.nix modules/*.nix
            touch $out
          '';

          # Static analysis / anti-pattern lints.
          statix = pkgs.runCommand "check-statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
            statix check ${src}
            touch $out
          '';

          # Unit test for the import/dedup/passthrough logic in osu-launch.sh.
          launcher =
            pkgs.runCommand "check-launcher"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.gnugrep
                  pkgs.gnused
                ];
              }
              ''
                bash ${src}/tests/launcher-test.sh
                touch $out
              '';

          # Force a full evaluation of the module graph (options + fetch + the
          # symlinkJoin wrapper) using a free stub package, so eval regressions
          # fail CI. Only evaluates — does not build the wrapper or fetch files.
          module-eval =
            let
              eval = lib.evalModules {
                modules = [
                  (import ./modules/nixos.nix)
                  { _module.args.pkgs = pkgs; }
                  {
                    options.environment.systemPackages = lib.mkOption {
                      type = lib.types.listOf lib.types.package;
                      default = [ ];
                    };
                    options.assertions = lib.mkOption {
                      type = lib.types.listOf lib.types.unspecified;
                      default = [ ];
                    };
                  }
                  {
                    programs.osu = {
                      enable = true;
                      package = pkgs.hello; # free stand-in for the unfree osu-lazer-bin
                      maps = [
                        {
                          url = "https://example.com/x";
                          sha256 = lib.fakeSha256;
                          name = "x.osz";
                        }
                      ];
                    };
                  }
                ];
              };
              wrapped = lib.head eval.config.environment.systemPackages;
            in
            pkgs.runCommand "check-module-eval" { } ''
              echo "evaluated: ${wrapped.drvPath}" > $out
            '';
        }
      );

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
