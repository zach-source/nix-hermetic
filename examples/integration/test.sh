#!/bin/sh
set -eu
curl -sf http://127.0.0.1:8765/index.html | grep -q hermetic-integration
echo integration-ok
