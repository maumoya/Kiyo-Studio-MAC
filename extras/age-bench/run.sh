#!/bin/sh
# Builds age-bench with the app's own AgeModel.swift and AgeWeights.swift, then runs it. See main.swift for the steps.
set -e
D=$(cd "$(dirname "$0")" && pwd)
OUT="${TMPDIR:-/tmp}/age-bench"
swiftc -O -o "$OUT" "$D/main.swift" "$D/../../driver/Camera/AgeModel.swift" "$D/../../driver/Camera/AgeWeights.swift" \
  -framework Vision -framework CoreImage
exec "$OUT" "$@"
