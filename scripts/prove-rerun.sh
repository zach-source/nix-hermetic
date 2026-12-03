#!/usr/bin/env bash
# Edit a file the rerun-needed test does not list, and show the out path stays
# put. Then edit a file it does list, and show the out path moves.
set -euo pipefail

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$root"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) system=x86_64-linux ;;
  Linux-aarch64 | Linux-arm64) system=aarch64-linux ;;
  *)
    echo "prove-rerun: unsupported system $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

attr=".#checks.${system}.rerun-needed"
unrelated="examples/rerun/unrelated.txt"
needed="examples/rerun/needed.txt"
backup=$(mktemp -d)
cp "$unrelated" "$backup/unrelated.txt"
cp "$needed" "$backup/needed.txt"
restore() {
  cp "$backup/unrelated.txt" "$unrelated"
  cp "$backup/needed.txt" "$needed"
  rm -rf "$backup"
}
trap restore EXIT

# Nix prints nothing when every output is already in the store. A planned
# rebuild says "this derivation will be built" or "these N derivations will be built".
would_build() {
  local dry status
  set +e
  dry=$(nix build "$1" --dry-run 2>&1)
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    echo "prove-rerun: dry-run failed" >&2
    printf '%s\n' "$dry" >&2
    exit 1
  fi
  if printf '%s\n' "$dry" | grep -Eq 'will be built'; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

echo "prove-rerun: building $attr"
before=$(nix build "$attr" --print-build-logs --no-link --print-out-paths)

echo "prove-rerun: editing unrelated file $unrelated"
printf '\nunrelated-edit\n' >> "$unrelated"
unchanged=$(would_build "$attr")
after=$(nix build "$attr" --print-out-paths --no-link)
if [ "$unchanged" != 0 ] || [ "$before" != "$after" ]; then
  echo "prove-rerun: unrelated edit rebuilt the test" >&2
  echo "dry-run says rebuild=$unchanged" >&2
  echo "before $before" >&2
  echo "after  $after" >&2
  exit 1
fi
echo "prove-rerun: unrelated edit kept $after"

echo "prove-rerun: editing dependency $needed"
printf '\nneeded-edit\n' >> "$needed"
changed=$(would_build "$attr")
rebuilt=$(nix build "$attr" --print-build-logs --no-link --print-out-paths)
if [ "$changed" = 0 ] || [ "$rebuilt" = "$before" ]; then
  echo "prove-rerun: editing a declared dependency did not rebuild the test" >&2
  echo "dry-run says rebuild=$changed" >&2
  echo "before $before" >&2
  echo "after  $rebuilt" >&2
  exit 1
fi
echo "prove-rerun: dependency edit moved the output to $rebuilt"
echo "prove-rerun: passed"
