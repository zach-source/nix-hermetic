{ lib, runners, sbomLib }:
let
  defaultTags = {
    script = [
      "unit"
      "script"
    ];
    pytest = [
      "unit"
      "python"
    ];
    node = [
      "unit"
      "node"
    ];
    go = [
      "unit"
      "go"
    ];
    rust = [
      "unit"
      "rust"
    ];
    playwright = [
      "e2e"
      "browser"
    ];
    integration = [
      "integration"
      "e2e"
    ];
    e2e = [ "e2e" ];
    nixos = [
      "nixos"
      "e2e"
    ];
  };

  tagsOf =
    spec:
    lib.unique (
      (defaultTags.${spec.type or ""} or [ ]) ++ (spec.tags or [ ]) ++ (spec.groups or [ ])
    );

  requireSrc =
    name: src:
    if src == null then
      throw "nix-hermetic: test '${name}' has no src. Set hermetic.src or the test's src."
    else
      src;

  commonOf =
    name: spec: src:
    {
      inherit name;
      src = requireSrc name (if spec.src or null != null then spec.src else src);
      files = spec.files or null;
      runtimeInputs = spec.runtimeInputs or [ ];
      env = spec.env or { };
      passthru.tags = tagsOf spec;
      meta = spec.meta or { };
    }
    // lib.optionalAttrs (spec ? timeoutSec) { inherit (spec) timeoutSec; };

  build =
    name: spec: src:
    let
      common = commonOf name spec src;
      kind = spec.type or (throw "nix-hermetic: test '${name}' needs a type.");
    in
    if kind == "script" then
      runners.mkScriptTest (
        common // { command = spec.command or (throw "nix-hermetic: test '${name}' needs a command."); }
      )
    else if kind == "pytest" then
      runners.mkPytest (
        common
        // lib.optionalAttrs (spec ? python) { inherit (spec) python; }
        // lib.optionalAttrs (spec ? pythonPackages) { inherit (spec) pythonPackages; }
        // lib.optionalAttrs (spec ? pytestArgs) { inherit (spec) pytestArgs; }
        // lib.optionalAttrs (spec ? directory) { inherit (spec) directory; }
      )
    else if kind == "node" then
      runners.mkNodeTest (
        common
        // lib.optionalAttrs (spec ? nodejs) { inherit (spec) nodejs; }
        // lib.optionalAttrs (spec ? testArgs) { inherit (spec) testArgs; }
      )
    else if kind == "go" then
      runners.mkGoTest (
        common
        // lib.optionalAttrs (spec ? go) { inherit (spec) go; }
        // lib.optionalAttrs (spec ? directory) { inherit (spec) directory; }
        // lib.optionalAttrs (spec ? testArgs) { inherit (spec) testArgs; }
      )
    else if kind == "rust" then
      runners.mkRustTest (
        common
        // lib.optionalAttrs (spec ? directory) { inherit (spec) directory; }
        // lib.optionalAttrs (spec ? testArgs) { inherit (spec) testArgs; }
      )
    else if kind == "playwright" then
      runners.mkPlaywrightTest (
        common
        // {
          command = spec.command or (throw "nix-hermetic: test '${name}' needs a command.");
        }
        // lib.optionalAttrs (spec ? nodejs) { inherit (spec) nodejs; }
        // lib.optionalAttrs (spec ? browsers) { inherit (spec) browsers; }
      )
    else if kind == "integration" then
      runners.mkIntegrationTest (
        common
        // {
          command = spec.command or (throw "nix-hermetic: test '${name}' needs a command.");
          services = spec.services or [ ];
        }
      )
    else if kind == "e2e" then
      runners.mkE2ETest (
        common
        // {
          command = spec.command or "";
          services = spec.services or [ ];
          nodes = spec.nodes or { };
          containers = spec.containers or { };
          testScript = spec.testScript or "";
        }
        // lib.optionalAttrs (spec ? defaults) { inherit (spec) defaults; }
        // lib.optionalAttrs (spec ? nodeDefaults) { inherit (spec) nodeDefaults; }
        // lib.optionalAttrs (spec ? enableKvm) { inherit (spec) enableKvm; }
        // lib.optionalAttrs (spec ? extra) { inherit (spec) extra; }
      )
    else if kind == "nixos" then
      runners.mkNixOSTest {
        inherit name;
        nodes = spec.nodes or { };
        containers = spec.containers or { };
        testScript = spec.testScript or (throw "nix-hermetic: test '${name}' needs testScript.");
        defaults = spec.defaults or { };
        nodeDefaults = spec.nodeDefaults or { };
        enableKvm = spec.enableKvm or true;
        extra = spec.extra or { };
        passthru.tags = tagsOf spec;
        meta = spec.meta or { };
      }
    else
      throw "nix-hermetic: test '${name}' has unknown type '${kind}'.";

  mkSbomForTest =
    name: testDrv: sbomCfg:
    let
      hermetic = testDrv.passthru.hermetic or { };
      # Guest system toplevels are the real NixOS closure. The vm-test-run
      # output itself often has empty runtime references.
      guestRoots = hermetic.guestSystems or [ ];
      driverRoot = lib.optional (hermetic ? driver && hermetic.driver != null) hermetic.driver;
      extraRoots = guestRoots ++ driverRoot;
      # User runtimeInputs plus always-on harness tools (bash/coreutils).
      runtimeInputs =
        (hermetic.runtimeInputs or [ ]) ++ (hermetic.sandboxTools or [ ]);
    in
    sbomLib.mkSbom {
      inherit name;
      inherit testDrv;
      filteredSrc = hermetic.filtered or null;
      inherit runtimeInputs;
      inherit extraRoots;
      flakeLock = sbomCfg.flakeLock or null;
      spdx = sbomCfg.spdx or true;
    };
