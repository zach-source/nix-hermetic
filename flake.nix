{
  description = "Hermetic Nix tests and validation";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, flake-parts }:
    let
      hermetic = import ./lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      each = nixpkgs.lib.genAttrs systems;
      exampleOutputs =
        let
          # Call the example flake the way Nix would, so flake-parts can read
          # self.inputs.nixpkgs. A path input would lock the parent directory
          # and change every time this repo changes, so the root flake imports
          # the example instead of taking it as an input.
          nix-hermetic = {
            lib = hermetic;
            flakeModule = ./modules/flake-module.nix;
            flakeModules.default = ./modules/flake-module.nix;
          };
          exampleSelf = {
            outPath = ./examples/consumer;
            inputs = {
              inherit nixpkgs flake-parts nix-hermetic;
            };
          };
        in
        (import ./examples/consumer/flake.nix).outputs {
          self = exampleSelf;
          inherit nixpkgs flake-parts nix-hermetic;
        };
    in
    {
      lib = hermetic;
      flakeModule = ./modules/flake-module.nix;
      flakeModules.default = ./modules/flake-module.nix;

      packages = each (system:
        let
          pkgs = import nixpkgs { inherit system; };
          purity-lint = pkgs.callPackage ./packages/purity-lint.nix { };
        in
        {
          inherit purity-lint;
          default = purity-lint;
        }
      );

      apps = each (system: {
        purity-lint = {
          type = "app";
          program = "${self.packages.${system}.purity-lint}/bin/purity-lint";
          meta.description = "Lint Nix flakes for unpinned inputs and other impurities";
        };
      });

      checks = each (system:
        let
          pkgs = import nixpkgs { inherit system; };
          generated = hermetic.mkHermetic {
            inherit pkgs;
            roots = [ ./. ];
            exclude = [ "fixtures/impure" ];
            tests = {
              plain-api = {
                script = ''
                  test "''${NIX_HERMETIC:-}" = "1"
                  echo plain-api
                '';
              };
              network-denied = {
                nativeBuildInputs = [ pkgs.python3 ];
                script = builtins.readFile ./tests/network-denied.sh;
              };
              purity-lint = {
                src = ./fixtures;
                nativeBuildInputs = [ self.packages.${system}.purity-lint ];
                script = builtins.readFile ./tests/purity-lint.sh;
              };
            };
          };
          exampleChecks = nixpkgs.lib.mapAttrs' (
            name: value:
            nixpkgs.lib.nameValuePair "example-${name}" value
          ) (exampleOutputs.checks.${system} or { });
        in
        generated.checks // exampleChecks
      );
    };
}
