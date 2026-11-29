#!/bin/sh
# Live test on a plugged-in camera. Saves the settings first and puts them back at the end.
K=./kiyoctl; T=$(mktemp); fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
$K list >/dev/null || { echo "no camera plugged in, nothing to test"; exit 1; }
$K save "$T" >/dev/null
restore() { [ -f "$T" ] && { $K load "$T" >/dev/null 2>&1; rm -f "$T"; }; }
trap 'restore; exit 130' INT TERM   # an interrupted run still puts the settings back
b=$($K get brightness)
if [ "$b" -gt 100 ]; then n=$((b - 7)); else n=$((b + 7)); fi
$K set brightness $n;        ok "set then get" "$($K get brightness)" "$n"
$K set brightness 99999 2>/dev/null; ok "out of range refused" "$?" "1"
$K set no-such-thing 1 2>/dev/null;  ok "unknown control refused" "$?" "1"
$K set auto-focus 256 2>/dev/null;   ok "one-byte value out of range refused" "$?" "1"
$K show --json | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; ok "show --json is valid JSON" "$?" "0"
if $K get focus-abs >/dev/null 2>&1; then
  f=$($K get focus-abs); af=$($K get auto-focus)
  t=$($K show --json | python3 -c 'import json,sys; c=json.load(sys.stdin)["controls"]["focus-abs"]; print((c["min"] + c["max"]) // 2)')
  $K focus "$t" >/dev/null;  ok "focus lands on target" "$($K get focus-abs)" "$t"
  ok "focus turned auto focus off" "$($K get auto-focus)" "0"
  [ "$af" = 1 ] && $K focus auto
fi
$K load "$T" >/dev/null
ok "settings restored" "$($K get brightness)" "$b"
[ -n "$f" ] && [ "$af" = 0 ] && ok "focus restored" "$($K get focus-abs)" "$f"
A=KiyoBar.app/Contents/MacOS/KiyoBar
if [ -x "$A" ]; then   # the menu-bar app, when it has been built (make app)
  $A --poke brightness $n >/dev/null; ok "app slider reaches the camera" "$($K get brightness)" "$n"
  $K set brightness $b
fi
rm -f "$T"; exit $fail   # the settings were already put back above
