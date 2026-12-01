{ config, lib, self, flake-parts-lib, ... }:
let
  hermeticLib = import ../lib;
  top = config;
in
{
  options.hermetic = {
    enable = lib.mkEnableOption ''
      the purity check and the purity-lint package.
      Sandboxed tests and VM tests are registered whenever they are defined
    '';

    roots = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      defaultText = lib.literalExpression "[ self.outPath ]";
      description = ''
        Directories to scan for impurities when hermetic.enable is true.
        The default is the flake root.
      '';
    };

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "fixtures/impure" ];
      description = ''
        Path prefixes, relative to each root, that the purity check skips.
      '';
    };
  };

  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { config, ... }:
    {
      options.hermetic.tests = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Derivation name. Defaults to the attribute name.";
              };
              src = lib.mkOption {
                type = lib.types.nullOr lib.types.path;
                default = null;
                description = "Optional source tree unpacked before the script runs.";
              };
              nativeBuildInputs = lib.mkOption {
                type = lib.types.listOf lib.types.package;
                default = [ ];
                description = "Packages added to PATH for the test script.";
              };
              buildInputs = lib.mkOption {
                type = lib.types.listOf lib.types.package;
                default = [ ];
                description = "Packages added to the test's build inputs.";
              };
              script = lib.mkOption {
                type = lib.types.str;
                description = "Bash script. A non-zero exit fails the check.";
              };
            };
          }
        );
        default = { };
        description = ''
          Sandboxed tests. Each attribute becomes checks.<system>.<name>.
        '';
      };

      options.hermetic.vmTests = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Test name. Defaults to the attribute name.";
              };
              nodes = lib.mkOption {
                type = lib.types.attrsOf lib.types.raw;
                description = "NixOS VM nodes, passed to runNixOSTest.";
              };
              testScript = lib.mkOption {
                type = lib.types.str;
                description = "Python test script run by the NixOS test driver.";
              };
              defaults = lib.mkOption {
                type = lib.types.raw;
                default = { };
                description = "Extra NixOS module merged into every node.";
              };
              timeout = lib.mkOption {
                type = lib.types.ints.positive;
                default = 1800;
                description = "Global timeout in seconds.";
              };
              requireKvm = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = ''
                  When true, the test requires the kvm system feature and
                  refuses to fall back to software emulation.
                '';
              };
            };
          }
        );
        default = { };
        description = ''
          NixOS VM tests. Each attribute becomes checks.<system>.<name>.
        '';
      };
    }
  );

  config.perSystem = { config, pkgs, ... }:
    let
      roots =
        if !top.hermetic.enable then
          [ ]
        else if top.hermetic.roots == [ ] then
          [ self.outPath ]
        else
          top.hermetic.roots;
      generated = hermeticLib.mkHermetic {
        inherit pkgs roots;
        exclude = top.hermetic.exclude;
        tests = config.hermetic.tests;
        vmTests = config.hermetic.vmTests;
      };
    in
    {
      checks = generated.checks;
      packages = lib.mkIf top.hermetic.enable {
        purity-lint = generated.packages.purity-lint;
      };
      apps = lib.mkIf top.hermetic.enable {
        purity-lint = generated.apps.purity-lint;
      };
    };
}
