#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy<2.3", "scipy", "soundfile"]
# ///
"""The tuner against real guitar playing (GuitarSet, CC BY 4.0).

  tools/tuner-bench.py <folder with <take>_mic.wav + <take>.jams>

For every stretch of 0.6 s or more where one string sounds alone and holds steady, the tuner's readings are compared with the pitch
GuitarSet measured on that string's own pickup. Each take is heard twice: as recorded, and as a
laptop mic in a room hears it (guitarset-bench.py's simulation: bass cut, room, hum, hiss).
"""
import importlib.util, json, subprocess, sys, tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
import numpy as np, soundfile as sf
from scipy import signal
REPO = Path(__file__).resolve().parent.parent
sp = importlib.util.spec_from_file_location("gb", REPO / "tools/guitarset-bench.py"); gb = importlib.util.module_from_spec(sp); sp.loader.exec_module(gb)
SETTLE = 0.35    # after the pluck: the tuner's window and its median have moved past the attack

def notes(jams):
    j = json.loads(Path(jams).read_text()); N, C = [], {}
    for a in j["annotations"]:
        s = a.get("annotation_metadata", {}).get("data_source")
        if a["namespace"] == "note_midi": N += [(o["time"], o["time"] + o["duration"], int(s), o["value"]) for o in a["data"]]
        if a["namespace"] == "pitch_contour":
            d = a["data"]; rows = zip(d["time"], d["value"]) if isinstance(d, dict) else ((o["time"], o["value"]) for o in d)
            C[int(s)] = np.array([(t, v["frequency"]) for t, v in rows if v["voiced"] and v["frequency"] > 0]).reshape(-1, 2)
    out = []
    for on, off, s, m in sorted(N):
        # The longest stretch of this note with no other string sounding (0.15 s after the last one stopped).
        others = sorted((a, b + 0.15) for a, b, s2, _ in N if s2 != s and b + 0.15 > on and a < off)
        best, t = (0, 0), on
        for a, b in others + [(off, off)]:
            if a - t > best[1] - best[0]: best = (t, a)
            t = max(t, b)
        lo, hi = best
        if hi - max(lo, on + 0.0) < 0.6: continue
        c = C.get(s, np.zeros((0, 2))); c = c[(c[:, 0] > max(lo, on + 0.2)) & (c[:, 0] < hi)][:, 1] if len(c) else []
        if len(c) < 5: continue
        st = 69 + 12 * np.log2(c / 440)
        if np.std(st) > 0.12 or abs(np.median(st) - m) > 1: continue          # a bend, vibrato, or a doubtful label
        out.append((lo, hi, s, float(np.median(st))))
    return out

def one(wav):
    wav = Path(wav); name = wav.name[: -len("_mic.wav")]; ns = notes(wav.with_name(name + ".jams")); rows = []
    x, fs = sf.read(wav, dtype="float64"); x = x if x.ndim == 1 else x.mean(1); x = signal.resample_poly(x, gb.FS, fs)
    for kind in ("as recorded", "laptop mic"):
        y = gb.laptop(x, name)[0] if kind == "laptop mic" else x * 10 ** ((-30 - np.percentile(gb.rms_db(x), 95)) / 20)
        with tempfile.NamedTemporaryFile(suffix=".wav") as f:
            sf.write(f.name, np.clip(y, -1, 1).astype(np.float32), gb.FS, subtype="PCM_16")
            r = np.loadtxt(subprocess.run([str(gb.BENCH), "track", f.name], capture_output=True, text=True, check=True).stdout.splitlines()).reshape(-1, 3)
        for on, off, s, true in ns:
            q = r[(r[:, 0] >= on) & (r[:, 0] <= off)]; w = q[q[:, 0] >= on + SETTLE]; got = w[w[:, 1] > 0]
            if len(w) < 5: continue
            e = 100 * (69 + 12 * np.log2(got[:, 1] / 440) - true) if len(got) else np.array([])
            allq = q[q[:, 1] > 0]; ok = allq[abs(100 * (69 + 12 * np.log2(allq[:, 1] / 440) - true)) < 20] if len(allq) else []
            rows.append(dict(take=name, kind=kind, string=6 - s, open=abs(true - gb.OPEN[s]) < .5, true=true, on=on, shown=len(got) / len(w),
                             err=float(np.median(e)) if len(e) else None, wrong=float(np.mean(abs(e) > 50)) if len(e) else None,
                             wobble=float(np.percentile(e, 90) - np.percentile(e, 10)) if len(e) else None, first=float(ok[0, 0] - on) if len(ok) else None))
    return rows

if __name__ == "__main__":
    wavs = sorted(Path(sys.argv[1]).glob("*_mic.wav"))
    with ProcessPoolExecutor(3) as ex: R = [r for rs in ex.map(one, wavs) for r in rs]
    Path(sys.argv[1], "tuner.json").write_text(json.dumps(R))
    print(f"{len(wavs)} takes, {len(R) // 2} clean single notes, {len({w.name[:2] for w in wavs})} players")
    print(f"{'':34s}{'notes':>6} {'read':>6} {'right note':>11} {'off by, median':>15} {'90% within':>11} {'wobble':>7} {'first right':>12}")
    def line(label, rs):
        if not any(r["err"] is not None and abs(r["err"]) <= 50 for r in rs): print(f"{label:34s}{len(rs):6d}   none right" if rs else f"{label:34s}     0"); return
        got = [r for r in rs if r["err"] is not None]; good = [r for r in got if abs(r["err"]) <= 50]; ae = [abs(r["err"]) for r in good]
        print(f"{label:34s}{len(rs):6d} {100 * len(got) / len(rs):5.0f}% {100 * len(good) / len(got):10.1f}% {np.median(ae):13.1f} c {np.percentile(ae, 90):9.1f} c {np.median([r['wobble'] for r in good]):5.1f} c {np.median([r['first'] for r in good if r['first']]):10.2f} s")
    for kind in ("as recorded", "laptop mic"):
        K = [r for r in R if r["kind"] == kind]; line(kind, K)
        for s, n in zip((6, 5, 4, 3, 2, 1), ("low E", "A", "D", "G", "B", "high e")): line(f"    string {s} ({n})", [r for r in K if r["string"] == s])
        line("    open strings only", [r for r in K if r["open"]])
    bad = [r for r in R if r["err"] is not None and abs(r["err"]) > 50]
    print("wrong notes:", [(r["take"], r["kind"], r["string"], round(r["on"], 1), round(r["true"], 1), round(r["err"])) for r in bad][:20])
