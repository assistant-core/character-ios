import Foundation
import MochiKit
import Observation
import os

enum ConversationStatus: Equatable {
    case idle, connecting, live, ended
}

enum ConversationError: Equatable {
    case microphoneDenied
    case audioFailed
    case offline
    case sessionFailed
    case rateLimited
    case connectionLost
    case serverError
    case sessionLimit
    case noCredits
}

struct Caption: Equatable {
    var user = ""
    var assistant = ""
}

/// One voice call: microphone, playback, lip-sync analysis and the public
/// voice socket. SwiftUI observes the published fields; the renderer polls
/// `characterState`, `mouth()` and `micLevel` every frame.
@MainActor
@Observable
final class Conversation {
    private(set) var status: ConversationStatus = .idle
    private(set) var error: ConversationError?
    /// A short-lived, recoverable problem worth showing (no speech heard...).
    private(set) var notice: Notice?
    private(set) var caption = Caption()
    /// Conversation state for the UI, updated when it changes.
    private(set) var state: CharacterState = .idle
    private(set) var muted = false
    /// The user is talking while muted.
    private(set) var talkingWhileMuted = false
    /// Smoothed microphone level, 0...1, at UI rate.
    private(set) var level: Float = 0

    /// Emotion for the character, with how long to hold it.
    @ObservationIgnored var onEmotion: (Emotion, Float) -> Void = { _, _ in }
    /// The call is over; carries the conversation to continue next time.
    @ObservationIgnored var onEnded: (String?) -> Void = { _ in }
    /// Smoothed user microphone level, 0...1, at frame rate.
    @ObservationIgnored private(set) var micLevel: Float = 0

    enum Notice: Equatable {
        case serverError
        case mutedSpeech
        case noCredits
    }

    @ObservationIgnored private let broker: SessionBroker
    @ObservationIgnored private let mode: VoiceMode
    @ObservationIgnored private let client = VoiceClient()
    @ObservationIgnored private var audio: VoiceAudioEngine?
    @ObservationIgnored private let analyzer = SpeechFeatureAnalyzer(sampleRate: VoiceAudioEngine.outputRate)
    @ObservationIgnored private let mapper = MouthMapper()
    @ObservationIgnored private let timeline = MouthTimeline()
    @ObservationIgnored private let gate = EchoGate()
    @ObservationIgnored private var dropOutput = false
    @ObservationIgnored private var userSpeaking = false
    /// waiting: reply expected, nothing queued; playing: reply audio queued.
    @ObservationIgnored private var reply: Reply = .none
    @ObservationIgnored private var replyStart = Double.infinity
    @ObservationIgnored private var replyDone = false
    /// A response is running on the server (input now would be refused).
    @ObservationIgnored private var responseActive = false
    @ObservationIgnored private var pendingText: String?
    /// The last typed message, until the server starts answering it.
    @ObservationIgnored private var lastSubmitted: String?
    @ObservationIgnored private var captionQueue: [(time: Double, text: String)] = []
    /// This reply has set Mochi's emotion (server event or leading emoji).
    @ObservationIgnored private var emotionCued = false
    @ObservationIgnored private var bargeInTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var closing = false
    /// The server ended the call; its last reply is still playing out.
    @ObservationIgnored private var serverClosed = false
    @ObservationIgnored private(set) var conversationID: String?
    @ObservationIgnored private let log = Logger(subsystem: "com.assistantcore.mochi", category: "conversation")

    private enum Reply { case none, waiting, playing }

    /// Lips lead the sound slightly, as in natural speech.
    private static let visualLead = 0.045
    /// Duck time before an unconfirmed barge-in is treated as a false alarm.
    private static let bargeInConfirm: Duration = .milliseconds(900)
    /// Longest wait for a farewell to play out after the server hangs up.
    private static let farewellLimit: Duration = .seconds(20)

    init(broker: SessionBroker, mode: VoiceMode = .standard) {
        self.broker = broker
        self.mode = mode
        client.onEvent = { [weak self] in self?.handle($0) }
        client.onAudio = { [weak self] in self?.handleAudio($0) }
        client.onClose = { [weak self] code, _ in self?.handleClose(code) }
    }

