{ pkgs }:
let
  lib = pkgs.lib;
  harness = import ./harness.nix { inherit pkgs lib; };
  runners = import ./runners.nix { inherit pkgs lib harness; };
  sbomLib = import ./sbom { inherit pkgs lib; };
  checks = import ./mk-checks.nix {
    inherit lib runners;
    inherit sbomLib;
  };
in
{
  inherit (harness) mkTest filterSource;
  inherit (runners)
    mkScriptTest
    mkPytest
    mkNodeTest
    mkGoTest
    mkRustTest
    mkPlaywrightTest
    mkIntegrationTest
    mkE2ETest
    mkNixOSTest
    ;
  inherit (checks) mkChecks;
  inherit (sbomLib)
    mkSbom
    validateSbom
    mkSbomAggregate
    ;
  sbom = sbomLib;
}
