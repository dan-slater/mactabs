# MacTabs (was tabs-app) — handover log

## 🎬 THREE CLIPS MADE, TUNER CHECKED ON REAL GUITARS, WAITING ON DANIEL (2026-12-23)

**Goal:** Daniel: "make some videos of the recordings and results … cool little clips that could become posts".
The 0.3.0 work itself is in the block below; it still waits for his guitar test.

**⚠️ UNCOMMITTED WIP** (`v0.3.0-wip`): `research/` only (2.4 GB). Held back: public vs private undecided, holds copyrighted
video. Keep it; do NOT delete it. The clips and post drafts live outside this repo, in `~/dan-hub/articles/posting/mactabs-0.3.0/`,
which is not in git: this Mac has the only copy.

**What shipped (branch only):** `ffc7e06` tuner octave fix set on real recordings, `tools/tuner-bench.py`; `92c3f06`
`pitchbench suite --steps <json>`. Three vertical clips with sound (listening to a solo, the octave slip, the coach cut off).
0.3.0 with the tuner fix is installed in `~/Applications`; `make test` 76/76, CI green on `ffc7e06`.

**Blockers / definition of done for 0.3.0:** 1. Daniel plays a real guitar into it. 2. His OK to merge, tag and release.

**Open decisions awaiting Daniel:** which clip to post and what to change (version 1 sent 2026-12-22, no answer yet; no
version 2 before he answers).

**Gotchas:** a scene that waits for fonts before its first draw shows every hidden text stacked in frame 0, which is the thumbnail.

**Next actions:** 1. Read `clips/README.md`, restart its reply watcher. 2. On feedback, change that clip only and resend.
3. After the guitar test: fix findings, merge, tag 0.3.0.

**Pointers:** `~/dan-hub/articles/posting/mactabs-0.3.0/clips/README.md`, `DRAFTS.md` beside it, `sessions/mactabs.md`.

## 🎸 0.3.0 READY ON A BRANCH: NEW-USER BASICS, TAKE REVIEW, SAFER COACH, HALF THE CPU (2026-12-22)

**Goal:** Daniel: "what more can you build and test yourself", then "yes do all" (six items). Everything that does not
need a real guitar, up to a release he only has to approve.

**Where it is:** branch `v0.3.0-wip` (pushed; `master` untouched on GitHub), version 0.3.0, installed in
`~/Applications`. NOT merged, tagged or released. Local `master` holds the branch's first two commits; it fast-forwards.

**⚠️ UNCOMMITTED WIP:** `research/` only (2.4 GB: `2026-11-07-charts-from-video/` and the new `2026-12-22-vision-hands/`).
Held back because public vs private is undecided and it holds copyrighted video. Keep it; do NOT delete it.

**What shipped on the branch**
- **New users** (`Model.swift`): first run makes `~/Tabs` with the sample song; drop or File → Import (⌘O) `.tab`/`.txt`/
  `.chart.json` (UTF-8, never overwrites, a different text under the same name becomes a version); Choose Tabs Folder.
- **Take review** (`NoteJudge/TakeReview.swift`, card in `Game.swift`): after a song or on pause, where the song had to
  wait longest. Says waiting time, never "wrong": the ear misses ~1 chord strum in 4. `k` = the voice coach on it (no camera).
  `pitchbench review <play log> <song>` runs it on old logs. New logs carry `late_s` and `tries`.
- **Coach safety** (`Coach.swift`, `Tuner.swift`): the app says how far to turn the peg; strip is green/red; a private
  spoken cue goes into the model's audio when a string comes into tune; `Tuner.objection` cuts off a sentence that
  contradicts the tuner. Needed: twice it called an in-tune string flat for 10 s+. That can snap a string.
- **CPU:** meters publish at 15 Hz to their own small object. Tuner 42% → 23% of a core, play mode 11% → 6%.
- **Build:** `build.noindex/`, updated in place (a deleted + remade bundle set off `duetexpertd` each time).
- **CI** (`build.yml`): build, hidden tests with `EAR=judge` (no GPU there), README pictures as an artifact.

**Tests:** `make test` 76/76 on the Mac (full listener), 75/75 on CI. Real coach sessions, synthetic plucks only.

**Blockers:** none for the guitar test. Merge and release wait on it.

**Real recordings (same day, evening; Daniel: "use the recordings to test first")**
- Tuner, `tools/tuner-bench.py` on 90 GuitarSet solos (108 takes fetched by range request, not the 657 MB zip; deleted
  after): 254 clean stretches x 2 (as recorded, laptop mic). Right note but ~2 cents off (median). Wrong note 18/508 before,
  12/508 after a new dip rule in `PitchTracker` (`low * 1.5 + 0.06`, set on players 00-03). Held-out players 04-05: 8/158
  both before and after, wrong readings 7.4 -> 5.4%. Low E + A: 4/68 -> 2/68. Synthetic plucks had shown none of this.