    // MARK: Control

    /// Asks for the microphone, mints a session, and opens the call.
    /// - Parameter continuing: an earlier conversation to pick up.
    func start(continuing previous: String? = nil) async {
        guard status == .idle else { return }
        status = .connecting
        updateState()

        guard await VoiceAudioEngine.requestMicrophone() else { return fail(.microphoneDenied) }
        guard !closing else { return }
        let audio = VoiceAudioEngine()
        self.audio = audio
        do {
            try audio.start()
        } catch {
            return fail(.audioFailed)
        }
        listen(to: audio)

        do {
            let grant = try await broker.createSession(mode: mode)
            guard !closing else { return }
            do {
                try await client.connect(grant, conversationID: previous)
                if conversationID == nil { conversationID = previous }
            } catch let error as VoiceConnectError where previous != nil && error.serverCode == "CONVERSATION_NOT_FOUND" {
                // The old conversation is gone (deleted, another visitor): start a new one.
                log.notice("could not continue \(previous ?? "-"), starting fresh")
                guard !closing else { return }
                let fresh = try await broker.createSession(mode: mode)
                guard !closing else { return }
                try await client.connect(fresh)
            }
            guard !closing else { return }
            status = .live
            startTicker()
            updateState()
        } catch let error as SessionBrokerError {
            guard !closing else { return }
            log.error("broker failed: \(String(describing: error), privacy: .public)")
            switch error {
            case .rateLimited: fail(.rateLimited)
            case .unreachable: fail(.offline)
            case let .failed(_, code): fail(Self.reason(for: code) ?? .sessionFailed)
            }
        } catch let error as VoiceConnectError {
            guard !closing else { return }
            log.error("connect failed: \(error.code) \(error.serverCode ?? "-", privacy: .public)")
            fail(Self.reason(for: error.serverCode) ?? .sessionFailed)
        } catch {
            guard !closing else { return }
            log.error("connect failed: \(String(describing: error), privacy: .public)")
            fail(.sessionFailed)
        }
    }

    func stop() {
        guard !closing else { return }
        client.close()
        end(nil)
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        audio?.setMuted(muted)
        if !muted { talkingWhileMuted = false }
    }

    /// Typed input, for when talking is not an option. Cancels a reply in
    /// progress first, as the server accepts no input while one runs.
    func send(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, status == .live, client.isConnected else { return }
        caption = Caption(user: text, assistant: "")
        if responseActive {
            pendingText = text
            client.cancelResponse()
            interrupt()
        } else {
            submit(text)
        }
    }

    private func submit(_ text: String) {
        lastSubmitted = text
        client.sendText(text)
        responseActive = true
        reply = .waiting
        replyDone = false
        updateState()
    }

    // MARK: Per frame

    /// Lip-sync shape for the audio reaching the listener's ears now.
    func mouth() -> MouthShape {
        guard status == .live else { return .rest }
        return timeline.sample(audibleTime() + Self.visualLead)
    }

    /// Character state from the conversation and what is audible right now.
    var characterState: CharacterState {
        switch status {
        case .idle, .ended: return .idle
        case .connecting: return .connecting
        case .live:
            if userSpeaking { return .hearing }
            switch reply {
            case .waiting: return .thinking
            case .playing: return audibleTime() >= replyStart - 0.05 ? .speaking : .thinking
            case .none: return .listening
            }
        }
    }

    private func updateState() {
        let next = characterState
        if next != state { state = next }
    }

    /// Context time of the sample leaving the speakers now.
    private func audibleTime() -> Double {
        guard let audio else { return 0 }
        return audio.playback.streamTime(atHostSeconds: audio.playback.hostSecondsNow() - audio.outputLatency)
    }

