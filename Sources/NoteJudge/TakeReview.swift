import Foundation

public extension Chart.Step {
    /// The frets as guitarists write them, low E first: "x32010" ("x-10-12-12-x-x" from fret 10 up).
    var shape: String {
        let frets = (1...6).reversed().map { s in notes.first { $0.string == s }.map { String($0.fret) } ?? "x" }
        return frets.joined(separator: frets.contains { $0.count > 1 } ? "-" : "")
    }

    /// "C", "Am7", "D/F#" when the notes spell a chord people name; nil otherwise.
    var chordName: String? {
        let table: [(Set<Int>, String)] = [
            ([0, 4, 7], ""), ([0, 3, 7], "m"), ([0, 4, 7, 10], "7"), ([0, 3, 7, 10], "m7"), ([0, 4, 7, 11], "maj7"),
            ([0, 4, 10], "7"), ([0, 3, 10], "m7"), ([0, 4, 11], "maj7"), ([0, 2, 4, 7], "add9"), ([0, 5, 7], "sus4"),
            ([0, 2, 7], "sus2"), ([0, 4, 7, 9], "6"), ([0, 3, 7, 9], "m6"), ([0, 3, 6], "dim"), ([0, 3, 6, 10], "m7b5"), ([0, 7], "5"),
        ]
        guard let bass = pitches.min(), notes.count >= 2 else { return nil }
        func letter(_ pc: Int) -> String { ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"][pc % 12] }
        let pcs = Set(pitches.map { $0 % 12 })
        for root in [bass % 12] + pcs.subtracting([bass % 12]).sorted() {
            let shape = Set(pcs.map { ($0 - root + 12) % 12 })
            if let hit = table.first(where: { $0.0 == shape }) {
                return letter(root) + hit.1 + (root == bass % 12 ? "" : "/" + letter(bass))
            }
        }
        return nil
    }

    /// What to call this step out loud: a chord with its shape, or each note with where it is.
    var spoken: String {
        if notes.count >= 3 { return (chordName.map { "\($0) " } ?? "chord ") + "(\(shape))" }
        return notes.sorted { $0.midi < $1.midi }.map {
            "\(NoteJudge.name($0.midi)) (string \($0.string), \($0.fret == 0 ? "open" : "fret \($0.fret)"))"
        }.joined(separator: " + ")
    }
}

/// What a wait-mode take shows about the playing: where the song had to stand still.
///
/// It reports waiting time and never "you played X wrong": the ear misses some good plucks
/// (about one chord in four on the first strum), so a wait can be the app's fault too.
public struct TakeReview: Equatable {
    /// One step as it was played.
    public struct Played: Equatable {
        public let step: Int
        /// Seconds the song stood still before this step passed (0 = in time).
        public let late: Double
        /// Separate plucks heard while it stood still, the one that passed included.
        public let tries: Int
        public init(step: Int, late: Double, tries: Int) { self.step = step; self.late = late; self.tries = tries }
    }
    /// A shape that held the song up, all its appearances together.
    public struct Spot: Equatable {
        public let what: String
        /// 1-based step where it first held the song up.
        public let first: Int
        public let times: Int, slow: Int
        /// Median wait over the times it was slow.
        public let wait: Double
        public let tries: Int
    }

    /// Up to this late still counts as in time (it includes the ~0.1 s the ear takes).
    public static let inTime = 0.6
    /// A wait worth mentioning.
    public static let slow = 1.2
    /// Longer than this with hardly a pluck, the player stopped to do something else. With plucks they were stuck.
    public static let away = 20.0
    static func leftIt(_ p: Played) -> Bool { p.late > away && p.tries < 4 }

    public let title: String
    public let total: Int, played: Int, clean: Int, breaks: Int
    public let spots: [Spot]

    /// Nil until there is enough to say something about.
    public init?(chart: Chart, played: [Played]) {
        let real = played.filter { chart.steps.indices.contains($0.step) }
        guard real.count >= 4 else { return nil }
        title = chart.title
        total = chart.steps.count
        self.played = real.count
        breaks = real.filter(Self.leftIt).count
        clean = real.filter { $0.late <= Self.inTime }.count
        var byShape: [String: [Played]] = [:]
        for p in real where !Self.leftIt(p) { byShape[chart.steps[p.step].shape, default: []].append(p) }
        spots = byShape.values.compactMap { all -> (Double, Spot)? in
            let slow = all.filter { $0.late >= Self.slow }.sorted { $0.step < $1.step }
            guard let first = slow.first else { return nil }
            let waits = slow.map(\.late).sorted()
            return (waits.reduce(0, +), Spot(what: chart.steps[first.step].spoken, first: first.step + 1, times: all.count, slow: slow.count,
                                             wait: waits[waits.count / 2], tries: slow.map(\.tries).sorted()[slow.count / 2]))
        }
        .sorted { ($0.0, $1.1.first) > ($1.0, $0.1.first) }   // most time lost first
        .prefix(3).map(\.1)
    }

    public var headline: String {
        "\(played) of \(total) played, \(clean) in time" + (breaks > 0 ? ", \(breaks) long stop\(breaks == 1 ? "" : "s")" : "")
    }

    public static func line(_ s: Spot) -> String {
        let often = s.times == 1 ? "" : s.slow == s.times ? ", all \(s.times) times" : ", \(s.slow) of \(s.times) times"
        return "\(s.what): waited \(String(format: "%.1f", s.wait)) s\(often)" + (s.tries >= 3 ? ", about \(s.tries) tries" : "") + " (first at \(s.first))"
    }

    /// The card's lines, and the facts the voice coach gets.
    public var lines: [String] {
        if !spots.isEmpty { return spots.map(Self.line) }
        return [clean + breaks == played && breaks * 2 < played ? "Nothing held you up." : "No one place stood out."]
    }
}
