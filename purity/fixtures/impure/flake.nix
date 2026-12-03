{
  description = "Intentionally unlocked input. There is no flake.lock next to this file.";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs";

  outputs = { self, nixpkgs }: { };
}
