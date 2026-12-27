#!/bin/sh
# Hardened release of Kiyo Studio (0.4 C1, C3, C4, C5). Usage: ./release.sh <version> [build-number]
#   Developer ID path (a real release): needs, in your login keychain,
#     - a "Developer ID Application" certificate, and
#     - a notarytool profile: xcrun notarytool store-credentials <name>   (you type the password, not a script)
#     and, installed in Xcode, a "Developer ID" provisioning profile for io.github.kiyoctl.KiyoDriver (it allows the
#     camera system extension), named "Kiyo Studio Developer ID" or as set in KIYO_PROFILE.
#   then: KIYO_NOTARY_PROFILE=<name> ./release.sh 0.4.0 17
#   Without that certificate the script stops before building. KIYO_DRY_RUN=1 builds the same way with the
#   Apple Development certificate, skips notarization and marks everything NOT FOR RELEASE.
# Output in dist/: KiyoStudio-<version>.zip and SHA256SUMS (the zip plus every file in the app).
# The archive with the debug symbols (dSYM) stays in build-release/ and is never published.
set -eu
cd "$(dirname "$0")"
V="${1:?usage: ./release.sh <version> [build-number]}"; B="${2:-1}"
OUT=build-release; DIST=../dist; APPNAME=KiyoDriver.app
DRY="${KIYO_DRY_RUN:-0}"; PROFILE="${KIYO_PROFILE:-Kiyo Studio Developer ID}"

team_of() { security find-certificate -c "$1" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null |
            sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p'; }
if security find-identity -v -p codesigning | grep -q '"Developer ID Application'; then
    KIND="Developer ID Application"
elif [ "$DRY" = 1 ]; then
    KIND="Apple Development"; echo "DRY RUN: no Developer ID certificate, building with Apple Development. NOT FOR RELEASE."
else
    echo "No Developer ID Application certificate in the keychain. A release needs one (Apple Developer account >"
    echo "Certificates > Developer ID Application). To try the build without it: KIYO_DRY_RUN=1 ./release.sh $V $B"
    exit 3
fi
if [ "$DRY" != 1 ] && [ -z "${KIYO_NOTARY_PROFILE:-}" ]; then
    echo "Set KIYO_NOTARY_PROFILE to your notarytool keychain profile (xcrun notarytool store-credentials)."; exit 3
fi
TEAM=$(team_of "$KIND"); [ ${#TEAM} -eq 10 ] || { echo "cannot read the Team ID of $KIND"; exit 1; }
# Only the SHA-256 of the Team ID goes into the app (SelfCheck compares against it). The ID is not in the source.
HASH=$(printf %s "$TEAM" | shasum -a 256 | cut -c1-64)

rm -rf "$OUT" "$DIST"; mkdir -p "$OUT" "$DIST"
python3 genproj.py
# C4: strip local symbols and dead code from the shipped binaries, keep the dSYM in the archive.
# C5: KIYO_RELEASE turns on the light anti-debug in SelfCheck.swift. Hardened runtime is on in genproj.py.
xcodebuild -project KiyoDriver.xcodeproj -scheme KiyoDriver -configuration Release \
    -archivePath "$OUT/Kiyo.xcarchive" -derivedDataPath "$OUT/dd" -allowProvisioningUpdates archive \
    DEVELOPMENT_TEAM="$TEAM" MARKETING_VERSION="$V" CURRENT_PROJECT_VERSION="$B" KIYO_TEAM_HASH="$HASH" \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=non-global COPY_PHASE_STRIP=YES \
    DEAD_CODE_STRIPPING=YES DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=KIYO_RELEASE >"$OUT/build.log" 2>&1 ||
    { tail -30 "$OUT/build.log"; exit 1; }

if [ "$KIND" = "Developer ID Application" ]; then
    cat > "$OUT/export.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>developer-id</string>
<key>signingStyle</key><string>manual</string><key>teamID</key><string>$TEAM</string>
<key>signingCertificate</key><string>Developer ID Application</string>
<key>provisioningProfiles</key><dict><key>io.github.kiyoctl.KiyoDriver</key><string>$PROFILE</string></dict></dict></plist>
EOF
    xcodebuild -exportArchive -archivePath "$OUT/Kiyo.xcarchive" -exportPath "$OUT/export" \
        -exportOptionsPlist "$OUT/export.plist" >>"$OUT/build.log" 2>&1 ||
        { tail -30 "$OUT/build.log"; exit 1; }
    APP="$OUT/export/$APPNAME"
else
    APP="$OUT/Kiyo.xcarchive/Products/Applications/$APPNAME"
fi

# Checks before anything leaves this Mac.
EXT="$APP/Contents/Library/SystemExtensions/io.github.kiyoctl.KiyoDriver.Camera.systemextension"
for c in "$APP" "$EXT"; do
    codesign --verify --strict --deep "$c"
    codesign -dv "$c" 2>&1 | grep -q 'flags=.*runtime' || { echo "hardened runtime is off: $c"; exit 1; }
    if codesign -d --entitlements - --xml "$c" 2>/dev/null | grep -q get-task-allow; then
        [ "$DRY" = 1 ] || { echo "get-task-allow is on: $c"; exit 1; }
        echo "note: get-task-allow is on (Apple Development build), a debugger can attach"
    fi
done
for bin in "$APP/Contents/MacOS/KiyoDriver" "$EXT/Contents/MacOS/"*; do
    n=$(nm -a "$bin" 2>/dev/null | grep -c ' N ' || true)
    [ "$n" -eq 0 ] || { echo "debug symbols left in $bin ($n)"; exit 1; }
done
[ -d "$OUT/Kiyo.xcarchive/dSYMs" ] && echo "dSYMs kept privately in $OUT/Kiyo.xcarchive/dSYMs"

ZIP="$DIST/KiyoStudio-$V.zip"
if [ "$KIND" = "Developer ID Application" ]; then
    ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
    xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$KIYO_NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    spctl --assess --type execute -vv "$APP"
else
    ZIP="$DIST/KiyoStudio-$V-NOT-FOR-RELEASE.zip"
fi
ditto -c -k --keepParent "$APP" "$ZIP"

# C3: hashes of the zip and of every file in the app. The release workflow recomputes the same list from the
# uploaded zip and signs it (Sigstore, SLSA provenance); `kiyoctl verify SHA256SUMS` checks an installed app.
(cd "$(dirname "$APP")" && find "$APPNAME" -type f ! -name '._*' | LC_ALL=C sort |
    while IFS= read -r f; do shasum -a 256 "$f"; done) > "$DIST/SHA256SUMS"
(cd "$DIST" && shasum -a 256 "$(basename "$ZIP")") >> "$DIST/SHA256SUMS"
echo "done: $ZIP ($(grep -c . "$DIST/SHA256SUMS") hashes in $DIST/SHA256SUMS)"
[ "$DRY" = 1 ] && echo "DRY RUN: not signed with Developer ID, not notarized. Do not publish."
exit 0