    /// Bookkeeping at 25 Hz, independent of rendering (which stops in the background).
    private func startTicker() {
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                self?.tick()
            }
        })
    }

    /// Release captions whose audio is now audible and close finished replies.
    private func tick() {
        guard let audio else { return }
        audio.playback.pumpBacklog()
        let now = audibleTime()
        while let first = captionQueue.first, first.time <= now {
            captionQueue.removeFirst()
            caption.assistant = first.text
            if !emotionCued, let cue = EmotionCues.emotion(in: first.text) { onEmotion(cue, 3) }
        }
        // Pauses between sentences stay "speaking"; the reply ends once the
        // server is done and the queued audio has played out.
        if reply == .playing && replyDone && now > audio.playback.endTime { endReply() }
        let shown = muted ? 0 : micLevel
        if abs(shown - level) > 0.02 || (shown == 0 && level != 0) { level = shown }
        updateState()
    }

    private func endReply() {
        reply = .none
        replyStart = .infinity
        replyDone = false
    }

    // MARK: Audio

    private func listen(to audio: VoiceAudioEngine) {
        tasks.append(Task { [weak self] in
            for await frame in audio.micFrames { self?.handleMic(frame) }
        })
        tasks.append(Task { [weak self] in
            for await talking in audio.mutedSpeech { self?.handleMutedSpeech(talking) }
        })
        tasks.append(Task { [weak self] in
            for await _ in audio.failures { self?.fail(.audioFailed) }
        })
    }

    private func handleMic(_ frame: MicFrame) {
        let db = 20 * log10(Double(frame.rms) + 1e-6)
        let level = Float(min(1, max(0, (db + 55) / 40)))
        micLevel += (level - micLevel) * (level > micLevel ? 0.5 : 0.15)
        guard client.isConnected, let audio else { return }
        let pcm = muted ? [Int16](repeating: 0, count: frame.pcm.count) : frame.pcm
        // What the speaker was playing when this frame was captured.
        let heard = audio.playback.streamTime(atHostSeconds: frame.time - audio.outputLatency)
        let reference = timeline.peakRMS(from: heard - 0.35, to: heard)
        let decision = gate.process(pcm, micRMS: muted ? 0 : frame.rms, playbackRMS: reference, time: heard)
        for chunk in decision.send { client.sendAudio(chunk.littleEndianData) }
        if decision.bargeIn && audio.playback.isPlaying {
            // Soft interruption: duck now, cut when the server hears speech.
            audio.playback.setDucked(true)
            bargeInTask?.cancel()
            bargeInTask = Task { [weak self] in
                try? await Task.sleep(for: Self.bargeInConfirm)
                guard !Task.isCancelled else { return }
                self?.audio?.playback.setDucked(false)
            }
        }
    }

    private func handleMutedSpeech(_ talking: Bool) {
        guard muted else { return }
        talkingWhileMuted = talking
        if talking { show(.mutedSpeech) }
    }

    private func handleAudio(_ data: Data) {
        guard !dropOutput, let audio else { return }
        let chunk = audio.playback.enqueue(data.pcm16ToFloats())
        if reply != .playing {
            reply = .playing
            replyStart = chunk.start
        }
        for frame in analyzer.push(chunk.samples) {
            timeline.add(chunk.start + frame.offset, mapper.map(frame))
        }
    }

    // MARK: Events

    private func handle(_ event: ServerEvent) {
        switch event {
        case let .sessionCreated(_, conversationID):
            if let conversationID { self.conversationID = conversationID }
        case let .conversationCreated(conversationID):
            self.conversationID = conversationID
        case .speechStarted:
            interrupt()
            userSpeaking = true
        case .speechStopped:
            // A reply is expected, but only response.created says one began:
            // realtime may answer before this, or not at all.
            userSpeaking = false
        case let .transcriptCompleted(transcript):
            caption = Caption(user: transcript, assistant: "")
        case .responseCreated:
            responseActive = true
            if reply != .playing { reply = .waiting }
            replyDone = false
        case let .emotion(emotion, _):
            emotionCued = true
            onEmotion(emotion, 6)
        case let .textDelta(delta):
            // No emotion event (realtime mode, or the model skipped it): a
            // reply that opens with an emoji says how it feels.
            if !emotionCued, let emotion = EmotionCues.emotion(forEmojiIn: delta) {
                emotionCued = true
                onEmotion(emotion, 6)
            }
        case .audioStarted:
            dropOutput = false
            if reply != .playing { reply = .waiting }
            replyDone = false
            analyzer.reset()
            mapper.reset()
            audio?.playback.beginStretch()
        case let .sentenceStart(text, displayText):
            let text = strippingEmoji(displayText ?? text)
            if !text.isEmpty, let audio {
                captionQueue.append((max(audio.playback.endTime, audibleTime()), text))
            }
        case let .responseCompleted(status, _):
            // The server reports a refused text before finishing the reply it
            // was busy with, so the text is settled by now.
            lastSubmitted = nil
            responseActive = false
            if status == .cancelled {
                interrupt()
            } else if reply == .playing {
                replyDone = true
            } else {
                // Nothing was spoken (tool-only or failed reply).
                endReply()
            }
            emotionCued = false
            if let text = pendingText {
                pendingText = nil
                submit(text)
            }
        case let .error(error):
            log.notice("server error \(error.code): \(error.message)")
            if error.code == "UPSTREAM_UNAVAILABLE" { show(.serverError) }
            // Standard mode keeps the call open; that turn just gets no reply.
            if error.code == "INSUFFICIENT_CREDITS" { show(.noCredits) }
            if error.code == "RESPONSE_IN_PROGRESS", let text = lastSubmitted {
                // A reply started just before the text went out: cancel it, then resend.
                pendingText = text
                client.cancelResponse()
            }
        default:
            break
        }
        updateState()
    }

    /// The user talked over the reply: stop it at once, forget queued audio.
    private func interrupt() {
        bargeInTask?.cancel()
        bargeInTask = nil
        if let audio {
            let flushedAt = audio.playback.flush()
            timeline.clear(from: flushedAt)
        }
        captionQueue.removeAll()
        dropOutput = true
        endReply()
    }

    private func handleClose(_ code: Int) {
        guard !closing, !serverClosed else { return }
        // 1000 is the assistant ending the conversation. Anything else says
        // why in the error event just before it (idle, time limit, credits).
        let reason: ConversationError? = code == 1000 ? nil : Self.reason(for: client.lastError?.code) ?? .connectionLost
        guard code == 1000, let audio, audibleTime() < audio.playback.endTime else { return end(reason) }
        // The farewell arrived ahead of the close: let it play out first.
        serverClosed = true
        tasks.append(Task { [weak self] in
            let deadline = ContinuousClock.now + Self.farewellLimit
            while ContinuousClock.now < deadline {
                guard let self, !Task.isCancelled else { return }
                guard let audio = self.audio, self.audibleTime() < audio.playback.endTime else { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            self?.end(nil)
        })
    }

    private func fail(_ code: ConversationError) {
        guard !closing else { return }
        client.close()
        end(code)
    }

    /// Hang up: release the audio and report how the call ended.
    private func end(_ reason: ConversationError?) {
        guard !closing else { return }
        closing = true
        teardown()
        error = reason
        status = .ended
        updateState()
        onEnded(conversationID)
    }

    /// What to tell the user for a server error code that ends or refuses a
    /// call; `nil` when the generic message for that path fits.
    private static func reason(for serverCode: String?) -> ConversationError? {
        switch serverCode {
        case "IDLE_TIMEOUT", "SESSION_DURATION_EXCEEDED", "INPUT_AUDIO_LIMIT_EXCEEDED": .sessionLimit
        case "INSUFFICIENT_CREDITS": .noCredits
        case "RATE_LIMITED": .rateLimited
        default: nil
        }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func teardown() {
        bargeInTask?.cancel()
        for task in tasks { task.cancel() }
        tasks.removeAll()
        audio?.stop()
        audio = nil
        timeline.clear()
        captionQueue.removeAll()
        userSpeaking = false
        reply = .none
        micLevel = 0
        level = 0
        talkingWhileMuted = false
    }
}
