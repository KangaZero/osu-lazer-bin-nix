# home-manager module: programs.osu
#
# Usage (flake): imports = [ inputs.osu-lazer-bin-nix.homeManagerModules.osu ];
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
    home.packages = [ (osu.mkPackage { inherit pkgs cfg; }) ];
  };
}
