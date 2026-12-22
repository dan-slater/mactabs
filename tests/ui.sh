#!/bin/bash
# UI harness: launches build.noindex/MacTabs.app against a throwaway library, drives it through the
# TABS_TEST_FIFO hook (the same code path the voice commands use) and through real
# keystrokes (System Events), reads state back as JSON and screenshots the window.
#
#   tests/ui.sh            the FIFO legs: no keystrokes, does not need focus (make test).
#                          Four legs, each in its own hidden app, at the same time
#   LEG=tuner tests/ui.sh  one leg only: scroll | play | tuner | newuser
#   COACH=1 tests/ui.sh    the tuner leg also runs a real ~30 s Gemini Live session
#   FULL=1 tests/ui.sh     also the keystroke leg (make test-full) — it steals focus, so
#                          leave the Mac alone while it runs (one app, legs in turn)
#   KEEP=1 tests/ui.sh     leave the app open at the end (one app, legs in turn)
#
#   EAR=judge tests/ui.sh  listen with NoteJudge alone: a Mac with no GPU or Neural Engine (GitHub's
#                          runners) runs Basic Pitch a second behind, too slow for the live check
#
# Needs: build.noindex/MacTabs.app (make), python3 for JSON, and — for the keystroke leg only —
# Accessibility permission for the terminal (the leg is skipped with a warning otherwise).
set -u
cd "$(dirname "$0")/.."

