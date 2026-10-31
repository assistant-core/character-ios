import Darwin
import Synchronization

/// Where a queued chunk landed on the playback clock.
public struct ScheduledChunk: Sendable {
    /// Stream time (seconds) the chunk starts playing.
    public var start: Double
    /// The chunk's samples (after any fade-in), for lip-sync analysis.
    public var samples: [Float]
}

/// Gapless playback of streamed mono PCM with an adaptive jitter buffer, as a
/// lock-free single-producer / single-consumer ring.
///
/// The writer (main thread) places samples at absolute stream positions; the
/// reader (the audio render thread) consumes one position per output frame,
/// playing silence wherever nothing was written. The stream position is the
/// playback clock: every sample's play time is known when it is queued, so
/// lip sync and captions can be scheduled before the audio is heard.
///
/// Server TTS streams at about real time, so any network hiccup would starve
/// playback. The first chunk of a reply starts after a short lead; every
/// underrun grows the lead for the rest of the session (up to a cap).
public final class PlaybackStream: @unchecked Sendable {
    public let sampleRate: Double
    private let capacity: Int
    private let mask: Int
    private let buffer: UnsafeMutablePointer<Float>

    // Shared between the threads.
    /// Next position the reader renders. Written by the reader only.
    private let readPosition = Atomic<Int>(0)
    /// Positions below this hold queued audio (or written silence).
    private let writeEnd = Atomic<Int>(0)
    /// Flush fade: positions in `fadeEnd - fadeLength ..< fadeEnd` ramp to zero.
    private let fadeEnd = Atomic<Int>(0)
    /// Target gain (Float bit pattern) for ducking.
    private let targetGainBits = Atomic<UInt32>(Float(1).bitPattern)
    /// (host ticks, position) of the most recent render cycle.
    private let stamp = Atomic<WordPair>(WordPair(first: 0, second: 0))
    /// Frames in the most recent render cycle.
    private let lastQuantum = Atomic<Int>(0)

    // Reader-only state, kept out of class storage so the render thread never
    // touches Swift exclusivity checks or reference counting.
    private let gain: UnsafeMutablePointer<Float>

    // Writer-only state.
    private var nextWrite = 0
    private var lead: Double
    private var backlog: [Float] = []
    private var backlogStart = 0
    public private(set) var underruns = 0
    private var ducked = false
    /// The next chunk starts a new stretch of audio (first reply, new reply,
    /// after a flush), so a gap before it is not an underrun.
    private var restart = true

    private let startLead: Double
    private let maxLead: Double
    private let fadeLength: Int
    private let attack: Float
    private let release: Float
    private let timebase: Double

    public init(sampleRate: Double, seconds: Double = 60, startLead: Double = 0.1, maxLead: Double = 0.35) {
        self.sampleRate = sampleRate
        var size = 1
        while Double(size) < sampleRate * seconds { size <<= 1 }
        capacity = size
        mask = size - 1
        buffer = .allocate(capacity: size)
        buffer.initialize(repeating: 0, count: size)
        gain = .allocate(capacity: 1)
        gain.initialize(to: 1)
        self.startLead = startLead
        self.maxLead = maxLead
        lead = startLead
        fadeLength = Int(sampleRate * 0.03)
        // One-pole gain smoothing: ~60 ms to duck, ~200 ms to come back.
        attack = Float(1 - exp(-1 / (sampleRate * 0.02)))
        release = Float(1 - exp(-1 / (sampleRate * 0.07)))
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = Double(info.numer) / Double(info.denom) / 1e9
    }

    deinit {
        buffer.deallocate()
        gain.deallocate()
    }

    // MARK: Reader (audio render thread)

    /// Fill `count` frames. Real-time safe: no locks, allocation or ARC.
    /// - Parameter hostTime: host ticks at which the first frame is played.
    public func render(into out: UnsafeMutablePointer<Float>, count: Int, hostTime: UInt64) {
        let start = readPosition.load(ordering: .relaxed)
        let end = writeEnd.load(ordering: .acquiring)
        let fade = fadeEnd.load(ordering: .relaxed)
        let fadeStart = fade - fadeLength
        let target = Float(bitPattern: targetGainBits.load(ordering: .relaxed))
        var g = gain.pointee
        let rate = target < g ? attack : release
        for i in 0..<count {
            let p = start + i
            var s: Float = p < end ? buffer[p & mask] : 0
            if p >= fadeStart && p < fade { s *= Float(fade - p) / Float(fadeLength) }
            g += (target - g) * rate
            out[i] = s * g
        }
        gain.pointee = g
        stamp.store(WordPair(first: UInt(hostTime), second: UInt(bitPattern: start)), ordering: .releasing)
        lastQuantum.store(count, ordering: .relaxed)
        readPosition.store(start + count, ordering: .releasing)
    }

    // MARK: Clock (any thread)

