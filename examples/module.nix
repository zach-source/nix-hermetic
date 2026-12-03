# Same module the root flake imports and the examples/ consumer flake imports.
{ ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # Proves the declared file list, not the directory, is what enters the hash.
      rerunSource = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./rerun/needed.txt
          ./rerun/check.sh
        ];
      };
    in
    {
      hermetic.src = ./.;
      # Default for the examples/ consumer flake. The repo root overrides this
      # with its own flake.lock via module.nix.
      hermetic.sbom.flakeLock = lib.mkDefault ./flake.lock;
      hermetic.tests = {
        script-hello = {
          type = "script";
          files = [ "script/hello.sh" ];
          command = "bash script/hello.sh";
        };

        pytest-math = {
          type = "pytest";
          files = [
            "python/mathlib.py"
            "python/test_math.py"
          ];
          directory = "python";
        };

        node-math = {
          type = "node";
          files = [
            "node/math.mjs"
            "node/math.test.mjs"
          ];
          testArgs = "node/math.test.mjs";
        };

        go-add = {
          type = "go";
          files = [
            "go/go.mod"
            "go/add.go"
            "go/add_test.go"
          ];
          directory = "go";
        };

        rust-add = {
          type = "rust";
          files = [
            "rust/Cargo.toml"
            "rust/Cargo.lock"
            "rust/src/lib.rs"
          ];
          directory = "rust";
        };

        integration-http = {
          type = "integration";
          files = [
            "integration/index.html"
            "integration/test.sh"
          ];
          services = [
            {
              name = "web";
              command = "${pkgs.python3}/bin/python3 -m http.server 8765 --bind 127.0.0.1 --directory integration";
              ready = "${pkgs.curl}/bin/curl -sf -o /dev/null http://127.0.0.1:8765/index.html";
            }
          ];
          command = "bash integration/test.sh";
        };

        playwright-title = {
          type = "playwright";
          files = [
            "playwright/index.html"
            "playwright/test.mjs"
          ];
          command = "node playwright/test.mjs";
        };

        e2e-nginx = {
          type = "nixos";
          nodes.machine =
            { pkgs, ... }:
            {
              services.nginx = {
                enable = true;
                virtualHosts.localhost = {
                  default = true;
                  locations."/".return = "200 'nixos-ok'";
                };
              };
              networking.firewall.enable = false;
              environment.systemPackages = [ pkgs.curl ];
            };
          testScript = ''
            machine.wait_for_unit("nginx.service")
            machine.wait_for_open_port(80)
            machine.succeed("curl --fail http://127.0.0.1/ | grep nixos-ok")
          '';
        };

        rerun-needed = {
          type = "script";
          tags = [ "rerun" ];
          files = [
            "rerun/needed.txt"
            "rerun/check.sh"
          ];
          command = "bash rerun/check.sh";
        };
      };

      checks.rerun-fileset-proof = pkgs.runCommand "rerun-fileset-proof" { } ''
        test -f ${rerunSource}/rerun/needed.txt
        test -f ${rerunSource}/rerun/check.sh
        if [ -e ${rerunSource}/rerun/unrelated.txt ]; then
          echo "unrelated.txt leaked into the filtered source" >&2
          exit 1
        fi
        mkdir -p "$out"
        echo ok > "$out/result"
      '';
    };
}
