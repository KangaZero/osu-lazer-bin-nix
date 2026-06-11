# NixOS module: programs.osu
#
# Usage (flake): imports = [ inputs.osu-lazer-bin-nix.nixosModules.osu ];
#
# The package is installed system-wide; the actual import into the Realm DB
# still happens per-user the first time each user launches osu!.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  osu = import ./lib.nix { inherit lib; };
  cfg = config.programs.osu;
in
{
  options.programs.osu = osu.mkOptions { inherit pkgs; };

  config = lib.mkIf cfg.enable {
    assertions = osu.mkAssertions cfg;
    environment.systemPackages = [ (osu.mkPackage { inherit pkgs cfg; }) ];
  };
}
