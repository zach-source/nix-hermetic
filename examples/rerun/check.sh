#!/bin/sh
set -eu
dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
grep -q needed-token "$dir/needed.txt"
echo rerun-ok
