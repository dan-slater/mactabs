import AVFoundation
import SwiftUI
import NoteJudge

/// The mic (or a file, for tests) as mono float blocks on one serial queue.
final class AudioFeed {
    /// Called on `q` with a block of samples and their rate.
    var onBlock: (([Float], Double) -> Void)?
    let q = DispatchQueue(label: "mactabs.tuner", qos: .userInteractive)
    private var engine: AVAudioEngine?
    /// A file feed runs only while this is still its own number.
    private var gen = 0

    func startMic() -> String? {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { return "no microphone input" }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let self, let ch = buf.floatChannelData else { return }
            let n = Int(buf.frameLength), chans = Int(fmt.channelCount)
            var x = [Float](repeating: 0, count: n)
            for c in 0..<chans { let p = ch[c]; for i in 0..<n { x[i] += p[i] / Float(chans) } }
            self.q.async { self.onBlock?(x, fmt.sampleRate) }
        }
        do { engine.prepare(); try engine.start() } catch { return "mic failed: \(error.localizedDescription)" }
        self.engine = engine
        return nil
    }

    /// Play a file in at real-time pace (tests: no microphone needed).
    func startFile(_ url: URL) -> String? {
        stop()
        guard let file = try? AVAudioFile(forReading: url) else { return "cannot read \(url.lastPathComponent)" }
        let fmt = file.processingFormat
        gen += 1
        let mine = gen
        Thread.detachNewThread { [weak self] in
            let chunk: AVAudioFrameCount = 1024
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return }
            let start = Listener.now()
            var done = 0
            while let self, self.gen == mine, (try? file.read(into: buf, frameCount: chunk)) != nil, buf.frameLength > 0 {
                let n = Int(buf.frameLength), chans = Int(fmt.channelCount)
                var x = [Float](repeating: 0, count: n)
                for c in 0..<chans { let p = buf.floatChannelData![c]; for i in 0..<n { x[i] += p[i] / Float(chans) } }
                done += n
                let wait = start + Double(done) / fmt.sampleRate - Listener.now()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                self.q.async { self.onBlock?(x, fmt.sampleRate) }
            }
        }
        return nil
    }

    func stop() {
        gen += 1
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil
    }
}

/// What the tuner's meter shows. Apart from `Tuner` so that only the tuner pane redraws with it:
/// published from `Tuner` itself, 44 readings a second laid out the whole app each time (40% of a core).
final class TunerReadout: ObservableObject {
    struct Shown: Equatable {
        var reading: Tuner.Reading?
        var live = false
        /// Whole dB: finer steps are not visible.
        var level: Float = -120
    }
    @Published fileprivate(set) var now = Shown()
    /// Times a second at most; the needle's own animation fills in between.
    fileprivate static let rate = 15.0
}

/// The tuner: one string at a time, heard through the mic and read to the cent on the Mac.
/// Nothing leaves the Mac unless the voice coach (`Coach`) is switched on.
@MainActor
final class Tuner: ObservableObject {
    struct Reading: Equatable {
        /// 1 = the highest string … 6 = the lowest.
        let string: Int
        /// + = sharp.
        let cents: Double
        let hz: Double
    }

    /// Cents either side that count as in tune.
    static let close = 4.0

    @Published private(set) var open = false
    private(set) var reading: Reading?
    /// The reading is of a string sounding now (false: the last one, held for a moment).
    private(set) var live = false
    private(set) var level: Float = -120
    /// The same three for the screen, at the screen's pace.
    let readout = TunerReadout()
    private var shownAt = 0.0
    @Published private(set) var tuned: Set<Int> = []
    /// Tune this string whatever is heard (click a string, or 1–6); nil picks the nearest.
    @Published var locked: Int?
    @Published private(set) var micOn = false
    @Published var message = ""
    /// Open-string notes, highest string first.
    @Published private(set) var strings = Chart.openStrings
    @Published private(set) var tuning = "EADGBE"

    /// Runs before the tuner opens (voice commands and play mode give up the mic).
    var beforeStart: (() -> Void)?
    let coach = Coach()

    private let feed = AudioFeed()
    private var tracker: PitchTracker?
    private var lastHeard = 0.0
    private var closeSince: [Int: Double] = [:]

