import Foundation

/// 40 ms of 16 kHz mono PCM16 for the uplink.
public struct MicFrame: Sendable {
    public var pcm: [Int16]
    /// Host time (seconds) of the first sample.
    public var time: Double
    /// RMS of the frame, 0...1 full scale.
    public var rms: Float
}

/// Cuts resampled microphone audio into fixed 40 ms frames.
///
/// 40 ms keeps the socket at 25 frames per second, well under the public voice
/// API's 50 events per second.
public struct MicFramer: Sendable {
    public static let sampleRate = 16000.0
    public static let frameSamples = 640

    private var frame: [Int16] = []
    private var energy: Float = 0
    private var frameStart: Double = 0

    public init() {
        frame.reserveCapacity(Self.frameSamples)
    }

    /// Append float samples (-1...1) whose first sample was captured at
    /// `time` (host seconds); returns the frames completed.
    public mutating func push(_ samples: UnsafeBufferPointer<Float>, time: Double) -> [MicFrame] {
        var frames: [MicFrame] = []
        for (i, raw) in samples.enumerated() {
            if frame.isEmpty { frameStart = time + Double(i) / Self.sampleRate }
            let x = min(1, max(-1, raw))
            frame.append(Int16(x < 0 ? x * 32768 : x * 32767))
            energy += x * x
            if frame.count == Self.frameSamples {
                frames.append(MicFrame(pcm: frame, time: frameStart, rms: (energy / Float(Self.frameSamples)).squareRoot()))
                frame.removeAll(keepingCapacity: true)
                energy = 0
            }
        }
        return frames
    }

    public mutating func reset() {
        frame.removeAll(keepingCapacity: true)
        energy = 0
    }
}

extension Array where Element == Int16 {
    /// Little-endian bytes for a binary WebSocket message (Apple platforms
    /// are little-endian, so this is a plain copy).
    public var littleEndianData: Data {
        withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

extension Data {
    /// PCM16 little-endian bytes to floats in -1...1.
    public func pcm16ToFloats() -> [Float] {
        let count = self.count / 2
        var out = [Float](repeating: 0, count: count)
        withUnsafeBytes { raw in
            for i in 0..<count {
                let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(value) / 32768
            }
        }
        return out
    }
}
