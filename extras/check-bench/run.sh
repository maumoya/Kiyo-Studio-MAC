#!/bin/sh
# Builds check-bench (same analyzer file as the app's CHECK tab) and runs it. Args: camera seconds on|off [character]
set -e
D=$(cd "$(dirname "$0")" && pwd)
OUT="${TMPDIR:-/tmp}/check-bench"
swiftc -O -o "$OUT" "$D/main.swift" "$D/../../driver/Host/CheckSignals.swift" \
  -framework AVFoundation -framework Vision -framework Accelerate -framework CoreMediaIO
exec "$OUT" "$@"
