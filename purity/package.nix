{ pkgs }:
pkgs.writers.writePython3Bin "nix-hermetic-lint" { flakeIgnore = [ "E203" "E501" ]; } (
  builtins.readFile ./lint.py
)
