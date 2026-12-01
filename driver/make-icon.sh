#!/bin/sh
# Rebuilds the app icon: lens art -> Icon Composer bundle -> Assets.car + AppIcon.icns.
# macOS 26+ needs Assets.car (CFBundleIconName) or it puts the icon on a grey plate.
set -eu
cd "$(dirname "$0")"
swift make-icon.swift Host/AppIcon.icon/Assets/lens.png 1024
T=$(mktemp -d)
xcrun actool "$PWD/Host/AppIcon.icon" --compile "$T" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$T/partial.plist" >/dev/null
cp "$T/Assets.car" Host/Assets.car
cp "$T/AppIcon.icns" Host/AppIcon.icns
cp "$T/AppIcon.icns" Camera/AppIcon.icns
echo "icon rebuilt"
