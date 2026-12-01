{
  time = builtins.currentTime;
  flake = builtins.getFlake "github:NixOS/nixpkgs";
  path = builtins.nixPath;
  flag = "nix build --impure";
}
