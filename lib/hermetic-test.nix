{ pkgs
, name
, src ? null
, nativeBuildInputs ? [ ]
, buildInputs ? [ ]
, script
}:
let
  inherit (pkgs) lib stdenvNoCC;
  drvName = "hermetic-test-${lib.strings.sanitizeDerivationName name}";
  # Prepended to PATH so a test that shells out to a downloader fails with
  # a message that names the tool, before the sandbox reports a raw errno.
  # The sandbox still denies every other socket. This derivation is not
  # fixed-output, so Nix keeps the network namespace closed.
  preamble = ''
    hermetic_deny_network() {
      local dir="$TMPDIR/nix-hermetic-no-network"
      mkdir -p "$dir"
      local cmd
      for cmd in curl wget aria2c fetch ftp nc ncat netcat socat ssh scp rsync; do
        cat > "$dir/$cmd" <<'EOF'
    #!/bin/sh
    echo "nix-hermetic: $(basename "$0") tried to use the network." >&2
    echo "Hermetic tests run in the Nix sandbox with networking disabled." >&2
    echo "Vendor the input with a pinned fetcher, or drop the network call." >&2
    exit 77
    EOF
        chmod +x "$dir/$cmd"
      done
      export PATH="$dir''${PATH:+:}$PATH"
    }
    hermetic_deny_network
  '';
  body = ''
    set -euo pipefail
    ${preamble}
    ${script}
  '';
  common = {
    inherit nativeBuildInputs buildInputs;
    NIX_HERMETIC = "1";
    preferLocalBuild = true;
    allowSubstitutes = false;
  };
in
assert lib.assertMsg (script != "") "mkHermeticTest ${name}: script must not be empty";
if src == null then
  pkgs.runCommand drvName common ''
    ${body}
    mkdir -p "$out"
    echo ok > "$out/result"
  ''
else
  stdenvNoCC.mkDerivation (common // {
    name = drvName;
    inherit src;
    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      ${body}
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      echo ok > "$out/result"
      runHook postInstall
    '';
  })
