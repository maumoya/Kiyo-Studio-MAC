#!/bin/sh
# Runs the in-app CHECK bench (KIYO_CHECK_BENCH) in a fresh copy of the app and quits only that copy, by its PID.
# Any other running Kiyo Studio (the owner's live app) is never touched: no pkill, killall or quit-by-name.
# Args: APP.app camera seconds on|off [character] [out.json]
# Example: extras/check-bench/app.sh driver/build/Build/Products/Release/KiyoDriver.app "Razer Kiyo" 40 on
set -eu
APP=$(cd "$1" && pwd); CAM=$2; SECS=$3; ON=$4; CH=${5:-none}; OUT=${6:-${TMPDIR:-/tmp}/check-bench.json}
EXE="$APP/Contents/MacOS/KiyoDriver"
before=$(pgrep -f "$EXE" || true)
rm -f "$OUT"
open -n "$APP" --env KIYO_CHECK_BENCH="$CAM,$SECS,$ON,$CH,$OUT" --args --background
PID=""; i=0
while [ -z "$PID" ] && [ $i -lt 20 ]; do         # the new PID: one that was not running before the launch
  sleep 0.5; i=$((i + 1))
  for p in $(pgrep -f "$EXE" || true); do echo "$before" | grep -qx "$p" || PID=$p; done
done
[ -n "$PID" ] || { echo "check-bench: the bench copy did not start" >&2; exit 1; }
echo "check-bench: bench copy pid $PID" >&2
i=0; limit=$(( (${SECS%.*} + 40) * 2 ))         # seconds + warm-up and camera wait, in half seconds
while kill -0 "$PID" 2>/dev/null && [ $i -lt $limit ]; do sleep 0.5; i=$((i + 1)); done
if kill -0 "$PID" 2>/dev/null; then              # it hung: stop only our copy
  kill "$PID"; sleep 3; kill -0 "$PID" 2>/dev/null && kill -9 "$PID"
  echo "check-bench: bench copy hung, stopped pid $PID" >&2
fi
cat "$OUT"
