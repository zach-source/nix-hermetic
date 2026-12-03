#!/usr/bin/env bash
# Download the Mic92/hestia release binary for this runner and verify its
# SHA-256 against the digests published with tag v3.1.0
# (commit dfed9ced335d28978ba74e513939a10db1f71025).
#
# The GitHub Action at that same commit can also download+attest the binary,
# but release assets are mutable; pinning the digest here keeps CI hermetic
# even if the action input `version` is not used.
set -euo pipefail

# Peeled annotated-tag target of refs/tags/v3.1.0.
HESTIA_COMMIT=dfed9ced335d28978ba74e513939a10db1f71025
HESTIA_TAG=v3.1.0

out_dir=${1:-.hestia}
mkdir -p "$out_dir"
dest=$out_dir/hestia

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    asset=hestia-x86_64-linux
    expect=43f4f3b2096c69a2533bf0abe6fe12914f744bba747c1b56fc0f2754bb803f66
    ;;
  Linux-aarch64 | Linux-arm64)
    asset=hestia-aarch64-linux
    expect=ee02ea56e589bce2bd41928b7c2072479a7e43cd7b5cd2062952b70f22a6cb90
    ;;
  *)
    echo "fetch-hestia: no pinned binary for $(uname -s)-$(uname -m)" >&2
    echo "build from source: nix build github:Mic92/hestia/${HESTIA_COMMIT}#default" >&2
    exit 1
    ;;
esac

url="https://github.com/Mic92/hestia/releases/download/${HESTIA_TAG}/${asset}"
echo "fetch-hestia: downloading ${url}"
echo "fetch-hestia: expect sha256:${expect} (tag ${HESTIA_TAG}, commit ${HESTIA_COMMIT})"
curl -fsSL -o "$dest" "$url"
got=$(sha256sum "$dest" | awk '{print $1}')
if [ "$got" != "$expect" ]; then
  echo "fetch-hestia: sha256 mismatch for ${asset}" >&2
  echo "  expected ${expect}" >&2
  echo "  got      ${got}" >&2
  rm -f "$dest"
  exit 1
fi
chmod 755 "$dest"
echo "fetch-hestia: ok -> ${dest}"