if [ -z "${LEG:-}${FULL:-}${KEEP:-}" ]; then
  T=$(mktemp -d /tmp/tabs-ui-legs.XXXXXX); pids=()
  legs=(scroll play tuner newuser)
  for l in "${legs[@]}"; do LEG=$l tests/ui.sh >"$T/$l" 2>&1 & pids+=($!); done
  trap 'kill "${pids[@]}" 2>/dev/null; exit 130' INT TERM
  bad=0
  for i in "${!legs[@]}"; do
    wait "${pids[$i]}" || { bad=1; echo "✗ leg ${legs[$i]} failed"; }
  done
  for l in "${legs[@]}"; do echo "#### $l"; cat "$T/$l"; done
  echo
  awk '/^passed [0-9]+, failed [0-9]+/ { n++; p += $2; f += $4 } END { printf "all legs: passed %d, failed %d (%d of 4 legs finished)\n", p, f, n }' "$T"/*
  exit $bad
fi
leg() { [ -z "${LEG:-}" ] || [ "$LEG" = "$1" ]; }
case "${LEG:-scroll}" in scroll|play|tuner|newuser) ;; *) echo "LEG is scroll, play, tuner or newuser" >&2; exit 2;; esac

APP=build.noindex/MacTabs.app/Contents/MacOS/MacTabs
BENCH=.build/release/pitchbench
WORK=$(mktemp -d /tmp/tabs-ui.XXXXXX)
LIB=$WORK/Tabs; FIFO=$WORK/cmd; OUT=$FIFO.out; SHOTS=${SHOTS:-tests/shots}
mkdir -p "$SHOTS"; mkfifo "$FIFO"
if [ "${LEG:-}" != newuser ]; then   # a new user has no tabs folder at all
  mkdir -p "$LIB"
  cp "tests/fixtures/sample.tab" "$LIB/Traditional - House of the Rising Sun.tab"
  cp "tests/fixtures/second.tab" "$LIB/Zed - Tab.tab"
fi
pass=0; fail=0
ok()   { echo "  ✓ $1"; pass=$((pass+1)); }
bad()  { echo "  ✗ $1"; fail=$((fail+1)); }
say()  { echo "$1" >&3; }
shot() { [ -n "$HIDE" ] && return 0  # nothing to see in the hidden run
  # real screenshot of the window (needs Screen Recording for the terminal; falls back to the in-app render)
  local w; w=$(state | field window)
  screencapture -x -o -l "$w" "$PWD/$SHOTS/$1.png" 2>/dev/null && [ -s "$PWD/$SHOTS/$1.png" ] || say "shot $PWD/$SHOTS/$1.png"
  sleep 0.3
}
ask(){ # ask <word>: the app's one-line JSON answer; a busy app may take longer than the usual 0.3 s
  : > "$OUT"; say "$1"; sleep 0.3
  for _ in $(seq 40); do grep -q '}$' "$OUT" && break; sleep 0.05; done
  cat "$OUT"
}
state(){ ask state; }
field(){ python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['$1'])"; }
key(){ # every keystroke re-asserts focus: anything activating another window mid-run would otherwise eat it
  osascript -e 'tell application "System Events" to tell process "MacTabs" to set frontmost to true' -e "tell application \"System Events\" to $1" 2>"$WORK/osa.err"
}
check(){ # check <label> <python expr over s=state dict>
  local s; s=$(state)
  if python3 -c "import json,sys; s=json.loads(sys.stdin.readline()); sys.exit(0 if ($2) else 1)" <<<"$s"; then ok "$1"; else bad "$1  ← $s"; fi
}

# Only the visible run needs the real app closed (keystrokes target the process by name).
# The hidden run leaves Daniel's open MacTabs alone and only ever kills its own PID.
[ -n "${FULL:-}" ] && { pkill -x MacTabs 2>/dev/null; sleep 0.3; }
# Remember who has focus so the fast run can hand it straight back.
PREV=$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' 2>/dev/null)
# Ignore saved window state: a run killed with no window open leaves the app restoring zero windows.
HIDE=; [ -z "${FULL:-}" ] && HIDE=1   # fast run: invisible window, no Dock icon, no focus
env TABS_DIR="$LIB" TABS_TEST_FIFO="$FIFO" ${HIDE:+TABS_TEST_HIDDEN=1} "$APP" -ApplePersistenceIgnoreState YES ${EAR:+-play.ear "$EAR"} >"$WORK/app.log" 2>&1 &
PID=$!
trap '[ -n "${KEEP:-}" ] || kill $PID 2>/dev/null; echo "work dir: $WORK"' EXIT
# Opening the FIFO blocks until the app's window installs the reader; fail instead of hanging.
( sleep 20; [ -e "$WORK/opened" ] || { echo "app never opened the test FIFO (no window?)" >&2; kill $$; } ) &
exec 3>"$FIFO"   # one writer for the whole run: lines stream in order
touch "$WORK/opened"
sleep 2.5
kill -0 $PID 2>/dev/null || { echo "app died:"; cat "$WORK/app.log"; exit 1; }
if [ -z "${FULL:-}" ] && [ -n "$PREV" ] && [ "$PREV" != "MacTabs" ]; then
  osascript -e "tell application \"System Events\" to set frontmost of process \"$PREV\" to true" 2>/dev/null
fi

if leg scroll; then
echo "== load"
check "first tab opened"              "s['tab']=='House of the Rising Sun'"
check "speed read from frontmatter"   "abs(s['speed']-0.6)<1e-6"
check "not running at start"          "s['running']==False and s['y']<1"
check "no tab line wraps"             "s['fragments']==s['lines']"
shot 01-loaded

echo "== voice path (same code the recogniser calls)"
say go; sleep 2
check "'go' starts scrolling"         "s['running']==True and s['y']>5"
y1=$(state | field y)
say faster; say faster; say faster; sleep 0.3
check "'faster' x3 compounds 1.15^3"  "abs(s['speed']-0.6*1.15**3)<1e-3"
sleep 2
check "scrolling continues faster"    "s['y']>$y1+20"
shot 02-scrolling
say stop; sleep 0.3
check "'stop' pauses"                 "s['running']==False"
y2=$(state | field y); sleep 1
check "paused really holds position"  "abs(s['y']-$y2)<1"
say slower; sleep 1.8   # > the 1.5s debounce → speed persisted to the file
check "'slower' then persists to file" "abs(s['fileScroll']-s['speed'])<1e-2 and abs(s['speed']-0.6*1.15**2)<1e-3"
grep -q "^scroll: 0.79" "$LIB/Traditional - House of the Rising Sun.tab" && ok "frontmatter rewritten (scroll: 0.79)" || { bad "frontmatter not rewritten"; head -9 "$LIB/Traditional - House of the Rising Sun.tab"; }
grep -q "^\[Outro\]" "$LIB/Traditional - House of the Rising Sun.tab" && ok "body intact after rewrite" || bad "body lost on rewrite"
say top; sleep 0.6
check "'top' returns to the start"    "s['y']<1"

echo "== export"
say "pdf $WORK/out.pdf"; sleep 1.5
head -c 4 "$WORK/out.pdf" 2>/dev/null | grep -q '%PDF' && ok "Save as PDF writes a PDF" || bad "no PDF written"
if command -v pdftotext >/dev/null; then
  pdftotext "$WORK/out.pdf" - 2>/dev/null | grep -q "House of the Rising Sun" && ok "PDF carries the song's name and text" || bad "PDF text missing"
fi

echo "== keyboard (System Events)"
if [ -z "${FULL:-}" ]; then echo "  - skipped (FULL=1 runs it)"
elif key 'key code 49'; then
  sleep 0.5
  check "space toggles scrolling"     "s['running']==True"
  v0=$(state | field speed)
  key 'key code 126'; key 'key code 126'; sleep 0.3
  check "↑ ↑ speeds up by 1.15^2"     "abs(s['speed']/$v0-1.15**2)<1e-3"
  key 'keystroke "c"'; sleep 0.4
  check "c hides chord panel"         "s['chords']==False"
  shot 03-no-chords
  key 'keystroke "c"'; sleep 0.3
  key 'key code 49'; sleep 0.3
  check "space pauses again"          "s['running']==False"
  key 'keystroke "]"'; sleep 0.5
  check "] jumps to a later section"  "s['y']>30"
  shot 04-section
  key 'keystroke "t"'; sleep 0.5
  check "t returns to top"            "s['y']<1"
  key 'key code 125'; key 'key code 125'; sleep 0.3
  check "↓ ↓ back to where it was"    "abs(s['speed']-$v0)<1e-3"
else
  echo "  ! keystroke leg skipped — grant Accessibility to the terminal: $(cat "$WORK/osa.err")"
fi

echo "== library watch"
cat > "$LIB/Third - Added Live.tab" <<'EOF'
---
title: Added Live
artist: Third
---
[Verse]
G D Em C
some words
EOF
sleep 1
ls "$LIB" | grep -q "Third" && ok "file dropped into the folder" || bad "fixture write failed"
sleep 0.5
echo "  (sidebar refresh is visual — see 05-library.png)"
shot 05-library

echo "== versions (same artist + title = one row)"
check "sample version label"          "s['version']=='sample'"
check "no link when source is not a URL" "s['link']==''"
cat > "$LIB/Traditional - House of the Rising Sun (UG tabs 1234).tab" <<'EOF'
---
title: House of the Rising Sun
artist: Traditional
version: UG tabs 1234
source: https://tabs.ultimate-guitar.com/tab/1234
scroll: 0.9
---
[Intro]
e|--3--|
EOF
sleep 1.2
check "open tab unchanged by a new version" "s['tab']=='House of the Rising Sun' and s['version']=='sample'"
say next; sleep 0.6
check "next cycles to the other version"  "s['version']=='UG tabs 1234' and abs(s['fileScroll']-0.9)<1e-6"
check "UG source becomes the row link"    "s['link']=='https://tabs.ultimate-guitar.com/tab/1234'"
shot 06-versions
say next; sleep 0.6
check "next wraps back to the first version" "s['version']=='sample'"
rm "$LIB/Traditional - House of the Rising Sun (UG tabs 1234).tab"; sleep 1.2
check "deleting a version keeps the song open" "s['tab']=='House of the Rising Sun' and s['version']=='sample'"
fi

if leg play; then
echo "== play mode (wait mode, notes injected — no mic)"
gstate(){ ask game; }
gcheck(){ local s; s=$(gstate)
  if python3 -c "import json,sys; s=json.loads(sys.stdin.readline()); sys.exit(0 if ($2) else 1)" <<<"$s"; then ok "$1"; else bad "$1  ← $s"; fi
}
CH="$PWD/tests/fixtures/elise-opening.chart.json"
say "play $CH"; sleep 0.5
gcheck "chart opens, mic stays off in tests" "s['playing'] and s['steps']==9 and s['step']==0 and not s['mic']"
sleep 2.2
gcheck "the highway stops at the first note"  "s['waiting'] and abs(s['songTime']-1.0)<0.02"
say "note 64"; sleep 0.2
gcheck "the right pitch (E4) moves it on"     "s['step']==1"
say "note 60"; sleep 0.2
gcheck "a wrong pitch does not"               "s['step']==1"
say "note 63"; say "note 64"; say "note 63"; say "note 64"; say "note 59"; say "note 62"; say "note 60"; sleep 0.3
gcheck "seven more right notes"               "s['step']==8 and not s['done']"
say "note 57"; sleep 0.2
gcheck "a chord waits for all its notes"      "s['step']==8"
say "note 45"; sleep 0.2
gcheck "…and then the chart is done"          "s['done'] and s['hits']==9"
gcheck "the take is looked back on: the first note held the song up" "s['review'][0].startswith('9 of 9 played') and s['review'][1].startswith('E4 (string 1, open): waited') and '(first at 1)' in s['review'][1]"
if [ -n "${COACH:-}" ]; then
  echo "== practice coach (COACH=1: one real Gemini Live session, no speaker, no mic)"
  say gamecoach
  for i in $(seq 20); do [ "$(gstate | field coach)" = live ] && break; sleep 0.3; done
  sleep 14
  gcheck "it talks about the take"            "s['coach']=='live' and s['speechBytes']>48000 and len(s['said'])>40"
  gcheck "it never says a note was played wrong" "not any(w in s['said'].lower() for w in ('wrong','mistake','incorrect'))"
  echo "  coach: $(gstate | field said)"
  say coachoff; sleep 0.6
  gcheck "it switches off, the review stays"  "s['coach']=='off' and s['review']"
fi
say "play $CH"; sleep 0.3; say "note 64"; sleep 0.1
say pause; sleep 0.2
gcheck "paused after one note: too little to review" "s['paused'] and s['review']==[]"
say leave; sleep 0.2
gcheck "leaving clears the review"             "s['review']==[] and s['coach']=='off'"
shot 07-play

echo "== play mode (a plucked recording through the real pitch judge)"
if [ -x "$BENCH" ] && "$BENCH" synth "$CH" "$WORK/opening.wav" 48000 1.15 >/dev/null; then
  say "play $CH"; sleep 0.2; say "feed $WORK/opening.wav"; sleep 8.5
  gcheck "the judge hears every note of the recording" "s['done'] and s['hits']==9"
  gcheck "latency is measured and sane (<250 ms)"      "len(s['latencies'])==9 and max(s['latencies'])<250"
  if [ -n "${EAR:-}" ]; then gcheck "listening with $EAR as asked (Basic Pitch not checked here)" "s['ear']=='$EAR'"
  else gcheck "Basic Pitch loaded from the app bundle and listening" "s['ear']=='hybrid' and s['model']"; fi
  echo "  latencies (ms): $(gstate | field latencies)"
  grep -q '"event":"done"' "$FIFO.play.jsonl" && ok "session log written" || bad "no session log"
else bad "pitchbench synth failed"; fi
say leave; sleep 0.3
gcheck "esc/leave returns to the tab"         "not s['playing']"

echo "== capo (a tab wants capo 1, the player has none on)"
# An A minor shape twice. With capo 1 the game expects it a semitone up; the take has no capo.
AM='{"string":5,"fret":0},{"string":4,"fret":2},{"string":3,"fret":2},{"string":2,"fret":1},{"string":1,"fret":0}'
notes() { echo "$AM" | sed "s/{/{\"t\":$1,/g"; }
echo "{\"title\":\"Capo test\",\"capo\":1,\"notes\":[$(notes 0),$(notes 2.5)]}" > "$WORK/capo.chart.json"
echo "{\"title\":\"No capo\",\"notes\":[$(notes 0),$(notes 2.5)]}" > "$WORK/nocapo.chart.json"
if "$BENCH" synth "$WORK/nocapo.chart.json" "$WORK/am.wav" 48000 1.15 >/dev/null; then
  say "play $WORK/capo.chart.json"; sleep 0.2; say "feed $WORK/am.wav"; sleep 3
  gcheck "an A minor without the capo is not taken for the capo-1 chord" "s['step']==0 and s['capo']==1"
  gcheck "…and the game says so (press c)"      "'capo' in s['message'] and 'press c' in s['message']"
  say capo; sleep 0.2
  gcheck "c drops the capo"                      "s['capoOff']"
  say "feed $WORK/am.wav"; sleep 3.5
  gcheck "…and then the same A minor passes"     "s['step']>=1"
  say leave; sleep 0.3
else bad "pitchbench synth failed"; fi
say playtab; sleep 0.5
gcheck "g plays the open song's own tab lines" "s['playing'] and s['title']=='House of the Rising Sun' and s['steps']>=40"
say "note 57"; sleep 0.2
gcheck "a two-note step waits for both"        "s['step']==0"
say "note 45"; sleep 0.2
gcheck "…and passes with both (A3 + A2)"       "s['step']==1"
say leave; sleep 0.3
fi

if leg tuner; then
echo "== tuner (detuned strings through the real pitch tracker, no mic)"
tstate(){ ask tunerstate; }
tcheck(){ local s; s=$(tstate)
  if python3 -c "import json,sys; s=json.loads(sys.stdin.readline()); sys.exit(0 if ($2) else 1)" <<<"$s"; then ok "$1"; else bad "$1  ← $s"; fi
}
hz(){ python3 -c "print(f'{440*2**(($1-69)/12)*2**($2/1200):.4f}')"; }   # hz <midi> <cents off>
# One pluck each, at -14 dBFS; "weak" cuts the fundamental as a laptop mic does to the low strings.
"$BENCH" tone "$WORK/e2flat.wav" "$(hz 40 -12)" 4 48000 -14 weak
"$BENCH" tone "$WORK/a2.wav" "$(hz 45 0)" 4 48000 -14 weak
"$BENCH" tone "$WORK/a2sharp.wav" "$(hz 45 45)" 4 48000 -14 weak
"$BENCH" tone "$WORK/c3.wav" "$(hz 48 0)" 4 48000 -14
"$BENCH" tone "$WORK/hum.wav" 100 4 48000 -64
say tuner; sleep 0.4
tcheck "the tuner opens: no mic in tests, nothing read, coach off" "s['open'] and not s['mic'] and 'string' not in s and s['coach']=='off'"
tcheck "the coach's strip waits for a string"  "s['strip'][0]=='TUNER  waiting for a string' and 'still to do: 6 5 4 3 2 1' in s['strip'][2]"
say "feed $WORK/e2flat.wav"; sleep 1.6
tcheck "a low E 12 cents flat reads as string 6, -12 cents (within 1.5)" "s.get('string')==6 and abs(s['cents']+12)<1.5 and s['live']"
tcheck "…the strip tells the coach exactly that" "s['strip'][0]=='TUNER  string 6: 12 cents FLAT'"
say "frame $PWD/$SHOTS/coach-frame-flat.jpg"
tcheck "…and to turn the peg only a touch"  "s['strip'][1]=='ADVICE tighten just a touch'"
tcheck "…and the string is not ticked"          "s['tuned']==[]"
say "feed $WORK/a2.wav"; sleep 2.0
tcheck "an A in tune reads as string 5 within 1.5 cents" "s.get('string')==5 and abs(s['cents'])<1.5"
say "frame $PWD/$SHOTS/coach-frame-tuned.jpg"
tcheck "…and is ticked after half a second in tune" "s['tuned']==[5] and 'in tune: 5 ' in s['strip'][2] and s['strip'][1]=='ADVICE STOP, leave this string alone'"
say "lock 4"; say "feed $WORK/c3.wav"; sleep 1.6
tcheck "locked to string 4, a C reads as D two semitones flat" "s.get('string')==4 and abs(s['cents']+200)<2 and s['locked']==4 and 'about 2 semitones FLAT' in s['strip'][0] and s['strip'][1]=='ADVICE tighten slowly, plucking as you go'"
say "lock 5"; say "feed $WORK/a2sharp.wav"; sleep 1.6
tcheck "an A 45 cents sharp: loosen, less than a quarter turn" "s.get('string')==5 and abs(s['cents']-45)<2 and s['strip'][1]=='ADVICE loosen a little, less than a quarter turn'"
tcheck "every line fits the picture the coach sees" "all(len(l)<=49 for l in s['strip'][:2]) and len(s['strip'][2])<=69"
say "lock 5"; say "lock 4"
say "lock 4"; say "feed $WORK/hum.wav"; sleep 2.8
tcheck "quiet mains hum is not read as a string" "not s['live'] and s['locked']==0"
shot 08-tuner

echo "== the app cuts the coach off when it goes against the tuner"
objects(){ # objects <string> <cents> <sentence> <expected start>
  : > "$OUT"; say "object $1 $2 $3"; for _ in $(seq 40); do [ -s "$OUT" ] && break; sleep 0.05; done
  case "$(cat "$OUT")" in "$4"*) ok "$2 cents, \"$3\" → $4";; *) bad "$2 cents, \"$3\" → $(cat "$OUT")";; esac
}
objects 6 1   "Still just a tiny bit flat on six, so give" "String 6 is in tune"
objects 6 1   "Six is in tune now, not flat any more"      "fine"
objects 6 1   "Next up is string five, it may be flat"     "fine"
objects 6 1   "Lovely, that one sounds good"               "fine"
objects 6 -12 "That one is a little flat, tighten it"      "fine"
objects 6 -12 "Loosen that one a touch"                    "String 6 is flat"
objects 2 30  "Tighten it a little"                        "String 2 is sharp"

if [ -n "${COACH:-}" ]; then
  echo "== voice coach (COACH=1: one real Gemini Live session of about 30 s; no camera, no speaker)"
  "$BENCH" tone "$WORK/e2.wav" "$(hz 40 1)" 4 48000 -14 weak
  say coach
  for i in 1 2 3 4 5 6 7 8 9 10; do [ "$(tstate | field coach)" = live ] && break; sleep 0.5; done
  tcheck "the session opens" "s['coach']=='live'"
  for i in 1 2 3 4; do say "feed $WORK/e2flat.wav"; sleep 3; done
  tcheck "frames with the strip are going out, speech is coming back" "s['frames']>=10 and s['speechBytes']>48000"
  tcheck "the coach has said that the string is flat or wants tightening" "any(w in s['said'].lower() for w in ('flat','tight','tune up'))"
  tcheck "12 cents is never called a big turn" "not any(w in s['said'].lower() for w in ('quarter','half','full turn','good turn','decent turn','big turn','whole turn'))"
  echo "  coach, flat low E: $(tstate | field said)"
  before=$(tstate | python3 -c "import json,sys; print(len(json.loads(sys.stdin.readline())['said']))")
  for i in 1 2; do say "feed $WORK/e2.wav"; sleep 3; done
  late=$(tstate | python3 -c "import json,sys; print(len(json.loads(sys.stdin.readline())['spoken']))")
  for i in 1 2 3; do say "feed $WORK/e2.wav"; sleep 3; done
  # Six seconds is time to finish an old sentence; after that a turn of the peg would be bad advice.
  tcheck "it never asks for more turning on a string that is in tune" "not any(w in s['spoken'][$late:].lower() for w in ('flat','tighten','keep turning','still a'))"
  # It words this freely: "in tune", "six is in", or it just sends the player to another string.
  tcheck "once it is in tune the coach says so or moves on" "any(w in s['said'][$before:].lower() for w in ('in tune',' is in',' is good','got it','right there','perfect','string five','string four','string three','string two','string one','fifth','fourth','third','second','first'))"
  echo "  coach, after it came into tune: $(tstate | python3 -c "import json,sys; print(json.loads(sys.stdin.readline())['said'][$before:])")"
  echo "  cut off by the app: $(tstate | field cutOff)"
  say coachoff; sleep 0.8
  tcheck "the coach switches off" "s['coach']=='off'"
fi
say leave; sleep 0.3
tcheck "leave closes the tuner" "not s['open']"
fi

if leg newuser; then
echo "== new user (no tabs folder yet)"
check "the folder is made with the sample song in it, open" "s['songs']==1 and s['tab']=='House of the Rising Sun'"
mkdir -p "$WORK/in" "$WORK/other"
printf 'Intro\r\nAm  C  D  F\r\ncaf\351\r\n' > "$WORK/in/Some Band - A Song.txt"      # Windows line ends, not UTF-8
printf '\000\001\002binary' > "$WORK/in/Broken.tab"
say "import $WORK/in/Some Band - A Song.txt|$WORK/in/Broken.tab"; sleep 0.8
check "a dropped .txt is copied in and opened, title from its name" "s['songs']==2 and s['tab']=='A Song' and 'added 1 file' in s['notice']"
check "a file that is not text is refused by name" "'could not read Broken.tab' in s['notice']"
F="$LIB/Some Band - A Song.tab"
grep -q '^artist: Some Band$' "$F" && grep -q 'café' "$F" && ! grep -q $'\r' "$F" && ok "it is stored as clean UTF-8 with its artist" || bad "stored file: $(cat "$F")"
before=$(cat "$F"); say "import $WORK/in/Some Band - A Song.txt"; sleep 0.8
check "the same file again adds nothing"    "s['songs']==2 and '1 already here' in s['notice']"
printf 'Em G\n' > "$WORK/in/Some Band - A Song.txt"; say "import $WORK/in/Some Band - A Song.txt"; sleep 0.8
check "a different text becomes a version, not an overwrite" "s['songs']==2 and s['version']=='2'"
[ "$(cat "$F")" = "$before" ] && ok "the first file is untouched" || bad "the first file changed"
cp tests/fixtures/second.tab "$WORK/other/"
say "folder $WORK/other"; sleep 0.8
check "another folder: its songs, not the old ones" "s['songs']==1 and s['folder']=='$WORK/other'"
printf 'G C D\n' > "$WORK/other/New - One.tab"; sleep 1.6
check "the new folder is watched"           "s['songs']==2"
defaults read dev.danielslater.tabs library.folder 2>/dev/null | grep -q "$WORK" && bad "the test changed the saved folder" || ok "the saved folder setting is left alone"
# A saved choice is read at launch (given here as a launch argument, which macOS reads like a saved setting).
kill $PID; wait $PID 2>/dev/null; exec 3>&-
env TABS_TEST_FIFO="$FIFO" TABS_TEST_HIDDEN=1 "$APP" -ApplePersistenceIgnoreState YES -library.folder "$WORK/other" >>"$WORK/app.log" 2>&1 &
PID=$!
exec 3>"$FIFO"; sleep 2.5
check "a chosen folder is used at the next launch" "s['folder']=='$WORK/other' and s['songs']==2"
rm "$LIB"/*.tab
fi

echo
echo "passed $pass, failed $fail — shots in $SHOTS/"
[ $fail -eq 0 ]