    init() {
        feed.onBlock = { [weak self] x, rate in
            guard let self else { return }
            // On the feed's queue: the tracker lives here.
            if self.tracker?.fs != rate {
                let t = PitchTracker(sampleRate: rate)
                t.onReading = { [weak self] r, level in
                    DispatchQueue.main.async { self?.heard(r?.hz, level: level) }
                }
                self.tracker = t
            }
            self.tracker?.process(x)
            self.coach.mic(x, rate: rate)
        }
        coach.strip = { [weak self] in self?.strip ?? [] }
        coach.stripColour = { [weak self] in self?.stripColour ?? .black }
        coach.objection = { [weak self] said in
            guard let self, let r = self.reading, self.live else { return nil }
            return Self.objection(to: said, string: r.string, cents: r.cents)
        }
    }

    // MARK: control

    func start(tuning: String?, mic: Bool) {
        beforeStart?()
        strings = Chart.openStrings(tuning)
        self.tuning = (tuning ?? "").isEmpty ? "EADGBE" : tuning!
        reading = nil; live = false; tuned = []; locked = nil; closeSince = [:]; message = ""
        show(now: Listener.now(), force: true)
        open = true
        guard mic else { return }
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            Task { @MainActor in
                guard self.open else { return }
                guard ok else { self.message = "mic not authorised (System Settings → Privacy → Microphone)"; return }
                if let err = self.feed.startMic() { self.message = err } else { self.micOn = true }
            }
        }
    }

    func stop() {
        coach.stop()
        feed.stop()
        feed.q.async { self.tracker = nil }
        micOn = false
        open = false
    }

    /// Test hook: a recording instead of the mic.
    func feed(_ url: URL) {
        if let err = feed.startFile(url) { message = err }
    }

    func lock(_ string: Int) {
        guard (1...strings.count).contains(string) else { return }
        locked = locked == string ? nil : string
    }

    // MARK: readings

    private func heard(_ hz: Double?, level: Float) {
        guard open else { return }
        self.level = level
        let now = Listener.now(), wasLive = live
        defer { show(now: now, force: live != wasLive) }
        guard let hz else {
            live = false
            closeSince = [:]
            if now - lastHeard > 1.5, reading != nil { reading = nil }
            return
        }
        let semis = PitchTracker.semitones(hz)
        let s = locked ?? (strings.indices.min { abs(semis - Double(strings[$0])) < abs(semis - Double(strings[$1])) }! + 1)
        let cents = PitchTracker.cents(hz, from: strings[s - 1])
        reading = Reading(string: s, cents: cents, hz: hz)
        live = true
        lastHeard = now
        if abs(cents) <= Self.close {
            // Held in tune for half a second: ticked.
            if let since = closeSince[s] {
                if now - since >= 0.5, tuned.insert(s).inserted {
                    let left = (1...strings.count).filter { !tuned.contains($0) }.max()
                    coach.whisper("Tuner. String \(s) is in tune. Finished. " + (left.map { "Next is string \($0)." } ?? "All strings are in tune."))
                }
            } else { closeSince = [s: now] }
        } else {
            closeSince = [:]
            if abs(cents) > 12 { tuned.remove(s) }
        }
    }

    private func show(now: Double, force: Bool) {
        guard force || now - shownAt >= 1 / TunerReadout.rate else { return }
        let next = TunerReadout.Shown(reading: reading, live: live, level: level.isFinite ? level.rounded() : -120)
        guard next != readout.now else { return }
        shownAt = now
        readout.now = next
    }

    // MARK: words

    /// "low E", "A", … "high E": the open note, with low/high where two strings share a letter.
    func name(_ string: Int) -> String {
        let letter = String(NoteJudge.name(strings[string - 1]).prefix { !$0.isNumber && $0 != "-" })
        let same = strings.indices.filter { String(NoteJudge.name(strings[$0]).prefix { !$0.isNumber && $0 != "-" }) == letter }
        guard same.count > 1 else { return letter }
        return (string - 1 == same.first ? "high " : string - 1 == same.last ? "low " : "") + letter
    }

    func letter(_ string: Int) -> String { String(NoteJudge.name(strings[string - 1]).prefix { !$0.isNumber && $0 != "-" }) }

    static func verdict(_ cents: Double) -> String {
        if abs(cents) <= close { return "IN TUNE" }
        let way = cents < 0 ? "FLAT" : "SHARP"
        if abs(cents) >= 150 { return String(format: "about %.0f semitones %@", abs(cents) / 100, way) }
        return String(format: "%.0f cents %@", abs(cents), way)
    }

    /// How far to turn the peg, in words. A full turn of a guitar's peg moves a string roughly two
    /// (high E) to four (low E) semitones, so the coach is never left to guess it from the cents.
    static func turn(_ cents: Double) -> String {
        let way = cents < 0 ? "tighten" : "loosen"
        switch abs(cents) {
        case ...close: return "STOP, leave this string alone"
        case ...10: return "\(way) a hair, barely move the peg"
        case ...25: return "\(way) just a touch"
        case ...60: return "\(way) a little, less than a quarter turn"
        case ..<150: return "\(way) about a quarter turn, then pluck"
        default: return "\(way) slowly, plucking as you go"
        }
    }

    /// The line that replaces a coach's sentence which goes against the reading: more turning on a string
    /// that is in tune, or turning it the wrong way. Nil when the sentence is fine.
    static func objection(to said: String, string: Int, cents: Double) -> String? {
        let t = said.lowercased()
        let numbers = ["one", "two", "three", "four", "five", "six"], order = ["first", "second", "third", "fourth", "fifth", "sixth"]
        // About another string: not this reading's business.
        for k in 1...6 where k != string {
            if t.contains("string \(numbers[k - 1])") || t.contains("string \(k)") || t.contains("\(order[k - 1]) string") { return nil }
        }
        func has(_ w: [String]) -> Bool { w.contains(where: t.contains) }
        let up = has(["flat", "tighten", "too low"]), down = has(["sharp", "loosen", "too high"])
        if abs(cents) <= close {
            guard up || down || has(["keep turning", "bit more", "little more"]), !has(["in tune", "not flat", "not sharp", "no longer", "was flat", "was sharp"]) else { return nil }
            return "String \(string) is in tune. Stop there."
        }
        if cents < 0, down, !up { return "String \(string) is flat: tighten it." }
        if cents > 0, up, !down { return "String \(string) is sharp: loosen it." }
        return nil
    }

    /// The colour behind the strip: green in tune, red not yet, black when nothing sounds. The coach once
    /// went on calling an in-tune string flat from the words alone, and over-tightening snaps strings.
    var stripColour: NSColor {
        guard let r = reading, live else { return .black }
        return abs(r.cents) <= Self.close ? NSColor(red: 0, green: 0.45, blue: 0.12, alpha: 1) : NSColor(red: 0.55, green: 0.05, blue: 0.05, alpha: 1)
    }

    /// What the coach is shown at the top of each camera frame: the exact reading, what to do
    /// about it, then progress. Each line must fit `Camera.stripChars`.
    var strip: [String] {
        var one = "TUNER  waiting for a string"
        var act = "ADVICE none yet"
        if let r = reading, live {
            one = "TUNER  string \(r.string): \(Self.verdict(r.cents))"
            act = "ADVICE \(Self.turn(r.cents))"
        }
        let all = Array((1...strings.count).reversed())
        let done = all.filter(tuned.contains), left = all.filter { !tuned.contains($0) }
        let two = left.isEmpty ? "all \(all.count) strings in tune"
            : "in tune: \(done.isEmpty ? "none yet" : done.map(String.init).joined(separator: " "))   still to do: \(left.map(String.init).joined(separator: " "))"
        return [one, act, two]
    }

    /// One JSON line for the test harness.
    func stateJSON() -> String {
        var o: [String: Any] = [
            "open": open, "live": live, "mic": micOn, "level": level.isFinite ? Double(level) : -120,
            "tuned": tuned.sorted(), "locked": locked ?? 0, "tuning": tuning, "strip": strip, "message": message,
            "coach": coach.stateName, "caption": coach.caption, "said": coach.said,
            "spoken": coach.spoken, "cutOff": coach.cutOff, "frames": coach.framesSent,
            "speechBytes": coach.speechBytes, "coachSeconds": coach.seconds,
        ]
        if let r = reading { o["string"] = r.string; o["note"] = name(r.string); o["cents"] = r.cents; o["hz"] = r.hz }
        let d = (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
        return String(decoding: d, as: UTF8.self)
    }
}

