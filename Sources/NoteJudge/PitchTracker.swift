import Accelerate
import Foundation

/// A tuner's ear: follows the pitch of ONE sounding string to within a cent or two.
///
/// YIN (de Cheveigné & Kawahara 2002) on a sliding window: the lag at which the wave best repeats.
/// That finds the string's period even when a laptop mic has cut most of the fundamental (low E, A),
/// because the harmonics that are left all repeat at it. NoteJudge answers a different question
/// ("was the expected note struck?") and is too coarse for tuning.
public final class PitchTracker {
    public struct Reading: Equatable {
        public let hz: Double
        /// 0…1: how cleanly the window repeats at that pitch.
        public let clarity: Float
    }

    public let fs: Double
    /// Samples compared at each lag.
    public let windowSize: Int
    public let hopSize: Int
    /// Quieter than this is never a note (dBFS).
    public var minLevelDB: Float = -62
    /// A note must stand this far above the quietest moment of the last 20 s (room hum is perfectly
    /// periodic, so only its level tells it from a string). Until 20 s have been heard the room is
    /// taken to be quiet…
    public var overFloorDB: Float = 9
    /// …unless it is this loud anyway (the tuner opened onto an already ringing string).
    public var alwaysDB: Float = -35
    /// The best dip must be at least this deep, or nothing is clearly pitched.
    public var threshold: Float = 0.3

    /// Called once per hop: the steadied pitch (nil = nothing clearly pitched) and the input level in dBFS.
    public var onReading: ((Reading?, Float) -> Void)?
    public private(set) var levelDB: Float = -120
    public private(set) var floorDB: Float = -120

    private let tauMin: Int, tauMax: Int
    private var store: [Float] = []
    private var diff: [Float]
    private var levels: [Float] = []
    private var recent: [Double?] = []
    private let floorSpan: Int
    /// Raw readings the steadied one is the median of (about a quarter of a second).
    private let span = 7

    public init(sampleRate: Double, minHz: Double = 60, maxHz: Double = 1200) {
        fs = sampleRate
        windowSize = Int(0.07 * sampleRate)
        hopSize = max(1, Int(sampleRate / 44))
        tauMin = max(2, Int(sampleRate / maxHz))
        tauMax = Int(sampleRate / minHz)
        diff = [Float](repeating: 0, count: tauMax + 2)
        floorSpan = Int(20 * sampleRate) / hopSize
        levels = [-75]
        store.reserveCapacity(windowSize + tauMax + hopSize * 4)
    }

    public func process(_ input: [Float]) {
        store.append(contentsOf: input)
        let need = windowSize + tauMax + 1
        while store.count >= need {
            analyse()
            store.removeFirst(hopSize)
        }
    }

    private func analyse() {
        let n = windowSize + tauMax + 1
        var x = Array(store[0..<n])
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(n))
        var neg = -mean
        vDSP_vsadd(x, 1, &neg, &x, 1, vDSP_Length(n))
        var ms: Float = 0
        vDSP_measqv(x, 1, &ms, vDSP_Length(windowSize))
        levelDB = 10 * log10(ms + 1e-12)
        levels.append(levelDB)
        if levels.count > floorSpan { levels.removeFirst(levels.count - floorSpan) }
        floorDB = levels.min() ?? levelDB

        var raw: Double? = nil
        if levelDB >= minLevelDB && (levelDB >= floorDB + overFloorDB || levelDB >= alwaysDB) { raw = yin(x) }
        recent.append(raw)
        if recent.count > span { recent.removeFirst() }
        onReading?(steady(raw == nil ? 0 : 1 - lastDip), levelDB)
    }

    private var lastDip: Float = 1

    /// The fundamental of the window, or nil when it does not repeat cleanly.
    private func yin(_ x: [Float]) -> Double? {
        x.withUnsafeBufferPointer { p in
            for tau in 1...tauMax + 1 {
                vDSP_distancesq(p.baseAddress!, 1, p.baseAddress! + tau, 1, &diff[tau], vDSP_Length(windowSize))
            }
        }
        // Cumulative-mean normalisation: each lag against the average of the lags before it.
        var sum: Float = 0
        var norm = [Float](repeating: 1, count: tauMax + 2)
        for tau in 1...tauMax + 1 {
            sum += diff[tau]
            norm[tau] = sum > 0 ? diff[tau] * Float(tau) / sum : 1
        }
        // Every multiple of the period repeats too, and with the bass cut away so, nearly, does a fraction of
        // it. So: the first lag about as good as the best one. The cleaner the sound, the stricter "about"
        // (set on real playing, tools/tuner-bench.py: low strings want it strict, high ones loose).
        var low: Float = 1
        for t in tauMin...tauMax { low = min(low, norm[t]) }
        guard low < threshold else { return nil }
        var best = tauMin
        while norm[best] > low * 1.5 + 0.06 { best += 1 }
        while best + 1 <= tauMax && norm[best + 1] < norm[best] { best += 1 }
        guard best > tauMin, best < tauMax else { return nil }
        lastDip = norm[best]
        // Parabola through the dip and its neighbours: the period to a fraction of a sample.
        let a = norm[best - 1], b = norm[best], c = norm[best + 1]
        let den = a - 2 * b + c
        let shift = abs(den) > 1e-9 ? max(-1, min(1, 0.5 * (a - c) / den)) : 0
        return fs / (Double(best) + Double(shift))
    }

    /// The median of the recent readings, once most of them agree (a pluck's first instants and the
    /// odd octave slip are left out).
    private func steady(_ clarity: Float) -> Reading? {
        let valid = recent.compactMap { $0 }
        guard valid.count >= (span + 1) / 2, recent.last ?? nil != nil else { return nil }
        let mid = valid.sorted()[valid.count / 2]
        let near = valid.filter { abs(1200 * log2($0 / mid)) < 80 }
        guard near.count >= (span + 1) / 2 else { return nil }
        return Reading(hz: near.sorted()[near.count / 2], clarity: clarity)
    }

    /// Fractional MIDI note number of a frequency (69 = A4 = 440 Hz).
    public static func semitones(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }
    /// How far `hz` sits from an equal-tempered note, in cents (+ = sharp).
    public static func cents(_ hz: Double, from midi: Int) -> Double { 100 * (semitones(hz) - Double(midi)) }
}