    /// Stream time being rendered at host time `hostSeconds` (before output latency).
    public func streamTime(atHostSeconds hostSeconds: Double) -> Double {
        let s = stamp.load(ordering: .acquiring)
        guard s.first != 0 else { return Double(readPosition.load(ordering: .relaxed)) / sampleRate }
        let stampSeconds = Double(UInt64(s.first)) * timebase
        let position = Double(Int(bitPattern: s.second))
        // Hold still rather than run ahead when rendering has stalled.
        let elapsed = min(max(hostSeconds - stampSeconds, 0), 0.25)
        return (position + elapsed * sampleRate) / sampleRate
    }

    /// Host seconds now, on the render stamps' clock.
    public func hostSecondsNow() -> Double {
        Double(mach_absolute_time()) * timebase
    }

    /// Stream time of the next sample the reader will consume.
    public var renderedTime: Double { Double(readPosition.load(ordering: .relaxed)) / sampleRate }

    // MARK: Writer (one thread, typically the main actor)

    /// Queue mono float audio; returns where it lands on the clock.
    @discardableResult
    public func enqueue(_ input: [Float]) -> ScheduledChunk {
        var samples = input
        pumpBacklog()
        let now = readPosition.load(ordering: .acquiring)
        let guardFrames = max(Int(sampleRate * 0.01), lastQuantum.load(ordering: .relaxed))
        var start = backlog.isEmpty ? nextWrite : backlogStart + backlog.count
        if backlog.isEmpty && (restart || start < now + guardFrames) {
            if !restart {
                underruns += 1
                lead = min(maxLead, lead + 0.05)
            }
            restart = false
            start = max(nextWrite, now + Int(lead * sampleRate))
            // A fresh start after silence: fade in to avoid a click.
            let fade = min(samples.count, Int(0.004 * sampleRate))
            for i in 0..<fade { samples[i] *= Float(i) / Float(fade) }
            // Whatever lies between the old end and the new start plays as silence.
            let from = max(nextWrite, now)
            if start > from { write(zerosAt: from, count: start - from) }
        }
        if backlog.isEmpty {
            let free = capacity - (start - now)
            let direct = min(samples.count, max(0, free - 1))
            samples.withUnsafeBufferPointer { write($0.baseAddress!, at: start, count: direct) }
            nextWrite = start + direct
            writeEnd.store(nextWrite, ordering: .releasing)
            if direct < samples.count {
                backlogStart = nextWrite
                backlog.append(contentsOf: samples[direct...])
            }
        } else {
            backlog.append(contentsOf: samples)
        }
        return ScheduledChunk(start: Double(start) / sampleRate, samples: samples)
    }

    /// A new reply begins: its first chunk starts after the jitter lead
    /// instead of counting the silence before it as an underrun.
    public func beginStretch() {
        if !isPlaying { restart = true }
    }

    /// Move held-back audio into the ring once the reader has made room.
    public func pumpBacklog() {
        guard !backlog.isEmpty else { return }
        let now = readPosition.load(ordering: .acquiring)
        let free = capacity - (backlogStart - now) - 1
        let count = min(free, backlog.count)
        guard count > 0 else { return }
        backlog.withUnsafeBufferPointer { write($0.baseAddress!, at: backlogStart, count: count) }
        backlog.removeFirst(count)
        backlogStart += count
        nextWrite = backlogStart
        writeEnd.store(nextWrite, ordering: .releasing)
    }

    /// Stream time the queued audio runs out.
    public var endTime: Double {
        Double(backlog.isEmpty ? nextWrite : backlogStart + backlog.count) / sampleRate
    }

    /// Whether queued audio remains to be rendered.
    public var isPlaying: Bool {
        readPosition.load(ordering: .relaxed) < (backlog.isEmpty ? nextWrite : backlogStart + backlog.count)
    }

    /// Drop all queued audio now (barge-in), with a short fade to avoid a pop.
    /// Returns the stream time from which audio was dropped.
    @discardableResult
    public func flush() -> Double {
        let now = readPosition.load(ordering: .acquiring)
        let cut = min(nextWrite, now + fadeLength)
        fadeEnd.store(cut, ordering: .relaxed)
        backlog.removeAll()
        if nextWrite > cut {
            nextWrite = cut
            writeEnd.store(cut, ordering: .releasing)
        }
        // The next reply starts fresh, after the lead.
        nextWrite = cut
        restart = true
        setDucked(false)
        return Double(now) / sampleRate
    }

    /// Lower the volume while a possible interruption is confirmed.
    public func setDucked(_ on: Bool) {
        guard on != ducked else { return }
        ducked = on
        targetGainBits.store(Float(on ? 0.25 : 1).bitPattern, ordering: .relaxed)
    }

    private func write(_ source: UnsafePointer<Float>, at position: Int, count: Int) {
        var copied = 0
        while copied < count {
            let index = (position + copied) & mask
            let run = min(count - copied, capacity - index)
            (buffer + index).update(from: source + copied, count: run)
            copied += run
        }
    }

    private func write(zerosAt position: Int, count: Int) {
        var done = 0
        while done < count {
            let index = (position + done) & mask
            let run = min(count - done, capacity - index)
            (buffer + index).update(repeating: 0, count: run)
            done += run
        }
    }
}
