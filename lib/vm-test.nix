{ pkgs
, name
, nodes
, testScript
, defaults ? { }
, timeout ? 1800
, requireKvm ? false
}:
let
  inherit (pkgs) lib;
in
assert lib.assertMsg (nodes != { }) "mkVmTest ${name}: nodes must not be empty";
assert lib.assertMsg (testScript != "") "mkVmTest ${name}: testScript must not be empty";
pkgs.testers.runNixOSTest {
  inherit name nodes testScript;
  # KVM is used when /dev/kvm is in the sandbox (accel=kvm:tcg). Requiring the
  # kvm system feature would make `nix flake check` fail on machines that can
  # only emulate. Set requireKvm to refuse that fallback.
  requiredFeatures.kvm = requireKvm;
  qemu.forceAccel = requireKvm;
  globalTimeout = timeout;
  meta.timeout = timeout;
  defaults.imports = [
    ./vm-defaults.nix
    defaults
  ];
}
