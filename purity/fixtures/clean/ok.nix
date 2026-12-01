{ lib }:
let
  # Hashed fetchers are reproducible. They must not be reported.
  tarball = builtins.fetchTarball {
    url = "https://example.com/pinned.tar.gz";
    sha256 = "0000000000000000000000000000000000000000000000000000";
  };
  archive = builtins.fetchurl {
    url = "https://example.com/file";
    hash = "sha256-0000000000000000000000000000000000000000000=";
  };
  source = builtins.fetchGit {
    url = "https://example.com/repo.git";
    rev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  };
in
{
  inherit lib tarball archive source;
}
