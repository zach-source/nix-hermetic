set +e
purity-lint impure >"$TMPDIR/impure.txt" 2>&1
status=$?
set -e

if [ "$status" -eq 0 ]; then
  echo "impure fixtures should have failed" >&2
  cat "$TMPDIR/impure.txt" >&2
  exit 1
fi

report=$(cat "$TMPDIR/impure.txt")

require() {
  if ! printf '%s\n' "$report" | grep -q -F "$1"; then
    echo "missing expected text: $1" >&2
    printf '%s\n' "$report" >&2
    exit 1
  fi
}

require "unlocked-input"
require "unpinned-input"
require "fetch-unpinned"
require "current-system"
require "get-env"
require "impure-builtin"
require "host-path"
require "channel-lookup"
require "fix:"
require "unlocked/flake.nix"
require "unpinned/flake.lock"
require "fetches.nix"
require "current-system.nix"
require "get-env.nix"
require "impure-builtin.nix"
require "host-paths.nix"
require "channel.nix"
require "/home"
require "/Users"
require "/etc"
require "/nix/var"
require "fetchurl"
require "fetchTarball"
require "fetchGit"

fetch_count=$(printf '%s\n' "$report" | grep -c "fetch-unpinned" || true)
if [ "$fetch_count" -lt 6 ]; then
  echo "expected at least 6 fetch-unpinned findings, got $fetch_count" >&2
  printf '%s\n' "$report" >&2
  exit 1
fi

if ! printf '%s\n' "$report" | grep -q -E '^[A-Za-z0-9_./-]+:[0-9]+: '; then
  echo "findings are not file:line" >&2
  exit 1
fi

purity-lint pure
