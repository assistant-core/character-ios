import Foundation

/// Continuous mouth pose. Continuous parameters blend smoothly where discrete
/// visemes pop, and they map onto any rig (SDF face, blend shapes).
public struct MouthShape: Sendable, Equatable {
    /// Jaw opening, 0 closed ... 1 wide open.
    public var open: Float
    /// Lip shape, -1 rounded (u, o) ... 0 neutral ... 1 spread (i, e).
    public var spread: Float
    /// Teeth showing with lips apart but jaw nearly closed (s, x, ch), 0...1.
    public var teeth: Float
    /// Loudness of the audio itself, 0...1; drives emphasis and head motion.
    public var energy: Float
    /// Echo reference: RMS of the audio being played, 0...1 full scale.
    public var rms: Float

    public init(open: Float = 0, spread: Float = 0, teeth: Float = 0, energy: Float = 0, rms: Float = 0) {
        self.open = open
        self.spread = spread
        self.teeth = teeth
        self.energy = energy
        self.rms = rms
    }

    public static let rest = MouthShape()

    func mixed(with other: MouthShape, _ u: Float) -> MouthShape {
        MouthShape(
            open: open + (other.open - open) * u,
            spread: spread + (other.spread - spread) * u,
            teeth: teeth + (other.teeth - teeth) * u,
            energy: energy + (other.energy - energy) * u,
            rms: rms + (other.rms - rms) * u)
    }
}

/// Maps acoustic frames to mouth shapes with speaker adaptation.
///
/// Loudness is normalized against a decaying peak (automatic gain), and F2 is
/// centred on the running mean of the current voice, so a high female voice
/// and a low male voice both get the full spread...round range.
public final class MouthMapper {
    private var peakDB: Double = -18
    private var f2Mean: Double = 1500
    private var f1Mean: Double = 550
    private var previous = MouthShape.rest

    public init() {}

    public func reset() {
        previous = .rest
    }

    public func map(_ frame: SpeechFrame) -> MouthShape {
        let db = 20 * log10(Double(frame.rms) + 1e-9)
        // Peak follower: instant attack, ~6 dB/s release over 10 ms hops.
        peakDB = max(db, peakDB - 0.06, -40)
        let floorDB = peakDB - 30
        let energy = clamp01((db - floorDB) / (peakDB - floorDB))

        let voiced = clamp01((Double(frame.voicing) - 0.35) / 0.4)
        let hasFormants = frame.f1 > 0 && voiced > 0.2 && energy > 0.25
        if hasFormants {
            f1Mean += 0.02 * (frame.f1 - f1Mean)
            if frame.f2 > 0 { f2Mean += 0.02 * (frame.f2 - f2Mean) }
        }

        var open: Double
        var spread = 0.0
        if hasFormants {
            // F1 relative to the voice: low F1 (i, u) opens less than high F1 (a).
            let f1n = clamp01(0.5 + (frame.f1 - f1Mean) / (f1Mean * 0.9))
            open = pow(energy, 1.15) * (0.3 + 0.7 * f1n)
            // A merged F1/F2 (no separate F2 peak) means a back, rounded vowel.
            let f2 = frame.f2 > 0 ? frame.f2 : frame.f1 + 350
            spread = min(1, max(-1, (f2 - f2Mean) / (f2Mean * 0.32)))
            // Wide open vowels flatten the lips whatever F2 says.
            spread *= 1 - 0.5 * f1n
        } else {
            open = pow(energy, 1.4) * 0.35
        }
        // Hiss without voicing: teeth together, lips apart.
        let hiss = clamp01((Double(frame.hf) - 0.35) / 0.35) * (1 - voiced) * clamp01(energy * 1.6)
        open *= 1 - 0.6 * hiss
        if energy < 0.08 { open = 0 }

        let raw = MouthShape(open: Float(clamp01(open)), spread: Float(spread), teeth: Float(hiss), energy: Float(energy), rms: frame.rms)
        previous = smooth(previous, raw)
        return previous
    }
}

/// Fast attack, slower release, like real articulators.
private func smooth(_ a: MouthShape, _ b: MouthShape) -> MouthShape {
    func follow(_ x: Float, _ y: Float, _ attack: Float, _ release: Float) -> Float {
        x + (y - x) * (y > x ? attack : release)
    }
    return MouthShape(
        open: follow(a.open, b.open, 0.65, 0.35),
        spread: follow(a.spread, b.spread, 0.3, 0.3),
        teeth: follow(a.teeth, b.teeth, 0.5, 0.3),
        energy: follow(a.energy, b.energy, 0.6, 0.25),
        rms: b.rms)
}

@inline(__always) private func clamp01(_ x: Double) -> Double { x < 0 ? 0 : x > 1 ? 1 : x }

/// Mouth keyframes on the playback clock.
///
/// Audio is analyzed when it arrives, before it plays, so the renderer can
/// look slightly ahead: lips move before the sound they make, as in real
/// speech, and nothing lags behind the audio.
public final class MouthTimeline {
    private var times: [Double] = []
    private var shapes: [MouthShape] = []

    public init() {}

    public func add(_ time: Double, _ shape: MouthShape) {
        if let last = times.last, time <= last {
            // Late audio rescheduled earlier than queued frames: drop the overlap.
            clear(from: time)
        }
        times.append(time)
        shapes.append(shape)
    }

    /// Drop everything from `time` on, e.g. when playback is flushed.
    public func clear(from time: Double) {
        var index = times.count
        while index > 0 && times[index - 1] >= time { index -= 1 }
        times.removeSubrange(index...)
        shapes.removeSubrange(index...)
    }

    public func clear() {
        times.removeAll(keepingCapacity: true)
        shapes.removeAll(keepingCapacity: true)
    }

    public var count: Int { times.count }

    /// Time of the last keyframe, or 0.
    public var end: Double { times.last ?? 0 }

    /// Interpolated shape at `time`. Outside the queued audio, or across a
    /// gap longer than `maxGap` seconds, the mouth rests.
    public func sample(_ time: Double, maxGap: Double = 0.05) -> MouthShape {
        prune(before: time - 1)
        guard let first = times.first, let last = times.last,
              time >= first - maxGap, time <= last + maxGap else { return .rest }
        var lo = 0
        var hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if times[mid] <= time { lo = mid } else { hi = mid }
        }
        if time <= times[lo] { return shapes[lo] }
        if time >= times[hi] { return shapes[hi] }
        if times[hi] - times[lo] > maxGap { return .rest }
        return shapes[lo].mixed(with: shapes[hi], Float((time - times[lo]) / (times[hi] - times[lo])))
    }

    /// Loudest playback RMS between `from` and `to` (the echo reference).
    public func peakRMS(from: Double, to: Double) -> Float {
        var peak: Float = 0
        var i = times.count - 1
        while i >= 0 {
            if times[i] < from { break }
            if times[i] <= to && shapes[i].rms > peak { peak = shapes[i].rms }
            i -= 1
        }
        return peak
    }

    private func prune(before: Double) {
        var drop = 0
        while drop < times.count - 2 && times[drop + 1] < before { drop += 1 }
        if drop > 64 {
            times.removeFirst(drop)
            shapes.removeFirst(drop)
        }
    }
}
