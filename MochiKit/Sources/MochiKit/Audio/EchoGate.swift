import Foundation

/// Echo-aware barge-in gate for the microphone uplink.
///
/// Voice processing removes most of the character's own voice from the
/// microphone, but a phone on speaker leaves a residue that server VAD would
/// hear as the user talking, and the character would interrupt itself. While
/// the character speaks, the gate sends silence unless the microphone is
/// clearly louder than the expected echo (playback level times the learned
/// echo ratio) for a few frames. Then it opens, sends a short pre-roll, and
/// reports a barge-in candidate so playback can duck until the server
/// confirms with `input_audio.speech_started`.
public struct GateDecision: Equatable {
    /// Frames to send now, oldest first (pre-roll on opening).
    public var send: [[Int16]]
    /// The gate opened during playback: the user may be interrupting.
    public var bargeIn: Bool
}

public final class EchoGate {
    /// Minimum microphone RMS that can count as speech during playback.
    let floor: Float
    /// How far above the expected echo speech must be (linear ratio).
    let margin: Float
    /// Consecutive loud frames (40 ms each) needed to open.
    let openFrames: Int
    /// Quiet frames before an open gate closes again during playback.
    let closeFrames: Int
    /// Frames replayed when the gate opens, so speech onsets are not clipped.
    let preRollFrames: Int

    /// Learned microphone/playback ratio of residual echo.
    public private(set) var echoRatio: Float = 0.05
    private var loudRun = 0
    private var quietRun = 0
    public private(set) var isOpen = false
    private var lastPlaybackAt = -Double.infinity
    private var preRoll: [[Int16]] = []

    private static let playbackActiveRMS: Float = 0.004
    /// Echo tail after playback stops (room reverberation, device buffers).
    private static let tailSeconds = 0.3

    public init(floor: Float = 0.012, margin: Float = 3, openFrames: Int = 3, closeFrames: Int = 20, preRollFrames: Int = 4) {
        self.floor = floor
        self.margin = margin
        self.openFrames = openFrames
        self.closeFrames = closeFrames
        self.preRollFrames = preRollFrames
    }

    /// Decide for one microphone frame.
    /// - Parameter playbackRMS: peak playback RMS around the frame's time (echo reference).
    public func process(_ pcm: [Int16], micRMS: Float, playbackRMS: Float, time: Double) -> GateDecision {
        if playbackRMS > Self.playbackActiveRMS { lastPlaybackAt = time }
        let echoActive = time - lastPlaybackAt < Self.tailSeconds

        if !echoActive {
            // Nothing playing: full duplex, pass everything.
            reset()
            return GateDecision(send: [pcm], bargeIn: false)
        }

        let reference = max(playbackRMS, Self.playbackActiveRMS)
        let threshold = max(floor, reference * echoRatio * margin)
        let loud = micRMS > threshold

        if isOpen {
            quietRun = loud ? 0 : quietRun + 1
            if quietRun >= closeFrames {
                // A false alarm (cough, door): back to sending silence.
                reset()
                return GateDecision(send: [silence(pcm)], bargeIn: false)
            }
            return GateDecision(send: [pcm], bargeIn: false)
        }

        preRoll.append(pcm)
        if preRoll.count > preRollFrames { preRoll.removeFirst() }
        if loud {
            loudRun += 1
            if loudRun >= openFrames {
                isOpen = true
                quietRun = 0
                let send = preRoll
                preRoll = []
                return GateDecision(send: send, bargeIn: true)
            }
        } else {
            loudRun = 0
            // Learn the residual echo level from frames that are plainly echo.
            // Rise quickly, decay slowly, and never learn from loud frames.
            let ratio = micRMS / reference
            let rate: Float = ratio > echoRatio ? 0.1 : 0.01
            echoRatio = min(0.5, max(0.005, echoRatio + rate * (ratio - echoRatio)))
        }
        return GateDecision(send: [silence(pcm)], bargeIn: false)
    }

    private func reset() {
        isOpen = false
        loudRun = 0
        quietRun = 0
        preRoll.removeAll(keepingCapacity: true)
    }
}

private func silence(_ pcm: [Int16]) -> [Int16] {
    [Int16](repeating: 0, count: pcm.count)
}
