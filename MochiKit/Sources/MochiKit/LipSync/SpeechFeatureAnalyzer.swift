import Foundation

/// Acoustic features of 10 ms of speech.
///
/// Formants come from linear prediction (LPC): F1 tracks jaw opening and F2
/// tracks lip spreading versus rounding, so the mapping is language
/// independent and works for Vietnamese tones and English alike.
public struct SpeechFrame: Sendable, Equatable {
    /// Offset of the frame centre from the start of the pushed chunk, in seconds.
    public var offset: Double
    /// Root mean square amplitude, 0...1 full scale.
    public var rms: Float
    /// Normalized autocorrelation peak in the pitch range, 0...1.
    public var voicing: Float
    /// First formant in Hz, or 0 when it could not be found.
    public var f1: Double
    /// Second formant in Hz, or 0 when it could not be found.
    public var f2: Double
    /// Energy of the differentiated signal over twice the signal energy, 0...1+.
    public var hf: Float

    public init(offset: Double, rms: Float, voicing: Float, f1: Double, f2: Double, hf: Float) {
        self.offset = offset
        self.rms = rms
        self.voicing = voicing
        self.f1 = f1
        self.f2 = f2
        self.hf = hf
    }
}

private let hopSeconds = 0.01
private let windowSeconds = 0.025
private let lpcOrder = 12
private let silenceRMS: Float = 0.004

/// Streaming analyzer: push PCM chunks, get one frame per 10 ms hop.
public final class SpeechFeatureAnalyzer {
    public let sampleRate: Double
    private let hop: Int
    private let window: Int
    private let lpcRate: Double
    private let hamming: [Float]
    private var carry: [Float] = []

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hop = Int((sampleRate * hopSeconds).rounded())
        window = Int((sampleRate * windowSeconds).rounded())
        // LPC runs on a half-rate copy above 16 kHz, so 12 poles cover 0...6 kHz.
        lpcRate = sampleRate > 16000 ? sampleRate / 2 : sampleRate
        let lpcWindow = lpcRate == sampleRate ? window : window / 2
        hamming = (0..<lpcWindow).map { i in
            Float(0.54 - 0.46 * cos(2 * Double.pi * Double(i) / Double(lpcWindow - 1)))
        }
    }

    /// Forget buffered samples, e.g. when a new response starts.
    public func reset() {
        carry.removeAll(keepingCapacity: true)
    }

    /// Analyze `samples` (float, -1...1). Frames that straddle the previous
    /// chunk report a negative offset, so callers can place every frame on the
    /// playback clock from the chunk's start time alone.
    public func push(_ samples: [Float]) -> [SpeechFrame] {
        let carried = carry.count
        var buffer = carry
        buffer.append(contentsOf: samples)
        var frames: [SpeechFrame] = []
        var start = 0
        buffer.withUnsafeBufferPointer { all in
            while start + window <= all.count {
                let centre = Double(start) + Double(window) / 2 - Double(carried)
                let frame = UnsafeBufferPointer(rebasing: all[start..<(start + window)])
                frames.append(analyze(frame, offset: centre / sampleRate))
                start += hop
            }
        }
        carry = Array(buffer[start...])
        return frames
    }

    private func analyze(_ frame: UnsafeBufferPointer<Float>, offset: Double) -> SpeechFrame {
        var energy: Float = 0
        var diffEnergy: Float = 0
        for i in 0..<frame.count {
            energy += frame[i] * frame[i]
            if i > 0 {
                let d = frame[i] - frame[i - 1]
                diffEnergy += d * d
            }
        }
        let rms = (energy / Float(frame.count)).squareRoot()
        let hf = energy > 0 ? diffEnergy / (2 * energy) : 0
        if rms < silenceRMS {
            return SpeechFrame(offset: offset, rms: rms, voicing: 0, f1: 0, f2: 0, hf: hf)
        }
        let signal = lpcSignal(frame)
        let voicing = pitchVoicing(signal, sampleRate: lpcRate)
        let (f1, f2) = lpc(signal, order: lpcOrder).map(formants) ?? (0, 0)
        return SpeechFrame(offset: offset, rms: rms, voicing: voicing, f1: f1, f2: f2, hf: hf)
    }

    /// Decimate (when needed), pre-emphasize and window the frame for LPC.
    private func lpcSignal(_ frame: UnsafeBufferPointer<Float>) -> [Float] {
        let length = hamming.count
        let half = lpcRate != sampleRate
        var out = [Float](repeating: 0, count: length)
        var previous: Float = 0
        let last = frame.count - 1
        for i in 0..<length {
            let x: Float
            if half {
                // [1 3 3 1] / 8 low-pass before keeping every other sample.
                let j = 2 * i
                let a = frame[max(0, j - 1)]
                let b = frame[j]
                let c = frame[min(last, j + 1)]
                let d = frame[min(last, j + 2)]
                x = (a + 3 * b + 3 * c + d) / 8
            } else {
                x = frame[i]
            }
            out[i] = (x - 0.97 * previous) * hamming[i]
            previous = x
        }
        return out
    }

    /// F1 and F2 from the angles of the LPC polynomial roots.
    private func formants(_ a: [Double]) -> (Double, Double) {
        var candidates: [Double] = []
        for root in polynomialRoots(a) where root.im > 0 {
            let radius = (root.re * root.re + root.im * root.im).squareRoot()
            let frequency = atan2(root.im, root.re) * lpcRate / (2 * .pi)
            let bandwidth = -log(radius) * lpcRate / .pi
            if frequency > 150 && bandwidth < 500 { candidates.append(frequency) }
        }
        candidates.sort()
        let f1 = candidates.first { $0 >= 200 && $0 <= 1100 } ?? 0
        let f2 = candidates.first { $0 >= max(600, f1 + 150) && $0 <= 3200 } ?? 0
        return (f1, f2)
    }
}