// MARK: - the view

struct TunerView: View {
    @ObservedObject var tuner: Tuner
    @ObservedObject var readout: TunerReadout
    @ObservedObject var coach: Coach
    @AppStorage("design.tunerMeter") private var meter: TunerMeter = .needle
    @State private var showDesign = false

    private var cents: Double? { readout.now.reading?.cents }
    private var good: Bool { (cents.map { abs($0) <= Tuner.close } ?? false) }
    private var ink: Color { readout.now.reading == nil ? .secondary : good ? .green : .primary }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 28) {
                if coach.state != .off { CoachPane(coach: coach, strip: tuner.strip) }
                dial.frame(maxWidth: 520)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            hud
        }
        .background(Color(nsColor: .textBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showDesign.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                    .help("Design options (⌘,)")
                    .popover(isPresented: $showDesign, arrowEdge: .bottom) { DesignPanel() }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Tuner").font(.title2.weight(.semibold))
            Text(tuner.tuning).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .help("The open song's tuning")
            Spacer()
            Button { coach.toggle() } label: {
                switch coach.state {
                case .off: Label("Coach", systemImage: "person.wave.2")
                case .connecting: Label("Connecting…", systemImage: "person.wave.2")
                case .live: Label(String(format: "Coach on · %d:%02d", coach.seconds / 60, coach.seconds % 60), systemImage: "person.wave.2.fill")
                case .failed: Label("Coach", systemImage: "exclamationmark.triangle")
                }
            }
            .help("Voice coach (k): sends this mic and the camera to Google's Gemini Live while it is on")
            Button { tuner.stop() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Leave the tuner (esc)")
        }
        .padding(.horizontal, 24).padding(.vertical, 10)
    }

    private var dial: some View {
        VStack(spacing: 18) {
            VStack(spacing: 2) {
                Text(readout.now.reading.map { tuner.letter($0.string) } ?? "–")
                    .font(.system(size: 110, weight: .bold, design: .rounded)).foregroundStyle(ink)
                    .opacity(readout.now.live || readout.now.reading == nil ? 1 : 0.45)
                Text(readout.now.reading.map { "string \($0.string) · \(tuner.name($0.string)) · " + String(format: "%.1f Hz", $0.hz) } ?? "pluck a string")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Group {
                switch meter {
                case .needle: NeedleMeter(cents: cents, good: good)
                case .bar: BarMeter(cents: cents, good: good)
                }
            }
            .opacity(readout.now.live || readout.now.reading == nil ? 1 : 0.45)
            Text(words).font(.title3.weight(.medium)).foregroundStyle(ink).monospacedDigit()
            pills
        }
    }

    private var words: String {
        guard let c = cents else { return " " }
        if good { return "in tune" }
        if abs(c) >= 150 { return String(format: "about %.0f semitones %@", abs(c) / 100, c < 0 ? "flat · tighten" : "sharp · loosen") }
        return String(format: "%+.0f¢ %@", c, c < 0 ? "flat · tighten" : "sharp · loosen")
    }

    /// The six strings, lowest on the left as they lie under the hand; a tick once in tune.
    private var pills: some View {
        HStack(spacing: 10) {
            ForEach(Array((1...tuner.strings.count).reversed()), id: \.self) { s in
                let on = readout.now.reading?.string == s, done = tuner.tuned.contains(s)
                Button { tuner.lock(s) } label: {
                    VStack(spacing: 3) {
                        Text(tuner.letter(s)).font(.system(size: 20, weight: .semibold, design: .rounded))
                        Image(systemName: tuner.locked == s ? "lock.fill" : done ? "checkmark" : "circle")
                            .font(.system(size: 10, weight: .bold)).opacity(tuner.locked == s || done ? 1 : 0.25)
                    }
                    .frame(width: 52, height: 54)
                    .foregroundStyle(done ? Color.green : on ? Color.primary : Color.secondary)
                    .background((done ? Color.green : Color.primary).opacity(on ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? (done ? Color.green : Color.primary.opacity(0.6)) : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help("String \(s) (\(tuner.name(s))). Click or press \(s) to tune only this string.")
            }
        }
    }

    private var hud: some View {
        HStack(spacing: 16) {
            if tuner.micOn {
                HStack(spacing: 6) {
                    Image(systemName: "mic.fill").foregroundStyle(.red)
                    let v = CGFloat(min(1, max(0, (Double(readout.now.level) + 70) / 60)))
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(width: 60, height: 6)
                        Capsule().fill(v > 0.9 ? Color.orange : Color.green).frame(width: 60 * v, height: 6)
                    }
                }
            } else {
                Label("no mic", systemImage: "mic.slash").foregroundStyle(.secondary)
            }
            Text("\(tuner.tuned.count) of \(tuner.strings.count) in tune").foregroundStyle(tuner.tuned.count == tuner.strings.count ? .green : .secondary)
            if !tuner.message.isEmpty { Text(tuner.message).foregroundStyle(.orange) }
            if case .failed(let why) = coach.state { Text(why).foregroundStyle(.orange).lineLimit(2) }
            Spacer()
            Text("1–6 one string · k coach · esc").foregroundStyle(.tertiary)
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(12)
    }
}

/// A half-dial: 50 cents flat on the left, 50 sharp on the right, in tune straight up.
struct NeedleMeter: View {
    let cents: Double?
    let good: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height - 6), r = min(size.width / 2, size.height) - 14
                func at(_ cents: Double, _ radius: CGFloat) -> CGPoint {
                    let a = Angle.degrees(-90 + cents * 1.2).radians
                    return CGPoint(x: c.x + CGFloat(cos(a)) * radius, y: c.y + CGFloat(sin(a)) * radius)
                }
                var zone = Path()
                zone.addArc(center: c, radius: r - 5, startAngle: .degrees(-90 - Tuner.close * 1.2), endAngle: .degrees(-90 + Tuner.close * 1.2), clockwise: false)
                ctx.stroke(zone, with: .color(.green.opacity(good ? 0.9 : 0.45)), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                for t in stride(from: -50.0, through: 50, by: 5) {
                    let major = Int(t) % 10 == 0
                    ctx.stroke(Path { $0.move(to: at(t, r - (major ? 16 : 9))); $0.addLine(to: at(t, r)) },
                               with: .color(.secondary.opacity(major ? 0.7 : 0.35)), lineWidth: major ? 2 : 1)
                }
                for (t, label) in [(-50.0, "♭"), (50.0, "♯")] {
                    ctx.draw(Text(label).font(.system(size: 17, weight: .semibold)).foregroundColor(.secondary), at: at(t, r + 12))
                }
            }
            if let cents {
                Capsule().fill(good ? Color.green : Color.primary)
                    .frame(width: 4, height: 132)
                    .rotationEffect(.degrees(max(-50, min(50, cents)) * 1.2), anchor: .bottom)
                    .offset(y: -6)
                    .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.8), value: cents)
            }
            Circle().fill(good ? Color.green : Color.primary).frame(width: 14, height: 14).offset(y: 1)
        }
        .frame(width: 380, height: 170)
    }
}

/// The same reading as a straight track with a marker.
struct BarMeter: View {
    let cents: Double?
    let good: Bool

    var body: some View {
        let w: CGFloat = 420
        ZStack {
            Capsule().fill(.quaternary).frame(width: w, height: 10)
            Capsule().fill(Color.green.opacity(good ? 0.9 : 0.45)).frame(width: w * CGFloat(Tuner.close * 2 / 100), height: 10)
            ForEach([-50, -25, 25, 50], id: \.self) { t in
                Rectangle().fill(.secondary.opacity(0.5)).frame(width: 1.5, height: 18).offset(x: w * CGFloat(t) / 100)
            }
            if let cents {
                Circle().fill(good ? Color.green : Color.primary).frame(width: 26, height: 26)
                    .offset(x: w * CGFloat(max(-50, min(50, cents))) / 100)
                    .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.8), value: cents)
            }
            HStack { Text("♭"); Spacer(); Text("♯") }.font(.system(size: 17, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: w + 50)
        }
        .frame(width: w + 60, height: 60)
    }
}
