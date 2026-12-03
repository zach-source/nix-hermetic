{
  description = "Hermetic Nix tests: sandboxed derivations, VM tests, and a purity linter";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        ./flake-module.nix
        ./module.nix
        ./examples/module.nix
      ];
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
    }
    // {
      flakeModule = ./flake-module.nix;
      lib.mkHermetic = { pkgs }: import ./lib { inherit pkgs; };
    };
}
