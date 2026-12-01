#!/bin/sh
# 0.4 Guard G6: camera frames never get a way onto the network. Fails if any target's entitlements ask for
# network access, or if the camera code (or code it shares) uses a networking API. Run from the repo root;
# CI runs it on every pull request. `sh check-no-network.sh <dir>` checks another tree (used by its own test).
set -u
root="${1:-.}"
fail=0
for f in "$root"/driver/*/*.entitlements; do
    if grep -q 'com\.apple\.security\.network' "$f"; then
        echo "FAIL: network entitlement in $f"; fail=1
    fi
done
pat='^[[:space:]]*import[[:space:]]+(Network|NetworkExtension|MultipeerConnectivity)([[:space:]]|$)'
pat="$pat|URLSession|NSURLConnection|NWConnection|NWListener|NWPathMonitor|CFSocket|CFStream|WebSocket|getaddrinfo|[^a-zA-Z_]socket\\("
if grep -nE "$pat" "$root"/driver/Camera/*.swift "$root"/driver/Shared/*.swift; then
    echo "FAIL: networking API in the camera code (lines above)"; fail=1
fi
[ "$fail" = 0 ] && echo "no network in the camera: ok"
exit "$fail"
