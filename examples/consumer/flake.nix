{
  description = "Example consumer of nix-hermetic";

  inputs = {
    nix-hermetic.url = "path:../..";
    nixpkgs.follows = "nix-hermetic/nixpkgs";
    flake-parts.follows = "nix-hermetic/flake-parts";
  };

  outputs = inputs@{ flake-parts, nix-hermetic, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ nix-hermetic.flakeModules.default ];
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      hermetic.enable = true;
      perSystem = { pkgs, ... }: {
        hermetic.tests.hello = {
          nativeBuildInputs = [ pkgs.hello ];
          script = ''
            hello | grep -q "Hello, world"
          '';
        };
        hermetic.vmTests.boot = {
          nodes.machine = { pkgs, ... }: {
            environment.systemPackages = [ pkgs.hello ];
          };
          testScript = ''
            machine.wait_for_unit("multi-user.target")
            machine.succeed("hello | grep -q 'Hello, world'")
          '';
        };
      };
    };
}
