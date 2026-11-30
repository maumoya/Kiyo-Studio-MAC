#!/bin/sh
# Guard log test, no camera needed: write a chain, check it, then break it three ways.
K=./kiyoctl; L=$(mktemp); fail=0
export KIYOCTL_GUARD_LOG="$L"
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
rm -f "$L"
$K guard verify >/dev/null 2>&1;  ok "no log yet is an error" "$?" "1"
for w in one two three four; do $K guard note "$w" >/dev/null; done
$K guard verify >/dev/null;       ok "fresh chain verifies" "$?" "0"
ok "log has 4 lines" "$(wc -l < "$L" | tr -d ' ')" "4"
ok "log is private (600)" "$(stat -f %Lp "$L")" "600"
ok "guard log 1 shows the last" "$($K guard log 1 | awk '{print $3}')" "four"
cp "$L" "$L.ok"
sed -i '' '2s/two/tw0/' "$L";     ok "edited line caught" "$($K guard verify | grep -c 'BROKEN at line 2')" "1"
cp "$L.ok" "$L"; sed -i '' '3d' "$L"; ok "removed line caught" "$($K guard verify | grep -c 'BROKEN at line 3')" "1"
cp "$L.ok" "$L"; sed -n 2p "$L.ok" >> "$L"; ok "copied line caught" "$($K guard verify | grep -c 'BROKEN at line 5')" "1"
cp "$L.ok" "$L"; $K guard note "after" >/dev/null; $K guard verify >/dev/null; ok "chain continues" "$?" "0"
$K privacy bogus >/dev/null 2>&1;  ok "privacy rejects a bad word" "$?" "2"
$K allow add 'bad id!' >/dev/null 2>&1; ok "allow rejects a bad id" "$?" "2"
$K allow bogus >/dev/null 2>&1;      ok "allow rejects a bad word" "$?" "2"
rm -f "$L" "$L.ok"; exit $fail
