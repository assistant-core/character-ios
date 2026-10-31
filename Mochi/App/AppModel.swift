import Foundation
import MochiKit
import Observation
import QuartzCore

/// App state: the current call, the character's performance, and settings.
@MainActor
@Observable
final class AppModel {
    private(set) var conversation: Conversation?
    var captionsOn = true
    /// Before the first call the character greets the visitor in the bubble.
    private(set) var greeting = true
    var sessionURL: URL {
        didSet { UserDefaults.standard.set(sessionURL.absoluteString, forKey: Self.sessionURLKey) }
    }
    /// Takes effect from the next call.
    var voiceMode: VoiceMode {
        didSet { UserDefaults.standard.set(voiceMode.rawValue, forKey: Self.voiceModeKey) }
    }

    @ObservationIgnored let behavior = CharacterBehavior(seed: UInt32.random(in: 1...0xFFFF))
    @ObservationIgnored var reducedMotion = false
    @ObservationIgnored var theme: StageTheme = .light
    /// Touch point relative to the head, -1...1 (y up), while touching.
    @ObservationIgnored private var pointer: SIMD2<Float>?
    @ObservationIgnored private var pointerAt = -Double.infinity
    @ObservationIgnored private var lastPoke = -Double.infinity
    @ObservationIgnored private let launchedAt = CACurrentMediaTime()
    @ObservationIgnored private var greeted = false
    @ObservationIgnored private var lastConversation: (id: String, endedAt: Date)?

    /// Calls ended this recently pick up the same conversation.
    private static let continueWithin: TimeInterval = 5 * 60
    private static let sessionURLKey = "sessionURL"
    private static let voiceModeKey = "voiceMode"

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.sessionURLKey).flatMap(URL.init(string:))
        sessionURL = saved ?? Self.defaultSessionURL
        voiceMode = UserDefaults.standard.string(forKey: Self.voiceModeKey).flatMap(VoiceMode.init(rawValue:)) ?? .standard
    }

    /// The broker that mints voice sessions, from the build configuration.
    static var defaultSessionURL: URL {
        let configured = Bundle.main.object(forInfoDictionaryKey: "MochiSessionURL") as? String
        return configured.flatMap(URL.init(string:)) ?? URL(string: "http://localhost:3040/api/session")!
    }

    var status: ConversationStatus { conversation?.status ?? .idle }
    var isLive: Bool { status == .live || status == .connecting }

    // MARK: Call

    func toggleCall() {
        if isLive { endCall() } else { startCall() }
    }

    func startCall() {
        greeting = false
        let conversation = Conversation(broker: SessionBroker(endpoint: sessionURL), mode: voiceMode)
        conversation.onEmotion = { [weak self] emotion, seconds in
            self?.behavior.setEmotion(emotion, seconds: seconds)
        }
        conversation.onEnded = { [weak self] id in
            if let id { self?.lastConversation = (id, Date()) }
        }
        self.conversation = conversation
        let previous = lastConversation.flatMap { Date().timeIntervalSince($0.endedAt) < Self.continueWithin ? $0.id : nil }
        Task { await conversation.start(continuing: previous) }
    }

    func endCall() {
        conversation?.stop()
    }

    // MARK: Character

    /// Where the user's finger is, in view-normalized coordinates (-1...1, y up).
    func point(at location: SIMD2<Float>) {
        // Relative to the head on screen, so gaze converges on the finger.
        let x = location.x * 1.4
        let y = (location.y - 0.1) * 1.4
        pointer = [min(1, max(-1, x)), min(1, max(-1, y))]
        pointerAt = CACurrentMediaTime()
    }

    /// Poking the character makes it giggle.
    func poke() -> Bool {
        let now = CACurrentMediaTime()
        guard now - lastPoke > 0.7 else { return false }
        lastPoke = now
        behavior.cue(.giggle)
        return true
    }

    /// One frame of the character's performance.
    func frame(_ dt: Float) -> StageFrame {
        let now = CACurrentMediaTime()
        if !greeted && now - launchedAt > 0.9 {
            greeted = true
            behavior.cue(.wave)
        }
        let live = conversation?.status == .live
        let input = BehaviorInput(
            state: conversation?.characterState ?? .idle,
            mouth: conversation?.mouth() ?? .rest,
            micLevel: live && conversation?.muted == false ? conversation?.micLevel ?? 0 : 0,
            pointer: now - pointerAt < 2.5 ? pointer : nil,
            reducedMotion: reducedMotion)
        return StageFrame(pose: behavior.update(dt, input), theme: theme)
    }
}
