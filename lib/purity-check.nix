{ pkgs
, roots
, exclude ? [ ]
, name ? "purity"
, purityLint ? pkgs.callPackage ../packages/purity-lint.nix { }
}:
let
  inherit (pkgs) lib;
  excludeFlags = lib.concatMapStringsSep " " (prefix: "--exclude ${lib.escapeShellArg prefix}") exclude;
  rootArgs = lib.concatMapStringsSep " " (root: lib.escapeShellArg "${root}") roots;
in
assert lib.assertMsg (roots != [ ]) "mkPurityCheck ${name}: roots must not be empty";
pkgs.runCommand "hermetic-purity-${lib.strings.sanitizeDerivationName name}"
  {
    nativeBuildInputs = [ purityLint ];
    preferLocalBuild = true;
    allowSubstitutes = false;
  }
  ''
    purity-lint ${excludeFlags} ${rootArgs}
    mkdir -p "$out"
    echo ok > "$out/result"
  ''
