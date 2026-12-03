{
  description = "Example consumer of nix-hermetic. From this directory: nix flake check";

  inputs.nix-hermetic.url = "path:..";
  inputs.nixpkgs.follows = "nix-hermetic/nixpkgs";
  inputs.flake-parts.follows = "nix-hermetic/flake-parts";

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        inputs.nix-hermetic.flakeModule
        ./module.nix
      ];
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
    };
}