in
{
  mkChecks =
    {
      src ? null,
      tests,
      # Separate SBOM derivations. Off by default for raw lib users; the
      # flake-parts module turns this on unless hermetic.sbom.enable = false.
      sbom ? {
        enable = false;
        flakeLock = null;
        spdx = true;
      },
    }:
    let
      checks = lib.mapAttrs (name: spec: build name spec src) tests;
      sbomCfg = {
        enable = sbom.enable or false;
        flakeLock = sbom.flakeLock or null;
        spdx = sbom.spdx or true;
      };
      sboms = lib.optionalAttrs sbomCfg.enable (
        lib.mapAttrs (name: testDrv: mkSbomForTest name testDrv sbomCfg) checks
      );
      sbomChecks = lib.mapAttrs' (
        name: sbomDrv:
        lib.nameValuePair "sbom-${name}" (
          sbomLib.validateSbom {
            inherit name;
            sbom = sbomDrv;
            spdx = sbomCfg.spdx;
          }
        )
      ) sboms;
      sbomPackages = lib.mapAttrs' (
        name: sbomDrv: lib.nameValuePair "sbom-${name}" sbomDrv
      ) sboms;
      aggregate =
        if sboms == { } then
          null
        else
          sbomLib.mkSbomAggregate {
            sboms = sboms;
          };
    in
    {
      checks = checks // sbomChecks;
      packages =
        sbomPackages
        // lib.optionalAttrs (aggregate != null) {
          hermetic-sboms = aggregate;
        };
      sboms = sboms;
      aggregateSbom = aggregate;
      manifest = {
        version = 1;
        tests = lib.mapAttrs (name: spec: {
          type = spec.type;
          tags = tagsOf spec;
          files = spec.files or null;
          sbom = if sbomCfg.enable then "sbom-${name}" else null;
        }) tests;
        sbom = {
          enable = sbomCfg.enable;
          spdx = sbomCfg.spdx;
        };
      };
    };
}
