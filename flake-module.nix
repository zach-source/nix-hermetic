# flake-parts module. Consumers add this to `imports` and set `hermetic.tests`.
# Each test becomes `checks.<system>.<name>`.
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

      config = lib.mkIf enabled {
        checks = result.checks;
        packages.hermetic-manifest = pkgs.writeText "hermetic-manifest.json" (
          builtins.toJSON result.manifest
        );
      };
    }
  );
}
