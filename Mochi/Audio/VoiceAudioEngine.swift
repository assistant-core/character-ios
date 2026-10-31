import AVFoundation
import MochiKit
import os

enum AudioEngineError: Error {
    case microphoneDenied
    case noInput
    case startFailed
}

/// Microphone and speaker for one voice call, on a single `AVAudioEngine`
/// with Apple's voice processing (echo cancellation, noise suppression, gain
/// control) on both ends.
///
/// - Uplink: the input tap is resampled to 16 kHz and cut into 40 ms PCM16
///   frames, delivered in order on `micFrames`.
/// - Downlink: an `AVAudioSourceNode` at the server's 24 kHz pulls from a
///   lock-free `PlaybackStream`, whose stream position is the playback clock
///   the lip sync and captions are scheduled on.
///
/// Not isolated to any actor: the tap and render blocks run on audio threads
/// and must not inherit main-actor isolation.
final class VoiceAudioEngine: @unchecked Sendable {
    static let outputRate = 24000.0

    let playback = PlaybackStream(sampleRate: outputRate)
    let micFrames: AsyncStream<MicFrame>
    /// Speech while muted (voice processing's muted-talker detection).
    let mutedSpeech: AsyncStream<Bool>
    /// The engine stopped for good (media services reset with no recovery,
    /// input route lost); the call cannot continue.
    let failures: AsyncStream<Void>

    private let micContinuation: AsyncStream<MicFrame>.Continuation
    private let mutedSpeechContinuation: AsyncStream<Bool>.Continuation
    private let failureContinuation: AsyncStream<Void>.Continuation
    private var engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private var converter: AVAudioConverter?
    private let framerLock = OSAllocatedUnfairLock(initialState: MicFramer())
    private let outputLatencyBits = OSAllocatedUnfairLock(initialState: 0.0)
    private var observers: [any NSObjectProtocol] = []
    private var voiceProcessing = false
    private var muted = false
    private var running = false
    private let log = Logger(subsystem: "com.assistantcore.mochi", category: "audio")

    init() {
        (micFrames, micContinuation) = AsyncStream.makeStream(of: MicFrame.self, bufferingPolicy: .bufferingNewest(50))
        (mutedSpeech, mutedSpeechContinuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        (failures, failureContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Seconds from rendering a sample to hearing it (route dependent).
    var outputLatency: Double { outputLatencyBits.withLock { $0 } }

    /// Asks for the microphone if needed. Call before `start()`.
    static func requestMicrophone() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    func start() throws {
        try configureSession()
        try buildGraph()
        observeSystem()
        do {
            try engine.start()
        } catch {
            log.error("engine start failed: \(error.localizedDescription)")
            throw AudioEngineError.startFailed
        }
        running = true
    }

    func stop() {
        running = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        teardownGraph()
        micContinuation.finish()
        mutedSpeechContinuation.finish()
        failureContinuation.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Muted capture keeps sending silence, so server VAD can close a turn.
    func setMuted(_ muted: Bool) {
        self.muted = muted
        if voiceProcessing { engine.inputNode.isVoiceProcessingInputMuted = muted }
    }

    // MARK: Setup

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Speaker first, like a speakerphone call; Bluetooth headsets when connected.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try? session.setPreferredSampleRate(48000)
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        updateLatency()
    }

    private func updateLatency() {
        let session = AVAudioSession.sharedInstance()
        let latency = session.outputLatency + session.ioBufferDuration
        outputLatencyBits.withLock { $0 = latency }
    }

    private func buildGraph() throws {
        let input = engine.inputNode
        // Voice processing must be switched on while the engine is stopped and
        // before anything is connected; it then runs on input and output.
        do {
            try input.setVoiceProcessingEnabled(true)
            voiceProcessing = true
            input.isVoiceProcessingAGCEnabled = true
            // Do not duck other audio (or our own reply) more than needed.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
            input.isVoiceProcessingInputMuted = muted
            let speech = mutedSpeechContinuation
            _ = input.setMutedSpeechActivityEventListener { event in
                speech.yield(event == .started)
            }
        } catch {
            // The simulator and some routes have no voice processing; the
            // echo gate still guards barge-in.
            log.notice("voice processing unavailable: \(error.localizedDescription)")
            voiceProcessing = false
        }

        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw AudioEngineError.noInput }
        let micFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MicFramer.sampleRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inputFormat, to: micFormat) else { throw AudioEngineError.noInput }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        if inputFormat.channelCount > 1 { converter.channelMap = [0] }
        self.converter = converter
        installTap(on: input, format: inputFormat, converter: converter, micFormat: micFormat)

        let outputFormat = AVAudioFormat(standardFormatWithSampleRate: Self.outputRate, channels: 1)!
        let source = Self.makeSourceNode(format: outputFormat, stream: playback)
        self.source = source
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: outputFormat)
        engine.prepare()
    }

    /// Built in a static, non-isolated context: the render block runs on the
    /// real-time audio thread and touches only the lock-free stream.
    private static func makeSourceNode(format: AVAudioFormat, stream: PlaybackStream) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let data = buffers[0].mData else { return noErr }
            stream.render(into: data.assumingMemoryBound(to: Float.self), count: Int(frameCount), hostTime: timestamp.pointee.mHostTime)
            return noErr
        }
    }

    private func installTap(on input: AVAudioInputNode, format: AVAudioFormat, converter: AVAudioConverter, micFormat: AVAudioFormat) {
        let framer = framerLock
        let frames = micContinuation
        let ratio = MicFramer.sampleRate / format.sampleRate
        // Asks for 20 ms; iOS may deliver larger buffers.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.02), format: format) { buffer, when in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0, let channel = out.floatChannelData?[0] else { return }
            let time = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : ProcessInfo.processInfo.systemUptime
            // The samples are only read inside the lock, on this thread.
            let ready = framer.withLockUnchecked { $0.push(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)), time: time) }
            for frame in ready { frames.yield(frame) }
        }
    }

    private func teardownGraph() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let source {
            engine.detach(source)
            self.source = nil
        }
        if voiceProcessing {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            voiceProcessing = false
        }
        converter = nil
        framerLock.withLock { $0.reset() }
    }

    // MARK: System events

    private func observeSystem() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
            self?.updateLatency()
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // The engine stopped itself (route or format change): rebuild on the new hardware.
            self?.restart(reason: "configuration change")
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.engine = AVAudioEngine()
            self.restart(reason: "media services reset")
        })
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        // A phone call or Siri takes the audio; the call resumes when it ends.
        if type == .ended, running { restart(reason: "interruption ended") }
    }

    private func restart(reason: String) {
        guard running else { return }
        log.notice("restarting audio: \(reason)")
        teardownGraph()
        // Re-observe: a fresh engine after a media services reset.
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        do {
            try configureSession()
            try buildGraph()
            observeSystem()
            try engine.start()
        } catch {
            log.error("audio restart failed: \(error.localizedDescription)")
            running = false
            failureContinuation.yield()
        }
    }
}
