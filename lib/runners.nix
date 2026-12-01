{ pkgs, lib, harness }:
let
  fontsConf = pkgs.makeFontsConf {
    fontDirectories = [ "${pkgs.dejavu_fonts}/share/fonts" ];
  };

  # Full Chromium plus the headless shell, without Firefox or WebKit.
  # Playwright resolves these from PLAYWRIGHT_BROWSERS_PATH and must not download.
  playwrightBrowsers = pkgs.playwright-driver.browsers.override {
    withFirefox = false;
    withWebkit = false;
    withFfmpeg = false;
    withChromium = true;
    withChromiumHeadlessShell = true;
  };

  requireCommand =
    name: command:
    if command == "" then throw "nix-hermetic: test '${name}' needs a command." else command;
in
rec {
  mkScriptTest =
    args@{
      name,
      command,
      ...
    }:
    harness.mkTest (
      args
      // {
        command = requireCommand name command;
      }
    );

  mkPytest =
    {
      name,
      src,
      files ? null,
      python ? pkgs.python3,
      pythonPackages ? (_: [ ]),
      pytestArgs ? "",
      directory ? ".",
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 300,
      passthru ? { },
      meta ? { },
    }:
    let
      py = python.withPackages (ps: [ ps.pytest ] ++ pythonPackages ps);
    in
    harness.mkTest {
      inherit
        name
        src
        files
        env
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [ py ];
      command = ''
        cd ${lib.escapeShellArg directory}
        pytest --junitxml="$TMPDIR/junit.xml" -q ${pytestArgs}
      '';
    };

  mkNodeTest =
    {
      name,
      src,
      files ? null,
      nodejs ? pkgs.nodejs,
      testArgs ? "",
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 300,
      passthru ? { },
      meta ? { },
    }:
    harness.mkTest {
      inherit
        name
        src
        files
        env
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [ nodejs ];
      command = ''
        node --test \
          --test-reporter=spec --test-reporter-destination=stdout \
          --test-reporter=junit --test-reporter-destination="$TMPDIR/junit.xml" \
          ${testArgs}
      '';
    };

  mkGoTest =
    {
      name,
      src,
      files ? null,
      go ? pkgs.go,
      directory ? ".",
      testArgs ? ".",
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 600,
      passthru ? { },
      meta ? { },
    }:
    harness.mkTest {
      inherit
        name
        src
        files
        env
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [ go ];
      command = ''
        export GOCACHE="$TMPDIR/go-cache"
        export GOTMPDIR="$TMPDIR"
        export GOPROXY=off
        export GOSUMDB=off
        export GO111MODULE=on
        export CGO_ENABLED=0
        cd ${lib.escapeShellArg directory}
        go test -count=1 ${testArgs}
      '';
    };

  mkRustTest =
    {
      name,
      src,
      files ? null,
      rustc ? pkgs.rustc,
      cargo ? pkgs.cargo,
      directory ? ".",
      testArgs ? "",
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 900,
      passthru ? { },
      meta ? { },
    }:
    harness.mkTest {
      inherit
        name
        src
        files
        env
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [
        rustc
        cargo
        pkgs.stdenv.cc
      ];
      command = ''
        export CARGO_HOME="$TMPDIR/cargo-home"
        export CARGO_TARGET_DIR="$TMPDIR/cargo-target"
        export CARGO_NET_OFFLINE=true
        cd ${lib.escapeShellArg directory}
        cargo test --offline --locked ${testArgs}
      '';
    };

  mkPlaywrightTest =
    {
      name,
      src,
      files ? null,
      command,
      nodejs ? pkgs.nodejs,
      browsers ? playwrightBrowsers,
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 300,
      passthru ? { },
      meta ? { },
    }:
    harness.mkTest {
      inherit
        name
        src
        files
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [
        nodejs
        browsers
      ];
      # Chromium's own sandbox uses user namespaces, which cannot nest inside
      # the Nix sandbox. --no-sandbox is required; the Nix sandbox is the boundary.
      # Browsers come from nixpkgs (playwright-driver), not from a download.
      # Node's ESM loader ignores NODE_PATH, so the package is linked into
      # node_modules where resolution walks up from the test file.
      env = env // {
        PLAYWRIGHT_BROWSERS_PATH = browsers;
        PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1";
        PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
        FONTCONFIG_FILE = fontsConf;
      };
      command = ''
        mkdir -p node_modules
        ln -sfn ${pkgs.playwright-driver} node_modules/playwright-core
        ${requireCommand name command}
      '';
    };

  mkIntegrationTest =
    {
      name,
      src,
      files ? null,
      command,
      services ? [ ],
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 300,
      passthru ? { },
      meta ? { },
    }:
    let
      startServices = lib.concatMapStringsSep "\n" (
        svc:
        if svc.name or "" == "" || svc.command or "" == "" || svc.ready or "" == "" then
          throw "nix-hermetic: each service needs name, command, and ready."
        else
          ''
            echo "hermetic: starting service ${svc.name}"
            ${svc.command} >"$TMPDIR/svc-${svc.name}.log" 2>&1 &
            pid=$!
            pids="$pids $pid"
            deadline=$((SECONDS + ${toString (svc.timeoutSec or 30)}))
            until ${svc.ready}; do
              if ! kill -0 "$pid" 2>/dev/null; then
                echo "hermetic: service ${svc.name} exited before it was ready" >&2
                cat "$TMPDIR/svc-${svc.name}.log" >&2
                exit 1
              fi
              if [ "$SECONDS" -ge "$deadline" ]; then
                echo "hermetic: service ${svc.name} was not ready in time" >&2
                cat "$TMPDIR/svc-${svc.name}.log" >&2
                exit 1
              fi
              sleep 0.2
            done
          ''
      ) services;
    in
    harness.mkTest {
      inherit
        name
        src
        files
        env
        timeoutSec
        passthru
        meta
        ;
      runtimeInputs = runtimeInputs ++ [ pkgs.curl ];
      command = ''
        pids=""
        cleanup() {
          if [ -n "$pids" ]; then
            # shellcheck disable=SC2086
            kill $pids 2>/dev/null || true
          fi
        }
        trap cleanup EXIT
        ${startServices}
        ${requireCommand name command}
      '';
    };

  mkNixOSTest =
    {
      name,
      nodes ? { },
      containers ? { },
      testScript,
      defaults ? { },
      nodeDefaults ? { },
      enableKvm ? true,
      # Extra test-module settings (globalTimeout, passthru, meta, ...).
      extra ? { },
      passthru ? { },
      meta ? { },
    }:
    let
      baseModule = {
        inherit
          name
          nodes
          containers
          testScript
          ;
        defaults = {
          documentation.enable = lib.mkDefault false;
          documentation.nixos.enable = lib.mkDefault false;
          documentation.man.enable = lib.mkDefault false;
          documentation.doc.enable = lib.mkDefault false;
          virtualisation.memorySize = lib.mkDefault 768;
          virtualisation.cores = lib.mkDefault 2;
          virtualisation.diskSize = lib.mkDefault 2048;
          virtualisation.graphics = lib.mkDefault false;
        };
        nodeDefaults = nodeDefaults;
      };
      userModule = {
        defaults = defaults;
      };
      kvmModule = lib.optionalAttrs (!enableKvm) {
        requiredFeatures.kvm = lib.mkForce false;
      };
      raw = pkgs.testers.runNixOSTest {
        imports = [
          baseModule
          userModule
          kvmModule
          extra
        ];
      };
      testDrv =
        if lib.isDerivation raw then
          raw
        else
          raw.test or (throw "nix-hermetic: runNixOSTest did not return a derivation.");
    in
    harness.wrapResult {
      inherit name passthru meta;
      testDrv = testDrv;
    };

  # Sandbox services, or a NixOS VM when `nodes` / `containers` is set.
  mkE2ETest =
    args@{
      name,
      nodes ? { },
      containers ? { },
      ...
    }:
    if nodes != { } || containers != { } then
      mkNixOSTest {
        inherit name nodes containers;
        testScript = args.testScript or (throw "nix-hermetic: e2e test '${name}' needs testScript.");
        defaults = args.defaults or { };
        nodeDefaults = args.nodeDefaults or { };
        enableKvm = args.enableKvm or true;
        extra = args.extra or { };
        passthru = args.passthru or { };
        meta = args.meta or { };
      }
    else
      mkIntegrationTest {
        inherit name;
        src = args.src or (throw "nix-hermetic: e2e test '${name}' needs src.");
        files = args.files or null;
        command = args.command or (throw "nix-hermetic: e2e test '${name}' needs a command.");
        services = args.services or (throw "nix-hermetic: e2e test '${name}' needs services or nodes.");
        runtimeInputs = args.runtimeInputs or [ ];
        env = args.env or { };
        timeoutSec = args.timeoutSec or 300;
        passthru = args.passthru or { };
        meta = args.meta or { };
      };
}
