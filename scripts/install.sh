#!/bin/sh
# Install or update kiyoctl from the newest GitHub release, checked before anything is built.
#   sh install.sh            install, or update when a newer release is out
#   sh install.sh --check    only say whether an update is out
#   KIYO_VERSION=v0.4.0 sh install.sh   pin a release;  PREFIX=~/.local sh install.sh   other folder
#   FORCE=1 reinstalls the same version;  ACCEPT_TERMS=1 accepts TERMS.md without asking
# What it checks: `gh attestation verify` checks the release's SLSA provenance (Sigstore signature, this
# repository, this tag, the release workflow) and that it covers the zip; it needs GitHub's gh tool
# (brew install gh) but no GitHub login. Releases up to v0.4.0 came from slsa-github-generator; for those,
# slsa-verifier (brew install slsa-verifier) is used when gh cannot check them. The zip's SHA-256 must
# also equal the digest the provenance gives for that file. With neither tool it stops: the provenance's
# digest alone comes from the same release as the zip, so it proves no more than the zip.
# ALLOW_UNVERIFIED=1 installs anyway on the digest check only. Then it builds from source with `make` and installs with
# `make install`, which shows TERMS.md and installs only after you accept them.
set -eu
REPO=maumoya/Kiyo-Studio-MAC
PREFIX=${PREFIX:-/usr/local}
say() { printf '%s\n' "$*"; }
die() { say "kiyoctl install: $*" >&2; exit 1; }

check_only=0
[ "${1:-}" = "--check" ] && check_only=1

tag=${KIYO_VERSION:-$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" |
    sed -n 's/^ *"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)}
printf '%s' "$tag" | grep -Eq '^v[0-9]+[.][0-9]+[.][0-9]+$' || die "could not read the newest release (got '$tag')"
want=${tag#v}

have=$(command -v kiyoctl >/dev/null 2>&1 && kiyoctl version 2>/dev/null || true)
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" = "$1" ]; }
if [ -n "$have" ] && [ "${FORCE:-}" != 1 ] && ! newer "$want" "$have"; then
    say "kiyoctl $have is up to date (newest release: $want)."; exit 0
fi
if [ "$check_only" = 1 ]; then
    say "Update available: kiyoctl $want (you have ${have:-none})."; exit 0
fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT INT TERM
zip="kiyoctl-$tag.zip"; prov="kiyoctl-$tag.intoto.jsonl"
base="https://github.com/$REPO/releases/download/$tag"
say "Downloading $zip ..."
curl -fsSL -o "$tmp/$zip" "$base/$zip" || die "download failed: $zip"
curl -fsSL -o "$tmp/$prov" "$base/$prov" || die "download failed: $prov (no provenance, not installing)"

have_gh=0; command -v gh >/dev/null 2>&1 && have_gh=1
have_slsa=0; command -v slsa-verifier >/dev/null 2>&1 && have_slsa=1
if [ "$have_gh" = 1 ] && gh attestation verify "$tmp/$zip" --bundle "$tmp/$prov" -R "$REPO" \
        --source-ref "refs/tags/$tag" --signer-workflow "$REPO/.github/workflows/release.yml" >/dev/null 2>&1; then
    say "Sigstore signature verified (gh attestation verify)."
elif [ "$have_slsa" = 1 ] && slsa-verifier verify-artifact "$tmp/$zip" --provenance-path "$tmp/$prov" \
        --source-uri "github.com/$REPO" --source-tag "$tag" >/dev/null 2>&1; then
    say "Sigstore signature verified (slsa-verifier, release from before v0.4.1)."
elif [ "$have_gh" = 1 ] || [ "$have_slsa" = 1 ]; then
    die "the release signature did not verify, not installing (releases before v0.4.1 need slsa-verifier: brew install slsa-verifier)"
elif [ "${ALLOW_UNVERIFIED:-}" = 1 ]; then
    say "WARNING: gh not found; ALLOW_UNVERIFIED=1, so only the digest is checked (not who signed it)."
else
    die "gh not found, so the release signature cannot be checked. Install it (brew install gh; no login needed) and run again, or set ALLOW_UNVERIFIED=1 to install on the digest check only."
fi
payload=$(sed -n 's/.*"payload": *"\([^"]*\)".*/\1/p' "$tmp/$prov" | head -n 1 | base64 -D 2>/dev/null) ||
    die "provenance is unreadable"
printf '%s' "$payload" > "$tmp/payload.json"
printf '%s' "$payload" | grep -q "github.com/$REPO" || die "provenance does not name $REPO"
# The digest of the subject named $zip, not just the first digest in the file.
expect= i=0
while name=$(plutil -extract "subject.$i.name" raw -o - "$tmp/payload.json" 2>/dev/null); do
    if [ "$name" = "$zip" ]; then
        expect=$(plutil -extract "subject.$i.digest.sha256" raw -o - "$tmp/payload.json" 2>/dev/null) || expect=
        break
    fi
    i=$((i + 1))
done
[ -n "$expect" ] || die "provenance does not list $zip"
got=$(shasum -a 256 "$tmp/$zip" | cut -d' ' -f1)
[ "$expect" = "$got" ] || die "SHA-256 mismatch: zip $got, provenance $expect"
say "SHA-256 matches the release provenance: $got"

(cd "$tmp" && unzip -q "$zip") || die "unzip failed"
cd "$tmp/kiyoctl"
make
# `curl ... | sh` leaves no keyboard on stdin: read the terms answer from the terminal instead.
inst() { if [ "${ACCEPT_TERMS:-}" = 1 ] || [ -t 0 ]; then "$@"; else "$@" </dev/tty; fi; }
if [ -w "$PREFIX" ] || { [ ! -e "$PREFIX" ] && [ -w "$(dirname "$PREFIX")" ]; }; then
    inst make install PREFIX="$PREFIX" ACCEPT_TERMS="${ACCEPT_TERMS:-}"
else
    say "Installing to $PREFIX needs your password."
    inst sudo make install PREFIX="$PREFIX" ACCEPT_TERMS="${ACCEPT_TERMS:-}"
fi
say "kiyoctl $("$PREFIX/bin/kiyoctl" version 2>/dev/null || echo "$want") installed in $PREFIX/bin. Run: kiyoctl list"
