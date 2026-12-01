{ system, pkgs }:
let
  # A branch name in a string is not an unlocked input.
  channelName = "nixos-unstable";
in
{
  inherit system channelName;

  website = "https://example.com/home/index";
  docs = "https://example.com/etc/passwd";
  users = "see/Users/docs";
  varnish = "/nix/varnish";

  motd = {
    environment.etc."motd".text = "hello";
  };

  file = builtins.fetchurl {
    url = "https://example.com/file";
    sha256 = "0000000000000000000000000000000000000000000000000000";
  };

  hashed = builtins.fetchTarball {
    url = "https://example.com/src.tar.gz";
    hash = "sha256-0000000000000000000000000000000000000000000=";
  };

  git = builtins.fetchGit {
    url = "https://example.com/repo.git";
    rev = "0123456789abcdef0123456789abcdef01234567";
  };

  parenthesized = builtins.fetchurl (
    {
      url = "https://example.com/other";
      narHash = "sha256-0000000000000000000000000000000000000000000=";
    }
  );

  compared = pkgs.lib.assertMsg (1 < 2) "ordering is not a channel lookup";
}
