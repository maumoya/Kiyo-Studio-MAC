#!/bin/sh
# Build and sign Kiyo Driver. Usage: ./build.sh [output-folder]. Needs Xcode and an Apple Development certificate.
set -e
OUT="${1:-build}"
TEAM=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject | sed -E 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/')
[ ${#TEAM} -eq 10 ] || { echo "no Apple Development certificate found"; exit 1; }
xcodebuild -project KiyoDriver.xcodeproj -scheme KiyoDriver -configuration Release -derivedDataPath "$OUT" \
  DEVELOPMENT_TEAM="$TEAM" -allowProvisioningUpdates build
