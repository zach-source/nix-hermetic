{ pkgs
, roots ? [ ]
, exclude ? [ ]
, tests ? { }
, vmTests ? { }
}:
let
  inherit (pkgs) lib;
  mkHermeticTest = import ./hermetic-test.nix;
  mkVmTest = import ./vm-test.nix;
  mkPurityCheck = import ./purity-check.nix;
  purityLint = pkgs.callPackage ../packages/purity-lint.nix { };

  callTest = name: spec:
    mkHermeticTest {
      inherit pkgs;
      name = if spec.name or null == null then name else spec.name;
      src = spec.src or null;
      nativeBuildInputs = spec.nativeBuildInputs or [ ];
      buildInputs = spec.buildInputs or [ ];
      script = spec.script;
    };

  callVm = name: spec:
    mkVmTest {
      inherit pkgs;
      name = if spec.name or null == null then name else spec.name;
      nodes = spec.nodes;
      testScript = spec.testScript;
      defaults = spec.defaults or { };
      timeout = spec.timeout or 1800;
      requireKvm = spec.requireKvm or false;
    };

  testChecks = lib.mapAttrs callTest tests;
  vmChecks = lib.mapAttrs callVm vmTests;
  purityChecks = lib.optionalAttrs (roots != [ ]) {
    purity = mkPurityCheck {
      inherit pkgs roots exclude purityLint;
    };
  };

  testNames = lib.attrNames testChecks;
  vmNames = lib.attrNames vmChecks;
  overlap = lib.intersectLists testNames vmNames;
  overlapPurity = lib.intersectLists (lib.attrNames purityChecks) (testNames ++ vmNames);
in
assert lib.assertMsg (overlap == [ ])
  "nix-hermetic: the same name is used for a test and a vmTest: ${toString overlap}";
assert lib.assertMsg (overlapPurity == [ ])
  "nix-hermetic: a test is named 'purity', which is reserved for the purity check";
{
  checks = purityChecks // testChecks // vmChecks;
  packages.purity-lint = purityLint;
  apps.purity-lint = {
    type = "app";
    program = "${purityLint}/bin/purity-lint";
    meta.description = "Lint Nix flakes for unpinned inputs and other impurities";
  };
}
