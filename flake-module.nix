# flake-parts module. Consumers add this to `imports` and set `hermetic.tests`.
# Each test becomes `checks.<system>.<name>`. When SBOM is enabled (default),
# each test also gets `checks.sbom-<name>` and `packages.sbom-<name>`.
{ lib, flake-parts-lib, ... }:
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { config, pkgs, ... }:
    let
      hermetic = import ./lib { inherit pkgs; };
      enabled = config.hermetic.tests != { };
      result = hermetic.mkChecks {
        src = config.hermetic.src;
        tests = config.hermetic.tests;
        sbom = {
          enable = config.hermetic.sbom.enable;
          flakeLock = config.hermetic.sbom.flakeLock;
          spdx = config.hermetic.sbom.spdx;
        };
      };
    in
    {
      options.hermetic.src = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Source root used by tests that do not set their own `src`.
          Pair this with each test's `files` list so unrelated files stay out of the hash.
        '';
      };

      options.hermetic.tests = lib.mkOption {
        type = lib.types.attrsOf lib.types.raw;
        default = { };
        description = ''
          Tests to expose as `checks`. The attribute name is the test name.
          `type` selects a runner: script, pytest, node, go, rust, playwright,
          integration, e2e, or nixos. See the README for each runner's fields.
        '';
        example = lib.literalExpression ''
          {
            hello = {
              type = "script";
              files = [ "hello.sh" ];
              command = "bash hello.sh";
            };
          }
        '';
      };

      options.hermetic.sbom.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Build a separate CycloneDX (and SPDX) SBOM derivation per test and
          expose schema-validation checks. SBOMs depend on the test output;
          they do not change the test derivation hash.
        '';
      };

      options.hermetic.sbom.spdx = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Also emit SPDX 2.3 JSON beside CycloneDX.";
      };

      options.hermetic.sbom.flakeLock = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to this flake's `flake.lock`. When set, locked inputs (including
          the nixpkgs revision) appear in each SBOM. Relative `path:` inputs are
          recorded without a narHash, same as the lock file.
        '';
        example = lib.literalExpression "./flake.lock";
      };

      config = lib.mkIf enabled {
        checks = result.checks;
        packages = result.packages // {
          hermetic-manifest = pkgs.writeText "hermetic-manifest.json" (
            builtins.toJSON result.manifest
          );
        };
      };
    }
  );
}
