import Foundation
import Testing
@testable import MochiKit

private let frameSeconds = 0.04
private func frame(_ value: Int16 = 1) -> [Int16] { [Int16](repeating: value, count: 640) }
private func isSilent(_ pcm: [Int16]) -> Bool { pcm.allSatisfy { $0 == 0 } }

@discardableResult
private func run(_ gate: EchoGate, _ count: Int, mic: Float, playback: Float, start: Double) -> [GateDecision] {
    (0..<count).map { gate.process(frame(), micRMS: mic, playbackRMS: playback, time: start + Double($0) * frameSeconds) }
}

@Suite struct EchoGateTests {
    @Test func passesThroughWhenNothingPlays() {
        let decisions = run(EchoGate(), 10, mic: 0.002, playback: 0, start: 0)
        #expect(decisions.allSatisfy { $0.send.count == 1 && !isSilent($0.send[0]) })
        #expect(!decisions.contains { $0.bargeIn })
    }

    @Test func silencesResidualEcho() {
        let gate = EchoGate()
        // Residual echo 25 dB under playback.
        let decisions = run(gate, 100, mic: 0.2 * 0.056, playback: 0.2, start: 0)
        #expect(decisions.allSatisfy { $0.send.allSatisfy(isSilent) })
        #expect(gate.echoRatio > 0.04)
    }

    @Test func opensWithPreRollOnBargeIn() throws {
        let gate = EchoGate()
        run(gate, 50, mic: 0.004, playback: 0.2, start: 0)
        let decisions = run(gate, 5, mic: 0.15, playback: 0.2, start: 2)
        let opening = try #require(decisions.first { $0.bargeIn })
        #expect(opening.send.count >= 3)
        #expect(opening.send.allSatisfy { !isSilent($0) })
        #expect(decisions.last!.send.allSatisfy { !isSilent($0) })
    }

    @Test func ignoresSingleClick() {
        let gate = EchoGate()
        run(gate, 20, mic: 0.004, playback: 0.2, start: 0)
        let click = gate.process(frame(), micRMS: 0.3, playbackRMS: 0.2, time: 1)
        let after = run(gate, 10, mic: 0.004, playback: 0.2, start: 1.04)
        #expect(!click.bargeIn)
        #expect(([click] + after).allSatisfy { $0.send.allSatisfy(isSilent) })
    }

    @Test func closesAfterFalseAlarm() {
        let gate = EchoGate(closeFrames: 5)
        run(gate, 20, mic: 0.004, playback: 0.2, start: 0)
        run(gate, 4, mic: 0.15, playback: 0.2, start: 1)
        #expect(gate.isOpen)
        let quiet = run(gate, 8, mic: 0.004, playback: 0.2, start: 1.2)
        #expect(!gate.isOpen)
        #expect(quiet.last!.send.allSatisfy(isSilent))
    }

    @Test func gatesThroughEchoTailThenPasses() {
        let gate = EchoGate()
        run(gate, 20, mic: 0.004, playback: 0.2, start: 0)
        let tail = gate.process(frame(), micRMS: 0.004, playbackRMS: 0, time: 0.9)
        let after = gate.process(frame(), micRMS: 0.004, playbackRMS: 0, time: 1.3)
        #expect(tail.send.allSatisfy(isSilent))
        #expect(after.send.allSatisfy { !isSilent($0) })
    }

    @Test func doesNotLearnLoudTalker() {
        let gate = EchoGate()
        run(gate, 20, mic: 0.004, playback: 0.2, start: 0)
        let before = gate.echoRatio
        run(gate, 30, mic: 0.2, playback: 0.2, start: 1)
        #expect(gate.echoRatio <= before)
    }
}

@Suite struct PlaybackStreamTests {
    private func render(_ stream: PlaybackStream, _ count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        out.withUnsafeMutableBufferPointer { stream.render(into: $0.baseAddress!, count: count, hostTime: 1) }
        return out
    }

