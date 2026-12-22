#!/bin/bash
# README pictures: opens the built app in a visible window and photographs it in light and dark.
# Meant for CI (it takes the screen); output in tests/shots/readme/.
set -u
cd "$(dirname "$0")/.."
APP=build.noindex/MacTabs.app/Contents/MacOS/MacTabs; BENCH=.build/release/pitchbench; OUT=$PWD/tests/shots/readme
mkdir -p "$OUT"; W=$(mktemp -d /tmp/tabs-shots.XXXXXX)
# On CI the pictures show the real default folder; anywhere else never touch someone's ~/Tabs.
T=$W/Tabs; [ -n "${CI:-}" ] && T=$HOME/Tabs
"$BENCH" tone "$W/a.wav" 109.3 6 48000 -14 weak >/dev/null    # an A, 11 cents flat
"$BENCH" tone "$W/e.wav" 82.41 6 48000 -14 weak >/dev/null    # a low E in tune
for look in light dark; do
  F=$W/$look; mkfifo "$F"; mkdir -p "$T"; cp tests/fixtures/sample.tab "$T/Traditional - House of the Rising Sun.tab"
  cp tests/fixtures/elise-opening.chart.json "$T/Beethoven - Für Elise (opening).chart.json"
  env TABS_DIR="$T" TABS_TEST_FIFO="$F" "$APP" -ApplePersistenceIgnoreState YES >"$W/$look.log" 2>&1 & PID=$!
  exec 3>"$F"; sleep 4
  say(){ echo "$1" >&3; }
  snap(){ : > "$F.out"; say state; sleep 0.5
    id=$(python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['window'])" < "$F.out")
    screencapture -x -o -l "$id" "$OUT/$1-$look.png" && echo "$1-$look: $(sips -g pixelWidth -g pixelHeight "$OUT/$1-$look.png" | awk '/pixel/{print $2}' | xargs)" || echo "$1-$look failed"; }
  say "look $look"; sleep 0.8
  snap song
  say playtab; sleep 2.6; say "note 45"; say "note 57"; sleep 1.2; snap play
  say "play $PWD/tests/fixtures/elise-opening.chart.json"; sleep 5.5
  for n in 64 63 64 63; do say "note $n"; sleep 0.45; done
  sleep 2.4; for n in 64 59 62 60; do say "note $n"; sleep 0.4; done; sleep 1.8; say "note 57 45"; sleep 0.8; snap review
  say leave; say tuner; sleep 0.4; say "feed $W/e.wav"; sleep 1.6; say "feed $W/a.wav"; sleep 1.4; snap tuner
  say leave; exec 3>&-; kill $PID; wait $PID 2>/dev/null
done
ls "$OUT"/*.png >/dev/null   # the exit code: pictures were taken (not the closed app's)
