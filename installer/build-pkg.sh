#!/bin/sh
# Builds the macOS installer: dist/KiyoStudio-<version>.pkg (Apple silicon + Intel).
# Usage: sh installer/build-pkg.sh      (or: make pkg). Needs the Xcode command line tools only.
# The version comes from version.h. The installer shows TERMS.md and installs only after you click Agree.
# It installs:
#   /usr/local/bin/kiyoctl, /usr/local/bin/kiyo-sharp
#   /usr/local/share/kiyo-studio/  uninstall.sh, com.kiyoctl.watch.plist (optional login agent), TERMS.md
# Signing: if KIYO_PKG_SIGN names a "Developer ID Installer" identity in the keychain, the pkg is signed with
# it; otherwise it is unsigned (see README: right-click > Open, or Privacy & Security > Open Anyway).
set -eu
cd "$(dirname "$0")/.."
ID=io.github.kiyoctl.KiyoStudio
V=$(sed -n 's/^#define KIYO_VERSION "\([0-9]*\.[0-9]*\.[0-9]*\)"$/\1/p' version.h)
[ -n "$V" ] || { echo "cannot read KIYO_VERSION from version.h"; exit 1; }

make kiyoctl kiyo-sharp >/dev/null
[ "$(./kiyoctl --version)" = "$V" ] || { echo "kiyoctl --version is not $V"; exit 1; }

W=build-pkg; OUT=dist/KiyoStudio-$V.pkg
rm -rf "$W"; mkdir -p "$W/root/usr/local/bin" "$W/root/usr/local/share/kiyo-studio" "$W/res" dist
install -m 755 kiyoctl kiyo-sharp "$W/root/usr/local/bin/"
install -m 755 installer/uninstall.sh "$W/root/usr/local/share/kiyo-studio/uninstall.sh"
install -m 644 extras/com.kiyoctl.watch.plist TERMS.md "$W/root/usr/local/share/kiyo-studio/"
cp TERMS.md "$W/res/TERMS.txt"
# No Finder metadata or extended attributes (they become ._ files) in the payload.
find "$W/root" -name '.DS_Store' -delete
xattr -cr "$W/root"

pkgbuild --root "$W/root" --identifier "$ID" --version "$V" --install-location / \
    --ownership recommended --quiet "$W/component.pkg"

cat > "$W/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Kiyo Studio $V (kiyoctl)</title>
  <license file="TERMS.txt" mime-type="text/plain"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
  <domains enable_localSystem="true"/>
  <volume-check><allowed-os-versions><os-version min="10.15"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="$ID"/></choices-outline>
  <choice id="$ID" visible="false" title="Kiyo Studio"><pkg-ref id="$ID"/></choice>
  <pkg-ref id="$ID" version="$V" onConclusion="none">component.pkg</pkg-ref>
</installer-gui-script>
EOF

set -- --distribution "$W/distribution.xml" --resources "$W/res" --package-path "$W" --version "$V"
if [ -n "${KIYO_PKG_SIGN:-}" ]; then set -- "$@" --sign "$KIYO_PKG_SIGN"; fi
rm -f "$OUT"
productbuild "$@" --quiet "$OUT"
rm -rf "$W"
echo "built $OUT ($(stat -f %z "$OUT") bytes, version $V, $([ -n "${KIYO_PKG_SIGN:-}" ] && echo signed || echo unsigned))"