    @Test func firstChunkStartsAfterLeadThenIsGapless() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 10, startLead: 0.1)
        let a = stream.enqueue([Float](repeating: 0.5, count: 100))
        let b = stream.enqueue([Float](repeating: 0.5, count: 100))
        #expect(abs(a.start - 0.1) < 1e-9)
        #expect(abs(b.start - 0.2) < 1e-9)
        let out = render(stream, 400)
        #expect(out[0..<100].allSatisfy { $0 == 0 })
        #expect(out[110..<300].allSatisfy { abs($0 - 0.5) < 1e-6 })
        #expect(out[300...].allSatisfy { $0 == 0 })
        #expect(stream.underruns == 0)
    }

    @Test func midStreamStarvationGrowsLead() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 10, startLead: 0.1)
        stream.enqueue([Float](repeating: 0.5, count: 50))
        _ = render(stream, 300) // plays out, then starves
        let late = stream.enqueue([Float](repeating: 0.5, count: 50))
        #expect(stream.underruns == 1)
        #expect(abs(late.start - (0.3 + 0.15)) < 1e-9)
    }

    @Test func newReplyIsNotAnUnderrun() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 10, startLead: 0.1)
        stream.enqueue([Float](repeating: 0.5, count: 50))
        _ = render(stream, 300)
        stream.beginStretch()
        let next = stream.enqueue([Float](repeating: 0.5, count: 50))
        #expect(stream.underruns == 0)
        #expect(abs(next.start - 0.4) < 1e-9)
    }

    @Test func flushFadesAndDropsQueuedAudio() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 10, startLead: 0)
        stream.enqueue([Float](repeating: 1, count: 1000))
        _ = render(stream, 100)
        stream.flush()
        let out = render(stream, 200)
        // 30 ms fade, then silence.
        #expect(out[0] > 0.9)
        #expect(out[15] > 0.3 && out[15] < 0.7)
        #expect(out[30...].allSatisfy { $0 == 0 })
        #expect(!stream.isPlaying)
    }

    @Test func wrapsAroundAndHoldsBacklog() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 1, startLead: 0) // 1024 samples
        let ramp = (0..<3000).map { Float($0) / 3000 }
        stream.enqueue(ramp)
        var heard: [Float] = []
        for _ in 0..<40 {
            heard += render(stream, 100)
            stream.pumpBacklog()
        }
        let start = heard.firstIndex { $0 > 0 }!
        let played = Array(heard[start..<(start + 2990)])
        for (i, x) in played.enumerated() where i > 10 {
            #expect(abs(x - ramp[i + 1]) < 1e-6 || abs(x - ramp[i]) < 1e-6)
        }
    }

    @Test func clockFollowsRenderStamps() {
        let stream = PlaybackStream(sampleRate: 1000, seconds: 1)
        var out = [Float](repeating: 0, count: 100)
        out.withUnsafeMutableBufferPointer { stream.render(into: $0.baseAddress!, count: 100, hostTime: 1) }
        #expect(stream.renderedTime == 0.1)
    }
}

@Suite struct MicFramerTests {
    @Test func cutsFortyMillisecondFramesWithTimes() {
        var framer = MicFramer()
        let samples = [Float](repeating: 0.5, count: 1000)
        let frames = samples.withUnsafeBufferPointer { framer.push($0, time: 10) }
        #expect(frames.count == 1)
        #expect(frames[0].pcm.count == 640)
        #expect(frames[0].time == 10)
        #expect(abs(frames[0].rms - 0.5) < 1e-3)
        let more = samples.withUnsafeBufferPointer { framer.push($0, time: 10 + 1000 / 16000) }
        #expect(more.count == 2)
        #expect(abs(more[0].time - (10 + 640.0 / 16000)) < 1e-9)
    }

    @Test func pcmRoundTrip() {
        let data = [Int16(16384), -32768, 0].littleEndianData
        #expect(data.pcm16ToFloats() == [0.5, -1, 0])
    }
}
