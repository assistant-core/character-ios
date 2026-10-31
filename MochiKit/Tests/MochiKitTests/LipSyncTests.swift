import Foundation
import Testing
@testable import MochiKit

private let rate = 24000.0

/// Klatt-style source-filter vowel: glottal pulses through formant resonators.
func vowel(_ formants: [Double], seconds: Double, f0: Double = 130, gain: Float = 0.3) -> [Float] {
    let n = Int((seconds * rate).rounded())
    let period = rate / f0
    var signal = (0..<n).map { i -> Double in
        let phase = Double(i).truncatingRemainder(dividingBy: period) / period
        return phase < 0.4 ? pow(sin(Double.pi * phase / 0.4), 2) - 0.3 : -0.3 * (1 - (phase - 0.4) / 0.6)
    }
    for (index, f) in formants.enumerated() {
        signal = resonate(signal, freq: f, bandwidth: 60 + 30 * Double(index))
    }
    let peak = signal.map(abs).max() ?? 1
    return signal.map { Float($0 / peak) * gain }
}

private func resonate(_ input: [Double], freq: Double, bandwidth: Double) -> [Double] {
    let r = exp(-Double.pi * bandwidth / rate)
    let theta = 2 * Double.pi * freq / rate
    let a1 = 2 * r * cos(theta)
    let a2 = -r * r
    var out = [Double](repeating: 0, count: input.count)
    for i in 0..<input.count {
        out[i] = input[i] + a1 * (i > 0 ? out[i - 1] : 0) + a2 * (i > 1 ? out[i - 2] : 0)
    }
    return out
}

func hiss(seconds: Double, gain: Float = 0.08) -> [Float] {
    var seed: UInt32 = 7
    var previous: Float = 0
    return (0..<Int(seconds * rate)).map { _ in
        seed = (seed &* 1_103_515_245 &+ 12345) & 0x7FFF_FFFF
        let white = Float(seed) / Float(0x7FFF_FFFF) - 0.5
        defer { previous = white }
        return (white - previous) * gain * 4 // first difference: high-passed noise
    }
}

let vowels: [String: [Double]] = [
    "a": [750, 1250, 2600],
    "i": [280, 2300, 3000],
    "u": [310, 800, 2300],
    "e": [450, 2000, 2700],
    "o": [480, 900, 2500],
]

private func median<T: Comparable>(_ values: [T]) -> T { values.sorted()[values.count / 2] }

private func analyze(_ samples: [Float], chunk: Int = 1200) -> [SpeechFrame] {
    let analyzer = SpeechFeatureAnalyzer(sampleRate: rate)
    var frames: [SpeechFrame] = []
    var i = 0
    while i < samples.count {
        frames += analyzer.push(Array(samples[i..<min(samples.count, i + chunk)]))
        i += chunk
    }
    return frames
}

@Suite struct SpeechFeatureAnalyzerTests {
    @Test(arguments: ["a", "i", "u", "e", "o"])
    func recoversFormants(_ name: String) {
        let formants = vowels[name]!
        let frames = Array(analyze(vowel(formants, seconds: 0.5)).dropFirst(5))
        let f1 = median(frames.map(\.f1))
        #expect(f1 > formants[0] * 0.8 && f1 < formants[0] * 1.2)
        if formants[1] > 1100 {
            let f2 = median(frames.map(\.f2))
            #expect(f2 > formants[1] * 0.85 && f2 < formants[1] * 1.15)
        }
        #expect(median(frames.map(\.voicing)) > 0.5)
    }

    @Test func oneFramePer10msRegardlessOfChunks() {
        let samples = vowel(vowels["a"]!, seconds: 1)
        let big = analyze(samples, chunk: 24000)
        let small = analyze(samples, chunk: 333)
        #expect(big.count == small.count)
        #expect(big.count >= 97)
        #expect(abs(small[10].f1 - big[10].f1) < 1e-3)
    }

    @Test func straddlingFramesHaveNegativeOffsets() {
        let analyzer = SpeechFeatureAnalyzer(sampleRate: rate)
        _ = analyzer.push(vowel(vowels["a"]!, seconds: 0.0205))
        let frames = analyzer.push(vowel(vowels["a"]!, seconds: 0.05))
        #expect(frames[0].offset < 0)
        for i in 1..<frames.count {
            #expect(abs(frames[i].offset - frames[i - 1].offset - 0.01) < 1e-6)
        }
    }

