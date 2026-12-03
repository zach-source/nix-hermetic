import socket
import sys

# A successful TCP connect means this build can reach the network.
# The Nix sandbox should make that fail; if it does not, the test is not hermetic.


def can_connect(host, port):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(1.5)
    try:
        sock.connect((host, port))
        return True
    except OSError:
        return False
    finally:
        sock.close()


if can_connect("1.1.1.1", 443) or can_connect("8.8.8.8", 53):
    sys.stderr.write(
        "hermetic: network access is available (connected to a public IP).\n"
        "hermetic: refusing to run. Set `sandbox = true` so builds have no network.\n"
    )
    sys.exit(1)