- Play mode, note by note: YouTube Für Elise 88/89 heard; ten held-out GuitarSet takes, laptop mic, 94.6% of 784 on the first pluck.
- Feeding a recording to the live app desyncs after the first miss (it waits, the recording does not): use `suite --live`.
- The GuitarSet cache in `~/Library/Caches/MacTabs` is gone (cleared by something else); `guitarset-bench.py prepare` needs the download again.

**Not done:** coach without headphones (needs ~20 s of sound from the speakers; ask first). No real guitar, camera or
speaker yet. Drag and drop itself was not tried by hand (the import behind it is tested).

**Waiting on Daniel:** the guitar test; merge + tag 0.3.0; meter and highway picks; Ultimate Guitar importer before Show HN.

**Gotchas:** the coach's reaction time varies by session, from 4-5 s to over 10 s, with the same code; one session did not
connect within 12 s. Cause not confirmed (looks like Google's side), so judge it on several sessions. Pictures of the
reading alone did not fix it; the spoken cue plus the cut-off did. Each real session costs a few cents.
Daniel works on this Mac. `taskpolicy -b make`, one job at a time, or push and let CI build. Push over SSH:
`git push git@github.com:dan-slater/mactabs.git`.

Next: sessions/mactabs.md

**Pointers:** drafts `~/dan-hub/articles/posting/mactabs-0.3.0/DRAFTS.md` (private); hand tracking
`research/2026-12-22-vision-hands/README.md`.

## 🎸 TUNER + GEMINI LIVE VOICE COACH (2026-12-18)

**Goal:** first step of the camera + model upgrade Daniel asked for: a tuner, with the new live model as the voice
and eyes (his pick: "both together", "too big, want a quick demo"). Model research and a quick Lyria look came first.

**⚠️ UNCOMMITTED WIP** (master): `research/2026-11-07-charts-from-video/` only, held back as before (public vs private
undecided). Keep it; do NOT delete it.

**What shipped (this commit):**
- `Sources/NoteJudge/PitchTracker.swift`: YIN tuner ear (70 ms window, ~44 readings/s, median of 7, level gate 9 dB
  over the 20 s quietest moment). Bench: 60 synthetic plucks (6 strings × −23..+31 cents × 48/44.1 kHz, low E/A with
  the fundamental cut 20 dB): worst error 0.10 cents; quiet 100 Hz hum reads nothing.
- `Sources/MacTabs/Tuner.swift`: tuner pane (`u`, tuning-fork icon, Play → Tuner): open song's tuning, nearest string,
  needle or bar (Design fork **Tuner → Meter**, Needle default), ±4 cents = in tune, ticked after 0.5 s held, `1`–`6` locks.
- `Sources/MacTabs/Coach.swift`: voice coach (`k`), `gemini-live-duplex-1` over a raw WebSocket (no Swift SDK):
  mic resampled to 16 kHz, 1 camera frame/s (640×360 + a 60 px black band with the tuner's two lines), speech played
  at 24 kHz, captions, camera picker, 10-minute cut-off. Key: `GEMINI_API_KEY` or `~/.config/gemini/api-key`.
- `pitchbench tone` / `pitchbench tune`; Info.plist camera string; README "Tuner"; `make test` **52/52** (10 new tuner checks).
- Proven live, hidden app + synthetic plucks, real Duplex session: connected in ~4 s; on a low E 12 cents flat it said
  "Pluck string six to start. You'll want a little tighten on that peg."; once in tune: "Six is good. Next up is string five."

**Blockers:** none. **Not yet tested:** a real camera and a real guitar through the mic; the coach's voice from the
speakers reaching the mic (no echo cancelling: headphones for now).

**Open decisions awaiting Daniel:** meter pick (Needle | Bar); whether the coach should start by itself with the tuner.

Next: sessions/mactabs.md

**Pointers:** `Sources/MacTabs/{Tuner,Coach}.swift`, `Sources/NoteJudge/PitchTracker.swift`, `tests/ui.sh` (tuner leg;
`COACH=1` adds a real ~30 s coach session, not yet run through ui.sh itself), README "Tuner".

## Standing facts (edit in place)

- **Working rules** are in `CLAUDE.md`: UI asks = 2–4 options behind the Design switcher, `make reload`, no screenshot
  loop; `make test` (hidden, FIFO) when behaviour changes; never launch the app in front of Daniel.
- **Every judge change:** `pitchbench eval` on the real Für Elise take (`research/.../bench/data/strip/9Ikb8QhVev0.wav` +
  `tab-ocr/elise_chart.json`), the seeded synth and `hum=-35`; `pitchbench suite <elise manifest> --live`; then `make test`.
- **Tuner change:** `tools/tuner-bench.py <folder of takes>` on real playing; computer-made plucks hide octave slips. Single
  takes can be fetched from Zenodo by range request (no 657 MB zip).
- **Builds:** `taskpolicy -b make`, one job at a time (Daniel works on this Mac), or push the branch and let CI build and test
  (about 90 s; `EAR=judge` there, so the full listener is only tested by `make test` here). Push over SSH.
- **GuitarSet bench:** `tools/guitarset-bench.py prepare|tune`, cache `~/Library/Caches/MacTabs/guitarset` (~2 GB, gone since
  December: download again);
  players 00–03 tune, 04–05 hold-out. `pitchbench suite --live` ≤ 3 takes in parallel, each CoreML run in an
  `autoreleasepool`. The tuner calls `.build/release/pitchbench` unless `PITCHBENCH=` pins a copy.
- **Basic Pitch** hallucinates on silence (it normalises input): never drop the level gate. Laptop mic rolls off below
  ~120 Hz, so low E/A lean on harmonics 2+ (PitchTracker's YIN copes; tested with the fundamental cut 20 dB).
- **Play logs** `~/Library/Logs/MacTabs/play-*.jsonl`. `tools/align-chart.py` is a uv script; audio cache
  `~/Library/Caches/MacTabs/audio`. zsh does not word-split `$args`: pass key=value as separate words.
- **More FIFO words (2026-12-22):** `import a|b`, `folder <path>`, `pause`, `gamecoach`, `object <string> <cents> <sentence>`,
  `frame <jpg>`, `look dark|light`. `LEG=scroll|play|tuner|newuser` runs one part of `tests/ui.sh`; `COACH=1` adds real sessions.
- **FIFO words** (tests): `play feed note pace set record playtab leave capo game` plus tuner ones `tuner lock <n>
  coach coachoff tunerstate`; `feed` goes to the tuner when it is open. `coach` from the FIFO runs bare (no camera, no speaker).
- **Gemini Live Duplex (Live Interactions API), learned 2026-12-18:** POST `/v1beta/interactions` then
  `wss://generativelanguage.googleapis.com/v1beta/interactions/live`, first frame `{"event_type":"interaction.connect","id":…}`;
  headers `x-goog-api-key` and `api-revision: 2026-05-20` (the value in `@google/genai` 3.11.1). `speech_config` must
  be an ARRAY (`[{"voice":"Fola","language":"en-US"}]`; a flat object is a 400). Duplex takes no text once running and
  skipped a declared tool call, so app state goes in burned into the frames. Keep sending audio (zeros when idle) or
  it stalls and idles out at 60 s. `step.*` events echo our own frames: ignore. Free tier: 1 session, 5 sessions/day;
  paid $0.105/min with video. No AEC from the API: use headphones.
- **Models (2026-12-18):** OpenAI GPT-6.3 Astra is text-out only, not on the Realtime API, and its video tool reads
  recordings: fit for reviewing a take afterwards, not live. GPT-Live-1.1 hears but sees nothing. ChatGPT Plus gives no
  API credits (Pro/Business do). Google Lyria RealTime was shut down 2026-12-15; Lyria 4 (`lyria-4`, $0.10/song, no free
  tier) builds a band around an uploaded take; Magenta RealTime 3 (open weights, local, M2 Max / M3 Pro or better) can
  jam live along with audio input.

## Still open (edit in place; remove when done)

- **Bigger plan (Daniel 2026-12-18, parked behind the quick demo):** camera on the guitar that gives tabs, watches the
  fingers and hears the playing. Duplex sees 1 frame/s, too slow for note-by-note: keep the on-device ear for notes,
  add on-device hand tracking for fingers, Duplex as the coach. Hand tracking measured 2026-12-22: Apple Vision finds the
  hand every time at ~7 ms a frame and picks the right place for a heard note 96.7% of the time (sound alone 89.9%), but
  only with the frets' positions given. A fret finder now exists outside this repo (2026-12-23, `~/orch-scratch/fretboard-lab`,
  start from its HANDOVER.md): it finds and follows the neck in recorded video and, with the sound, names string, fret and
  finger. Offline Python only, nothing in the app yet; the ear is its weak link. Next: a 30 s clip of Daniel. Publish via
  the danielslater.dev portfolio + an X video.
- Waiting on Daniel from 2026-12-22: guitar test of 0.3.0, merge + tag, needle or bar meter, Ultimate Guitar importer before
  Show HN, ~20 s of sound from the speakers to test the coach without headphones (ask first).
- Waiting on Daniel from 2026-11-08: live test of the hybrid ear (card `mactabs-hybrid-ear-1108`), 10 s room recording
  (card `mactabs-room-rec-1108`), highway layout pick (Design → Highway; bake in, delete the fork), research folder
  public vs private.
- Fine-tune a small model on GuitarSet on zulzi GPU only if live chords still disappoint (onset head on strums).
- Aligner for band mixes (source separation, key/capo check).
- Ideas not started: a Lyria 4 / Magenta RealTime 3 backing band; GPT-6.3 Astra review of a recorded take.
