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
  # A store path is content-addressed. It is not host state under /nix/var.
  store = "/nix/store/00000000000000000000000000000000-example";
in
{
  inherit lib tarball archive source store;
}
