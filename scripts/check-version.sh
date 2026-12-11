#!/bin/sh
# Fails when a copy of the version drifts from version.h, the one source.
# Usage: sh scripts/check-version.sh [tag]   (with a tag such as v0.5.1, the tag must match too)
set -eu
cd "$(dirname "$0")/.."
V=$(sed -n 's/^#define KIYO_VERSION "\([0-9]*\.[0-9]*\.[0-9]*\)"$/\1/p' version.h)
B=$(sed -n 's/^#define KIYO_BUILD \([0-9]*\)$/\1/p' version.h)
[ -n "$V" ] && [ -n "$B" ] || { echo "version.h: cannot read KIYO_VERSION / KIYO_BUILD"; exit 1; }
bad=0
fail() { echo "version drift: $*"; bad=1; }
# Nobody may write the number back in by hand.
grep -q '^#define VERSION KIYO_VERSION$' kiyoctl.c || fail "kiyoctl.c must take VERSION from version.h"
if grep -nE '#define (KIYO_)?VERSION "' kiyoctl.c kiyo-sharp.m; then fail "a version string is hard-coded in C"; fi
if grep -nE '(MARKETING|CURRENT_PROJECT)_VERSION = [0-9]' driver/genproj.py; then fail "genproj.py has a hard-coded version"; fi
grep -q "^## $V\$" CHANGELOG.md || fail "CHANGELOG.md has no '## $V' heading"
if [ -x ./kiyoctl ]; then got=$(./kiyoctl --version); [ "$got" = "$V" ] || fail "kiyoctl --version says $got"; fi
if [ $# -ge 1 ]; then [ "$1" = "v$V" ] || fail "tag $1 is not v$V"; fi
[ "$bad" = 0 ] || exit 1
echo "version $V build $B: one source (version.h), no drift"
