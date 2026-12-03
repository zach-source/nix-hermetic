# Packages and repo checks that are not consumer tests: the CLI, the purity
# linter, and the fixture that proves the linter flags each impurity.
{ lib, ... }:
{
  perSystem =
    { pkgs, config, ... }:
    let
      lint = import ./purity/package.nix { inherit pkgs; };
      hermetic = pkgs.runCommand "nix-hermetic"
        {
          nativeBuildInputs = [ pkgs.bash ];
          meta.mainProgram = "hermetic";
          meta.description = "Run nix-hermetic tests and the purity linter";
        }
        ''
          mkdir -p "$out/bin"
          sed \
            -e 's#@python@#${pkgs.python3}/bin/python3#g' \
            -e 's#@lint@#${lint}/bin/nix-hermetic-lint#g' \
            ${./bin/hermetic.sh} > "$out/bin/hermetic"
          # The sandbox has no /usr/bin/env. Pin the shebang to Nix bash.
          sed -i "1s|.*|#!${pkgs.bash}/bin/bash|" "$out/bin/hermetic"
          chmod 755 "$out/bin/hermetic"
          ln -s ${lint}/bin/nix-hermetic-lint "$out/bin/nix-hermetic-lint"
        '';

      nixFiles = lib.fileset.fileFilter (file: file.hasExt "nix" || file.name == "flake.lock") ./.;
      lintSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.difference nixFiles ./purity/fixtures/impure;
      };
      needles = pkgs.writeText "hermetic-lint-needles.txt" (builtins.readFile ./purity/expected-needles.txt);
    in
    {
      # Root flake.lock so SBOM flake-input pins match this repo (not examples/).
      hermetic.sbom.flakeLock = ./flake.lock;

      packages.purity-lint = lint;
      packages.hermetic = hermetic;
      packages.default = hermetic;

      apps.default = {
        type = "app";
        program = "${hermetic}/bin/hermetic";
        meta.description = "Run nix-hermetic tests and the purity linter";
      };
      apps.lint = {
        type = "app";
        program = "${lint}/bin/nix-hermetic-lint";
        meta.description = "Flag impure Nix expressions";
      };

      devShells.default = pkgs.mkShell {
        packages = [
          hermetic
          lint
        ];
      };

      checks.purity-self = pkgs.runCommand "purity-self"
        {
          nativeBuildInputs = [ lint ];
        }
        ''
          nix-hermetic-lint ${lintSrc}
          mkdir -p "$out"
          echo passed > "$out/result"
        '';

      checks.purity-fixtures = pkgs.runCommand "purity-fixtures"
        {
          nativeBuildInputs = [ lint ];
        }
        ''
          set -eu
          nix-hermetic-lint ${./purity/fixtures/clean}
          set +e
          report=$(nix-hermetic-lint ${./purity/fixtures/impure} 2>&1)
          rc=$?
          set -e
          if [ "$rc" -eq 0 ]; then
            echo "impure fixture was accepted" >&2
            exit 1
          fi
          printf '%s\n' "$report"
          while IFS= read -r needle; do
            [ -z "$needle" ] && continue
            if ! printf '%s\n' "$report" | grep -F -q -- "$needle"; then
              echo "linter report is missing: $needle" >&2
              exit 1
            fi
          done < ${needles}
          mkdir -p "$out"
          printf '%s\n' "$report" > "$out/report.txt"
        '';

      checks.cli-lint = pkgs.runCommand "cli-lint"
        {
          nativeBuildInputs = [ hermetic ];
        }
        ''
          hermetic lint ${./purity/fixtures/clean}
          mkdir -p "$out"
          echo passed > "$out/result"
        '';
    };
}