    @Test func hissIsUnvoicedHighFrequency() {
        let frames = Array(analyze(hiss(seconds: 0.4)).dropFirst(3))
        #expect(median(frames.map(\.hf)) > 0.7)
        #expect(median(frames.map(\.voicing)) < 0.4)
    }
}

@Suite struct MouthMapperTests {
    /// Speak a vowel sequence twice and return the second pass, mapper warmed up.
    private func speak(_ names: [String]) -> [String: [MouthShape]] {
        let mapper = MouthMapper()
        var result: [String: [MouthShape]] = [:]
        for pass in 0..<2 {
            for name in names {
                let samples = name == "s" ? hiss(seconds: 0.3) : name == "_" ? [Float](repeating: 0, count: 7200) : vowel(vowels[name]!, seconds: 0.3)
                let shapes = analyze(samples).map(mapper.map)
                if pass == 1 { result[name] = Array(shapes.dropFirst(10)) }
            }
        }
        return result
    }

    private func mean(_ shapes: [MouthShape], _ key: KeyPath<MouthShape, Float>) -> Float {
        shapes.reduce(0) { $0 + $1[keyPath: key] } / Float(shapes.count)
    }

    @Test func jawOpensMostForA() {
        let s = speak(["a", "i", "u", "e", "o"])
        #expect(mean(s["a"]!, \.open) > 0.55)
        #expect(mean(s["a"]!, \.open) > mean(s["i"]!, \.open) + 0.2)
        #expect(mean(s["a"]!, \.open) > mean(s["u"]!, \.open) + 0.2)
    }

    @Test func spreadsFrontRoundsBack() {
        let s = speak(["a", "i", "u", "e", "o"])
        #expect(mean(s["i"]!, \.spread) > 0.4)
        #expect(mean(s["e"]!, \.spread) > 0.2)
        #expect(mean(s["u"]!, \.spread) < -0.4)
        #expect(mean(s["o"]!, \.spread) < -0.3)
    }

    @Test func teethForHissClosedInSilence() {
        let s = speak(["a", "s", "_", "i"])
        #expect(mean(s["s"]!, \.teeth) > 0.5)
        #expect(mean(s["s"]!, \.open) < 0.25)
        #expect(mean(Array(s["_"]!.dropFirst(8)), \.open) < 0.02)
    }

    @Test func adaptsToHigherVoice() {
        let mapper = MouthMapper()
        var i: [MouthShape] = []
        var u: [MouthShape] = []
        for _ in 0..<3 {
            for name in ["a", "i", "u", "e", "o"] {
                let shapes = analyze(vowel(vowels[name]!.map { $0 * 1.18 }, seconds: 0.3, f0: 220)).map(mapper.map)
                if name == "i" { i = Array(shapes.dropFirst(10)) }
                if name == "u" { u = Array(shapes.dropFirst(10)) }
            }
        }
        #expect(mean(i, \.spread) > 0.3)
        #expect(mean(u, \.spread) < -0.3)
    }
}

@Suite struct MouthTimelineTests {
    private func shape(_ open: Float) -> MouthShape { MouthShape(open: open, energy: open, rms: open) }

    @Test func interpolatesAndRests() {
        let timeline = MouthTimeline()
        timeline.add(1.0, shape(0))
        timeline.add(1.01, shape(1))
        #expect(abs(timeline.sample(1.005).open - 0.5) < 1e-3)
        #expect(timeline.sample(0.5).open == 0)
        #expect(timeline.sample(1.2).open == 0)
    }

    @Test func forgetsAfterFlush() {
        let timeline = MouthTimeline()
        for i in 0..<100 { timeline.add(Double(i) * 0.01, shape(1)) }
        timeline.clear(from: 0.5)
        #expect(timeline.sample(0.3).open == 1)
        #expect(timeline.sample(0.6).open == 0)
        #expect(timeline.end < 0.5)
    }

    @Test func restsAcrossGaps() {
        let timeline = MouthTimeline()
        timeline.add(1, shape(1))
        timeline.add(1.5, shape(1))
        #expect(timeline.sample(1.25).open == 0)
    }

    @Test func peakRMSInWindow() {
        let timeline = MouthTimeline()
        timeline.add(1, shape(0.2))
        timeline.add(1.01, shape(0.6))
        timeline.add(1.5, shape(0.9))
        #expect(timeline.peakRMS(from: 0.9, to: 1.1) == 0.6)
    }
}
