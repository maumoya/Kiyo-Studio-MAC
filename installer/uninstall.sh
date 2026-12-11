#!/bin/sh
# Removes what the Kiyo Studio installer (KiyoStudio-<version>.pkg) put on this Mac.
#   sudo sh /usr/local/share/kiyo-studio/uninstall.sh     remove the programs
#   sh /usr/local/share/kiyo-studio/uninstall.sh --data   (as yourself, no sudo) also remove your settings
# It removes only the files the package receipt lists, then forgets the receipt. Your camera is not touched.
set -eu
PKG=io.github.kiyoctl.KiyoStudio
say() { printf '%s\n' "$*"; }

if [ "${1:-}" = "--data" ]; then
    for f in .kiyoctl .kiyoctl-guard.log .kiyoctl.d .kiyoctl-screen; do
        rm -rf "${HOME:?}/$f"
    done
    say "kiyoctl settings, per-app settings, screen focus memory and guard log removed."
    exit 0
fi

if ! pkgutil --pkg-info "$PKG" >/dev/null 2>&1; then
    say "Kiyo Studio is not installed by the package (no receipt $PKG)."; exit 0
fi
[ "$(id -u)" = 0 ] || { say "Run with sudo: sudo sh $0"; exit 1; }

# A watch agent set up from the shipped plist would keep starting kiyoctl: stop and remove it first.
for u in /Users/*; do
    a="$u/Library/LaunchAgents/com.kiyoctl.watch.plist"
    [ -f "$a" ] || continue
    launchctl bootout "gui/$(stat -f %u "$u")" "$a" 2>/dev/null || true
    rm -f "$a"; say "removed $a"
done

loc=$(pkgutil --pkg-info "$PKG" | sed -n 's/^location: //p')
dir="/${loc#/}"; dir="${dir%/}"
# Files first, then folders deepest first. A folder goes only once empty, so shared ones (/usr/local/bin) stay.
pkgutil --only-files --files "$PKG" | while IFS= read -r f; do
    rm -f "$dir/$f" && say "removed $dir/$f"
done
pkgutil --only-dirs --files "$PKG" | sort -r | while IFS= read -r d; do
    rmdir "$dir/$d" 2>/dev/null || true
done
pkgutil --forget "$PKG" >/dev/null
say "Kiyo Studio removed. Your settings stay in your home folder; to remove them (no sudo):"
say "  rm -rf ~/.kiyoctl ~/.kiyoctl-guard.log ~/.kiyoctl.d ~/.kiyoctl-screen"
