{
  plainUrl = builtins.fetchurl "https://example.com/a";

  tarball = builtins.fetchTarball {
    url = "https://example.com/b.tar.gz";
  };

  git = builtins.fetchGit {
    url = "https://example.com/c.git";
  };

  bareTarball = fetchTarball "https://example.com/d.tar.gz";

  symbolicRev = fetchGit {
    url = "https://example.com/e.git";
    rev = "main";
  };

  tree = builtins.fetchTree {
    type = "github";
    owner = "NixOS";
    repo = "nixpkgs";
  };
}
