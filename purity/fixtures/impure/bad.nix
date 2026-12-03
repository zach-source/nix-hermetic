let
  channel = import <nixpkgs> { system = builtins.currentSystem; };
  fromEnv = builtins.getEnv "HOME";
  floatingTarball = builtins.fetchTarball "https://github.com/NixOS/nixpkgs/archive/master.tar.gz";
  floatingGit = builtins.fetchGit "https://github.com/NixOS/nixpkgs.git";
  missingHash = builtins.fetchurl {
    url = "https://example.com/unhashed";
  };
  home = "/home/user/project";
  users = "/Users/user/project";
  etc = "/etc/passwd";
  nixVar = "/nix/var/nix/db";
  now = builtins.currentTime;
  unlockedFlake = builtins.getFlake "github:NixOS/nixpkgs";
  nixPath = builtins.nixPath;
  impureFlag = "nix flake check --impure";
in
{
  inherit
    channel
    fromEnv
    floatingTarball
    floatingGit
    missingHash
    home
    users
    etc
    nixVar
    now
    unlockedFlake
    nixPath
    impureFlag
    ;
}
