#!/usr/bin/env bash
# Build flake checks that are not already in a binary cache.
# Uses nix-fast-build --skip-cached so a warm CI run does not download
# (or rebuild) every check output when nothing changed.
set -euo pipefail

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$root"

kvm_mode=auto
flake_root=.
while [[ $# -gt 0 ]]; do
  case "$1" in
    --kvm)
      kvm_mode=$2
      shift 2
      ;;
    --flake)
      flake_root=$2
      shift 2
      ;;
    -h | --help)
      cat <<'EOF'
Usage: ci-checks.sh [--kvm auto|require|skip] [--flake PATH]

  --kvm auto     Skip NixOS VM checks when /dev/kvm is missing (default).
  --kvm require  Fail if /dev/kvm is missing; build every check.
  --kvm skip     Always skip NixOS VM checks (still evaluate the flake).
  --flake PATH   Flake directory to build (default: .).
EOF
      exit 0
      ;;
    *)
      echo "ci-checks: unexpected argument $1" >&2
      exit 1
      ;;
  esac
done

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) system=x86_64-linux ;;
  Linux-aarch64 | Linux-arm64) system=aarch64-linux ;;
  Darwin-x86_64) system=x86_64-darwin ;;
  Darwin-arm64) system=aarch64-darwin ;;
  *)
    echo "ci-checks: unsupported system $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

kvm_ok=0
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  kvm_ok=1
fi

skip_vm=0
case "$kvm_mode" in
  require)
    if [ "$kvm_ok" -ne 1 ]; then
      echo "ci-checks: /dev/kvm is required but not usable" >&2
      exit 1
    fi
    ;;
  skip)
    skip_vm=1
    ;;
  auto)
    if [ "$kvm_ok" -ne 1 ]; then
      skip_vm=1
      echo "ci-checks: no usable /dev/kvm; skipping NixOS VM checks."
    fi
    ;;
  *)
    echo "ci-checks: --kvm must be auto, require, or skip" >&2
    exit 1
    ;;
esac

cd "$flake_root"

# Always evaluate so skipped attrs still fail on eval errors.
nix flake check --no-build --accept-flake-config

select_args=()
if [ "$skip_vm" -eq 1 ]; then
  # Drop checks that expose passthru.nixosTest (NixOS / e2e guests).
  select_args+=(
    --select
    'cs: builtins.listToAttrs (map (n: { name = n; value = cs.${n}; }) (builtins.filter (n: !(cs.${n} ? nixosTest)) (builtins.attrNames cs)))'
  )
  echo "ci-checks: NixOS VM checks excluded from the build set."
fi

echo "ci-checks: nix-fast-build --skip-cached on .#checks.${system}"
# shellcheck disable=SC2086
nix run --accept-flake-config "nixpkgs#nix-fast-build" -- \
  --flake ".#checks.${system}" \
  --skip-cached \
  --no-link \
  --option accept-flake-config true \
  "${select_args[@]}"
