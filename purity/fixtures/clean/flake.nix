{
  description = "Locked example input. The companion flake.lock pins rev and narHash.";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }: { };
}
