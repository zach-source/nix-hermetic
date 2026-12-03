{ pkgs, lib }:
let
  catalogLib = import ./catalog.nix { inherit lib; };

  generate = pkgs.writers.writePython3Bin "hermetic-sbom-generate" {
    flakeIgnore = [
      "E501"
      "E203"
      "W503"
    ];
  } (builtins.readFile ./generate.py);

  schemaDir = ./schemas;

  # Distill flake.lock into a small JSON the generator can read.
  flakeLockFor =
    flakeLock:
    if flakeLock == null then
      pkgs.writeText "no-flake-lock.json" "{}"
    else if builtins.isPath flakeLock || builtins.isString flakeLock then
      flakeLock
    else
      pkgs.writeText "flake-lock.json" (builtins.toJSON flakeLock);

  mkSbom =
    {
      name,
      testDrv,
      # Exact filtered source the test saw. Optional when unavailable.
      filteredSrc ? null,
      # Packages that were on the test's build PATH (nativeBuildInputs).
      runtimeInputs ? [ ],
      # Extra roots for the runtime graph (e.g. NixOS guest system).
      extraRoots ? [ ],
      flakeLock ? null,
      # Emit SPDX beside CycloneDX.
      spdx ? true,
      meta ? { },
    }:
    let
      safe = lib.strings.sanitizeDerivationName name;
      # Catalog walks build-time derivation inputs (licenses, versions).
      catalogRoots = [ testDrv ] ++ runtimeInputs ++ extraRoots;
      # Graph roots must be realised store paths. Include inputs the test used
      # while running; runCommand outputs alone often reference nothing else.
      graphRoots =
        [ testDrv ]
        ++ lib.optional (filteredSrc != null) filteredSrc
        ++ runtimeInputs
        ++ extraRoots;
      catalogJson = pkgs.writeText "hermetic-sbom-${safe}-catalog.json" (
        catalogLib.catalogFor catalogRoots
      );
      lockFile = flakeLockFor flakeLock;
      sourceRoot =
        if filteredSrc != null then
          filteredSrc
        else
          pkgs.runCommand "hermetic-sbom-${safe}-empty-src" { } ''
            mkdir -p "$out"
          '';
    in
    pkgs.runCommand "hermetic-sbom-${safe}"
      {
        __structuredAttrs = true;
        # Closure of the test output, filtered source, and toolchain inputs.
        exportReferencesGraph.closure = graphRoots;
        nativeBuildInputs = [
          generate
          pkgs.jq
          pkgs.coreutils
        ];
        inherit catalogJson lockFile sourceRoot testDrv;
        passAsFile = [ ];
        meta = meta // {
          description = meta.description or "SBOM for hermetic test ${name}";
          platforms = meta.platforms or lib.platforms.linux;
        };
        passthru = {
          hermeticSbom = {
            testName = name;
            test = testDrv;
            formats = [
              "cyclonedx"
            ]
            ++ lib.optional spdx "spdx";
          };
        };
      }
      ''
        set -eu
        mkdir -p "$out"
        jq '[.closure[] | { path, narHash, narSize, references, closureSize }]' \
          "$NIX_ATTRS_JSON_FILE" > "$TMPDIR/closure.json"

        hermetic-sbom-generate \
          ${lib.escapeShellArg name} \
          "$TMPDIR/closure.json" \
          "$catalogJson" \
          "$sourceRoot" \
          "$lockFile" \
          "$testDrv" \
          "$out"

        ${lib.optionalString (!spdx) "rm -f \"$out/bom.spdx.json\""}

        # Quick structural sanity before schema check runs elsewhere.
        jq -e '.bomFormat == "CycloneDX" and .specVersion == "1.6"' "$out/bom.cdx.json" >/dev/null
        test -s "$out/summary.json"
      '';

  # Validate one SBOM directory (or a single .cdx.json) against vendored schemas.
  validateSbom =
    {
      name,
      sbom,
      spdx ? true,
    }:
    let
      safe = lib.strings.sanitizeDerivationName name;
    in
    pkgs.runCommand "hermetic-sbom-validate-${safe}"
      {
        nativeBuildInputs = [
          pkgs.check-jsonschema
          pkgs.jq
        ];
        inherit sbom;
      }
      ''
        set -eu
        cdx="$sbom"
        if [ -d "$sbom" ]; then
          cdx="$sbom/bom.cdx.json"
        fi
        test -f "$cdx"
        check-jsonschema \
          --schemafile ${schemaDir}/bom-1.6.schema.json \
          --base-uri file://${schemaDir}/bom-1.6.schema.json \
          "$cdx"
        ${lib.optionalString spdx ''
          if [ -f "$sbom/bom.spdx.json" ]; then
            check-jsonschema \
              --schemafile ${schemaDir}/spdx-2.3.schema.json \
              "$sbom/bom.spdx.json"
          fi
        ''}
        mkdir -p "$out"
        echo validated > "$out/result"
        jq '{test: .metadata.component.name, components: (.components|length)}' "$cdx" > "$out/summary.json"
      '';

  mkSbomAggregate =
    {
      name ? "hermetic-sboms",
      sboms, # attrs of name -> sbom derivation
    }:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.coreutils
        ];
        # Pass paths via a JSON map so we do not hit env size limits.
        sbomMap = pkgs.writeText "sbom-map.json" (
          builtins.toJSON (lib.mapAttrs (_: drv: "${drv}") sboms)
        );
        passthru = {
          inherit sboms;
        };
      }
      ''
        set -eu
        mkdir -p "$out/tests"
        jq -r 'to_entries[] | "\(.key)\t\(.value)"' "$sbomMap" | while IFS=$'\t' read -r name path; do
          mkdir -p "$out/tests/$name"
          cp -a "$path"/. "$out/tests/$name"/
        done
        jq -n \
          --argjson map "$(cat "$sbomMap")" \
          '{
            version: 1,
            tests: ($map | keys | sort),
            count: ($map | length)
          }' > "$out/index.json"

        # Combined CycloneDX: one bom with each test SBOM as a subcomponent reference list.
        # Keep it simple: concatenate component arrays under an aggregate metadata component.
        jq -n '
          {
            bomFormat: "CycloneDX",
            specVersion: "1.6",
            serialNumber: "urn:uuid:00000000-0000-4000-8000-00000000a991",
            version: 1,
            metadata: {
              component: {
                type: "application",
                name: "nix-hermetic-suite",
                "bom-ref": "suite",
                version: "aggregate"
              }
            },
            components: [],
            dependencies: []
          }
        ' > "$out/bom.cdx.json"

        for cdx in "$out"/tests/*/bom.cdx.json; do
          [ -f "$cdx" ] || continue
          jq -n --slurpfile agg "$out/bom.cdx.json" --slurpfile one "$cdx" '
            $agg[0] as $a | $one[0] as $o |
            $a * {
              components: ($a.components + [
                $o.metadata.component
              ] + $o.components),
              dependencies: ($a.dependencies + [
                {ref: "suite", dependsOn: [$o.metadata.component["bom-ref"]]}
              ] + $o.dependencies)
            }
          ' > "$TMPDIR/agg.json"
          mv "$TMPDIR/agg.json" "$out/bom.cdx.json"
        done
      '';
in
{
  inherit
    mkSbom
    validateSbom
    mkSbomAggregate
    generate
    schemaDir
    ;
  inherit (catalogLib) catalogFor;
}
