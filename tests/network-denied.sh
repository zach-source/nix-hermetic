set +e
curl https://example.com >"$TMPDIR/curl.out" 2>"$TMPDIR/curl.err"
status=$?
set -e

if [ "$status" -eq 0 ]; then
  echo "curl reached the network" >&2
  exit 1
fi

if ! grep -q "nix-hermetic" "$TMPDIR/curl.err"; then
  echo "curl failed without the hermetic explanation:" >&2
  cat "$TMPDIR/curl.err" >&2
  exit 1
fi

python3 - <<'PY'
import socket
import sys

sock = socket.socket()
sock.settimeout(3)
try:
    sock.connect(("1.1.1.1", 80))
except OSError as exc:
    print(f"nix-hermetic: direct connect blocked ({exc})")
    sys.exit(0)
sys.exit("nix-hermetic: direct connect succeeded; sandbox network is open")
PY
