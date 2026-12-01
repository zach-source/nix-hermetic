#!/usr/bin/env bash
# Developer entry point. `nix` stays on PATH; this script does not vendor it.
set -euo pipefail

PYTHON=@python@
LINT=@lint@
flake=.

usage() {
  cat <<'EOF'
Usage:
  hermetic run [--flake PATH] [--tag TAG] [TEST]
  hermetic list [--flake PATH] [--tag TAG]
  hermetic lint [--exclude REL] [PATH]

`run` builds one check, or every check that carries TAG (a tag and a group
are the same thing). `lint` is the purity linter.
EOF
}

system_of() {
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) printf '%s\n' x86_64-linux ;;
    Linux-aarch64 | Linux-arm64) printf '%s\n' aarch64-linux ;;
    Darwin-x86_64) printf '%s\n' x86_64-darwin ;;
    Darwin-arm64) printf '%s\n' aarch64-darwin ;;
    *)
      echo "hermetic: unsupported system $(uname -s)-$(uname -m)" >&2
      exit 1
      ;;
  esac
}

manifest_path() {
  nix build "$flake#hermetic-manifest" --print-out-paths --no-link
}

cmd_list() {
  local tag="" manifest
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --flake)
        flake=$2
        shift 2
        ;;
      --tag | --group)
        tag=$2
        shift 2
        ;;
      *)
        echo "hermetic: unexpected argument $1" >&2
        exit 1
        ;;
    esac
  done
  manifest=$(manifest_path)
  "$PYTHON" - "$manifest" "$tag" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
tag = sys.argv[2]
for name in sorted(data["tests"]):
    info = data["tests"][name]
    tags = info.get("tags") or []
    if tag and tag not in tags:
        continue
    print(f"{name}\t{info.get('type','')}\t{','.join(tags)}")
PY
}

cmd_run() {
  local tag="" name="" manifest system
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --flake)
        flake=$2
        shift 2
        ;;
      --tag | --group)
        tag=$2
        shift 2
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        if [[ -n "$name" ]]; then
          echo "hermetic: extra argument $1" >&2
          exit 1
        fi
        name=$1
        shift
        ;;
    esac
  done
  if [[ -z "$name" && -z "$tag" ]]; then
    echo "hermetic: pass a test name or --tag" >&2
    usage
    exit 1
  fi
  system=$(system_of)
  manifest=$(manifest_path)
  mapfile -t names < <("$PYTHON" - "$manifest" "$name" "$tag" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
name, tag = sys.argv[2], sys.argv[3]
tests = data["tests"]
if name:
    if name not in tests:
        known = ", ".join(sorted(tests)) or "(none)"
        sys.stderr.write(f"hermetic: unknown test '{name}'. known: {known}\n")
        sys.exit(1)
    print(name)
else:
    matched = [item for item, info in tests.items() if tag in (info.get("tags") or [])]
    if not matched:
        sys.stderr.write(f"hermetic: no tests tagged '{tag}'\n")
        sys.exit(1)
    for item in sorted(matched):
        print(item)
PY
)
  local args=()
  for item in "${names[@]}"; do
    args+=("$flake#checks.${system}.${item}")
  done
  nix build "${args[@]}" --print-build-logs --no-link --print-out-paths
}

case "${1:-}" in
  run)
    shift
    cmd_run "$@"
    ;;
  list)
    shift
    cmd_list "$@"
    ;;
  lint)
    shift
    exec "$LINT" "$@"
    ;;
  -h | --help | help | "")
    usage
    ;;
  *)
    echo "hermetic: unknown command $1" >&2
    usage
    exit 1
    ;;
esac
