{ pkgs, lib }:
let
  source = import ./source.nix { inherit lib; };

  probe = pkgs.writers.writePython3 "hermetic-network-probe" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./network-probe.py
  );
  writeJunit = pkgs.writers.writePython3 "hermetic-write-junit" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./write-junit.py
  );

  assertName =
    name:
    if builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" name == null then
      throw "nix-hermetic: test name '${name}' must match [A-Za-z0-9][A-Za-z0-9._-]*."
    else
      name;

  # Derivations and paths are coerced so runners can put store paths in `env`
  # without dropping their build dependency (escapeShellArg keeps the context).
  shellValue =
    name: value:
    if lib.isString value || lib.isDerivation value || lib.isPath value then
      lib.escapeShellArg value
    else
      throw "nix-hermetic: env.${name} must be a string, path, or package.";

  shellEnv =
    env:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: value:
        if builtins.match "[A-Za-z_][A-Za-z0-9_]*" name == null then
          throw "nix-hermetic: env name '${name}' is not a shell identifier."
        else
          "export ${name}=${shellValue name value}"
      ) env
    );
in
{
  inherit (source) filterSource;
  inherit probe writeJunit;

  # Run `command` in the build sandbox. Success is the existence of $out;
  # failure is a non-zero build, with the log on stdout and JUnit beside it
  # when the build is kept.
  mkTest =
    {
      name,
      src,
      files ? null,
      command,
      runtimeInputs ? [ ],
      env ? { },
      timeoutSec ? 300,
      requiredSystemFeatures ? [ ],
      meta ? { },
      passthru ? { },
    }:
    let
      testName = assertName name;
      safe = lib.strings.sanitizeDerivationName testName;
      filtered = source.filterSource src files;
      commandScript = pkgs.writeShellScript "hermetic-${safe}-cmd" ''
        set -euo pipefail
        ${shellEnv env}
        ${command}
      '';
    in
    pkgs.runCommand "hermetic-${safe}"
      {
        inherit filtered;
        nativeBuildInputs = runtimeInputs ++ [
          pkgs.coreutils
          pkgs.bash
        ];
        requiredSystemFeatures = requiredSystemFeatures;
        passthru = passthru // {
          hermetic = {
            inherit
              testName
              files
              timeoutSec
              filtered
              ;
            # Packages on PATH / in the sandbox while the test ran. Passthru only;
            # does not change the derivation hash. Used as SBOM closure roots.
            runtimeInputs = runtimeInputs;
            # Always-present harness tools (not part of the user-facing list).
            sandboxTools = [
              pkgs.coreutils
              pkgs.bash
            ];
            guestSystems = [ ];
            kind = "sandbox";
          };
        };
        meta = meta // {
          description = meta.description or "Hermetic test ${testName}";
          platforms = meta.platforms or lib.platforms.linux;
        };
      }
      ''
        set -eu
        mkdir -p "$out" "$TMPDIR/home" "$TMPDIR/xdg" "$TMPDIR/runtime" "$TMPDIR/work"
        export HOME="$TMPDIR/home"
        export XDG_CACHE_HOME="$TMPDIR/xdg"
        export XDG_RUNTIME_DIR="$TMPDIR/runtime"
        unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy || true

        if ! ${probe}; then
          echo "hermetic: ${testName} aborted because the build can use the network." >&2
          exit 1
        fi

        cp -a "$filtered"/. "$TMPDIR/work"/
        chmod -R u+w "$TMPDIR/work"
        cd "$TMPDIR/work"

        set +e
        timeout --foreground --kill-after=20s ${toString timeoutSec}s ${commandScript} >"$TMPDIR/test.log" 2>&1
        rc=$?
        set -e

        echo "----- ${testName} (exit $rc) -----"
        cat "$TMPDIR/test.log" || true
        echo "----- end ${testName} -----"

        if [ -s "$TMPDIR/junit.xml" ]; then
          cp "$TMPDIR/junit.xml" "$out/junit.xml"
        else
          ${writeJunit} ${lib.escapeShellArg testName} "$rc" "$TMPDIR/test.log" "$out/junit.xml"
        fi
        cp "$TMPDIR/test.log" "$out/log.txt"
        if [ "$rc" -eq 0 ]; then
          echo passed > "$out/result"
        else
          echo "hermetic: ${testName} failed (exit $rc)." >&2
          if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
            echo "hermetic: timed out after ${toString timeoutSec}s." >&2
          fi
          exit "$rc"
        fi
      '';

  # Attach a JUnit summary to a derivation that already is the test (NixOS VM).
  # The inner derivation runs first, still inside the sandbox.
  wrapResult =
    {
      name,
      testDrv,
      passthru ? { },
      meta ? { },
      # Guest NixOS system toplevels (one per node). Passthru for SBOM roots.
      guestSystems ? null,
    }:
    let
      testName = assertName name;
      safe = lib.strings.sanitizeDerivationName testName;
      # Prefer an explicit list; otherwise pull toplevels off runNixOSTest.nodes.
      resolvedGuests =
        if guestSystems != null then
          guestSystems
        else if testDrv ? nodes then
          lib.mapAttrsToList (_name: node: node.system.build.toplevel) testDrv.nodes
        else
          [ ];
      driver = if testDrv ? driver then testDrv.driver else null;
    in
    pkgs.runCommand "hermetic-${safe}"
      {
        inherit testDrv;
        passthru = passthru // {
          nixosTest = testDrv;
          hermetic = {
            inherit testName;
            filtered = null;
            kind = "nixos";
            nixosTest = testDrv;
            guestSystems = resolvedGuests;
            driver = driver;
            runtimeInputs = [ ];
            sandboxTools = [ ];
          };
        };
        meta = meta // {
          description = meta.description or "Hermetic test ${testName}";
          platforms = meta.platforms or lib.platforms.linux;
        };
      }
      ''
        set -eu
        if ! ${probe}; then
          echo "hermetic: ${testName} aborted because the build can use the network." >&2
          exit 1
        fi
        mkdir -p "$out/nixos"
        cp -a "$testDrv"/. "$out/nixos"/
        echo "nixos test ${testName} passed" | tee "$out/log.txt"
        echo passed > "$out/result"
        ${writeJunit} ${lib.escapeShellArg testName} 0 "$out/log.txt" "$out/junit.xml"
      '';
}