public struct Complex: Sendable, Equatable {
    public var re: Double
    public var im: Double
}

/// Complex roots of `a[0] z^n + a[1] z^(n-1) + ... + a[n]` by Durand–Kerner.
/// LPC polynomials are well conditioned (roots inside the unit circle), so a
/// few dozen iterations converge for order 12.
public func polynomialRoots(_ a: [Double]) -> [Complex] {
    let n = a.count - 1
    guard n > 0 else { return [] }
    var re = [Double](repeating: 0, count: n)
    var im = [Double](repeating: 0, count: n)
    for i in 0..<n {
        // Classic start: powers of a complex number off the real axis.
        let angle = 2 * Double.pi * Double(i) / Double(n) + 0.4
        re[i] = 0.9 * cos(angle)
        im[i] = 0.9 * sin(angle)
    }
    for _ in 0..<60 {
        var change = 0.0
        for i in 0..<n {
            // p(z) by Horner.
            var pr = a[0]
            var pi = 0.0
            for k in 1...n {
                let tr = pr * re[i] - pi * im[i] + a[k]
                pi = pr * im[i] + pi * re[i]
                pr = tr
            }
            // prod (z_i - z_j)
            var qr = a[0]
            var qi = 0.0
            for j in 0..<n where j != i {
                let dr = re[i] - re[j]
                let di = im[i] - im[j]
                let tr = qr * dr - qi * di
                qi = qr * di + qi * dr
                qr = tr
            }
            var denom = qr * qr + qi * qi
            if denom == 0 { denom = 1e-30 }
            let stepR = (pr * qr + pi * qi) / denom
            let stepI = (pi * qr - pr * qi) / denom
            re[i] -= stepR
            im[i] -= stepI
            change = max(change, abs(stepR) + abs(stepI))
        }
        if change < 1e-9 { break }
    }
    return (0..<n).map { Complex(re: re[$0], im: im[$0]) }
}

/// Autocorrelation LPC by Levinson–Durbin; `a[0]` is 1.
public func lpc(_ signal: [Float], order: Int) -> [Double]? {
    var r = [Double](repeating: 0, count: order + 1)
    for lag in 0...order {
        var sum = 0.0
        if lag < signal.count {
            for i in lag..<signal.count { sum += Double(signal[i]) * Double(signal[i - lag]) }
        }
        r[lag] = sum
    }
    if r[0] <= 0 { return nil }
    // White-noise correction keeps the recursion stable.
    r[0] *= 1.0001
    var a = [Double](repeating: 0, count: order + 1)
    a[0] = 1
    var error = r[0]
    for i in 1...order {
        var acc = r[i]
        for j in 1..<i { acc += a[j] * r[i - j] }
        let k = -acc / error
        let previous = a
        for j in 1..<i { a[j] = previous[j] + k * previous[i - j] }
        a[i] = k
        error *= 1 - k * k
        if error <= 0 { return nil }
    }
    return a
}

/// Peak normalized autocorrelation between 70 and 400 Hz.
public func pitchVoicing(_ signal: [Float], sampleRate: Double) -> Float {
    let minLag = Int((sampleRate / 400).rounded(.down))
    let maxLag = min(signal.count - 1, Int((sampleRate / 70).rounded(.up)))
    var energy: Float = 0
    for x in signal { energy += x * x }
    guard energy > 0, minLag <= maxLag else { return 0 }
    var best: Float = 0
    signal.withUnsafeBufferPointer { s in
        for lag in minLag...maxLag {
            var sum: Float = 0
            var tail: Float = 0
            for i in lag..<s.count {
                sum += s[i] * s[i - lag]
                tail += s[i - lag] * s[i - lag]
            }
            let value = sum / (energy * tail + 1e-12).squareRoot()
            if value > best { best = value }
        }
    }
    return min(1, max(0, best))
}
