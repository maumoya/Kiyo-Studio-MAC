#!/bin/sh
# Rebuilds the app icon: lens art -> Icon Composer bundle -> Assets.car, plus a per-size AppIcon.icns.
# macOS 26+ needs Assets.car (CFBundleIconName) or it puts the icon on a grey plate.
# The .icns is drawn at each size (16..1024) so small sizes get a bolder green ring (Finder, macOS 14-15).
set -eu
cd "$(dirname "$0")"
swift make-icon.swift Host/AppIcon.icon/Assets/lens.png 1024
T=$(mktemp -d)
xcrun actool "$PWD/Host/AppIcon.icon" --compile "$T" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$T/partial.plist" >/dev/null
cp "$T/Assets.car" Host/Assets.car
S="$T/AppIcon.iconset"; mkdir "$S"
for n in 16 32 128 256 512; do
  swift make-icon.swift "$S/icon_${n}x${n}.png" "$n" >/dev/null
  swift make-icon.swift "$S/icon_${n}x${n}@2x.png" "$((n * 2))" >/dev/null
done
iconutil -c icns "$S" -o Host/AppIcon.icns
cp Host/AppIcon.icns Camera/AppIcon.icns
echo "icon rebuilt"
