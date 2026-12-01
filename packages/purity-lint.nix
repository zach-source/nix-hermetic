{ stdenvNoCC, python3 }:

stdenvNoCC.mkDerivation {
  pname = "purity-lint";
  version = "0.1.0";
  src = ./purity_lint.py;
  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 "$src" "$out/bin/purity-lint"
    sed -i "1s|.*|#!${python3}/bin/python3|" "$out/bin/purity-lint"
    runHook postInstall
  '';

  meta = {
    description = "Lint Nix flakes for unpinned inputs and other impurities";
    mainProgram = "purity-lint";
  };
}
