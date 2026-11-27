import Foundation
import Synchronization
import Testing
@testable import MochiKit

final class FakeTransport: VoiceTransport, @unchecked Sendable {
    let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    var sentText: [String] = []
    var sentBinary: [Data] = []
    var pendingSends = 0
    var closedWith: Int?

    init() {
        (events, continuation) = AsyncStream.makeStream(of: TransportEvent.self)
    }

    func send(text: String) { sentText.append(text) }
    func send(binary: Data) { sentBinary.append(binary) }
    func close(code: Int, reason: String) {
        closedWith = code
        continuation.yield(.closed(code: code, reason: reason))
        continuation.finish()
    }

    func emit(_ event: TransportEvent) { continuation.yield(event) }
    func emit(json: String) { continuation.yield(.text(json)) }

    var sentJSON: [[String: String]] {
        sentText.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }
    }
}

private let grant = VoiceSessionGrant(token: "tok", websocketURL: URL(string: "ws://test/v1/voice")!)

@MainActor
@Suite struct VoiceClientTests {
    @Test func startsSessionThenOpensInput() async throws {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        async let connected: Void = client.connect(grant, conversationID: "conv-1")
        transport.emit(.open)
        transport.emit(json: #"{"type":"session.created","sequence":1,"session_id":"sess_1"}"#)
        try await connected
        #expect(transport.sentJSON.first == ["type": "session.start", "token": "tok", "conversation_id": "conv-1"])
        #expect(transport.sentJSON.last == ["type": "input_audio.start"])
        #expect(client.isConnected)
        client.close()
        #expect(transport.closedWith == 1000)
    }

    @Test func refusedSessionThrowsCloseCode() async {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        async let connected: Void = client.connect(grant)
        transport.emit(.open)
        transport.emit(.closed(code: 1008, reason: "invalid token"))
        do {
            try await connected
            Issue.record("expected the connection to fail")
        } catch {
            #expect(error as? VoiceConnectError == VoiceConnectError(code: 1008, reason: "invalid token"))
        }
    }

    @Test func refusalCarriesTheServerCode() async {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        async let connected: Void = client.connect(grant, conversationID: "gone")
        transport.emit(.open)
        transport.emit(json: #"{"type":"error","sequence":1,"error":{"code":"CONVERSATION_NOT_FOUND","message":"x","retryable":false}}"#)
        transport.emit(.closed(code: 1008, reason: ""))
        do {
            try await connected
            Issue.record("expected the connection to fail")
        } catch {
            #expect((error as? VoiceConnectError)?.serverCode == "CONVERSATION_NOT_FOUND")
        }
    }

    @Test func keepsTheErrorThatPrecedesAClose() async throws {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        var closes: [(Int, String?)] = []
        client.onClose = { code, _ in closes.append((code, client.lastError?.code)) }
        async let connected: Void = client.connect(grant)
        transport.emit(.open)
        transport.emit(json: #"{"type":"session.created","sequence":1,"session_id":"s"}"#)
        try await connected
        // An earlier error followed by other events says nothing about the close.
        transport.emit(json: #"{"type":"error","sequence":2,"error":{"code":"NO_SPEECH","message":"x","retryable":true}}"#)
        transport.emit(json: #"{"type":"response.completed","sequence":3,"status":"failed"}"#)
        #expect(client.lastError == nil)
        transport.emit(json: #"{"type":"error","sequence":4,"error":{"code":"IDLE_TIMEOUT","message":"x","retryable":false}}"#)
        transport.emit(.closed(code: 1008, reason: ""))
        try await Task.sleep(for: .milliseconds(50))
        #expect(closes.count == 1)
        #expect(closes.first?.0 == 1008)
        #expect(closes.first?.1 == "IDLE_TIMEOUT")
    }

    @Test func forwardsEventsAudioAndClose() async throws {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        var events: [ServerEvent] = []
        var audio: [Data] = []
        var closes: [Int] = []
        client.onEvent = { events.append($0) }
        client.onAudio = { audio.append($0) }
        client.onClose = { code, _ in closes.append(code) }
        async let connected: Void = client.connect(grant)
        transport.emit(.open)
        transport.emit(json: #"{"type":"session.created","sequence":1,"session_id":"s"}"#)
        try await connected
        transport.emit(json: #"{"type":"response.emotion","sequence":2,"emotion":"laughing","emoji":"😆"}"#)
        transport.emit(.binary(Data([1, 0, 2, 0])))
        transport.emit(json: "not json")
        transport.emit(.closed(code: 1011, reason: ""))
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.contains(.emotion(.laughing, emoji: "😆")))
        #expect(audio == [Data([1, 0, 2, 0])])
        #expect(closes == [1011])
        #expect(!client.isConnected)
    }

    @Test func dropsMicFramesWhenBehind() async throws {
        let transport = FakeTransport()
        let client = VoiceClient { _ in transport }
        client.sendAudio(Data([0, 0])) // before the session: ignored
        async let connected: Void = client.connect(grant)
        transport.emit(.open)
        transport.emit(json: #"{"type":"session.created","sequence":1,"session_id":"s"}"#)
        try await connected
        client.sendAudio(Data([0, 0]))
        transport.pendingSends = 100
        client.sendAudio(Data([0, 0]))
        #expect(transport.sentBinary.count == 1)
        #expect(client.droppedFrames == 1)
    }
}

@Suite struct ProtocolTests {
    @Test func decodesEvents() {
        #expect(ServerEvent.decode(#"{"type":"input_audio.speech_started","sequence":3}"#) == .speechStarted)
        #expect(ServerEvent.decode(#"{"type":"response.created","sequence":3,"response_id":"resp_1"}"#) == .responseCreated)
        #expect(ServerEvent.decode(#"{"type":"output_audio.sentence_start","sequence":4,"text":"Chào","display_text":"Chào 👋"}"#)
            == .sentenceStart(text: "Chào", displayText: "Chào 👋"))
        #expect(ServerEvent.decode(#"{"type":"response.completed","sequence":5,"status":"cancelled"}"#)
            == .responseCompleted(status: .cancelled, text: nil))
        #expect(ServerEvent.decode(#"{"type":"error","sequence":6,"error":{"code":"IDLE_TIMEOUT","message":"x","retryable":false}}"#)
            == .error(VoiceServerError(code: "IDLE_TIMEOUT", message: "x", retryable: false)))
        #expect(ServerEvent.decode(#"{"type":"something.new","sequence":7}"#) == .unknown("something.new"))
        #expect(ServerEvent.decode(#"{"type":"response.emotion","sequence":8,"emotion":"ecstatic","emoji":"🤩"}"#) == .unknown("response.emotion"))
        #expect(ServerEvent.decode(#"{"type":"response.metrics","sequence":9,"e2e_latency_ms":1390}"#) == .metrics(["e2e_latency_ms": 1390]))
    }

    @Test func decodesGrant() throws {
        let json = #"{"id":"sess_1","model":"m","token":"t","expires_at":"2026-10-20T08:32:00Z","websocket_url":"wss://api.example.com/v1/voice"}"#
        let grant = try JSONDecoder().decode(VoiceSessionGrant.self, from: Data(json.utf8))
        #expect(grant.websocketURL.absoluteString == "wss://api.example.com/v1/voice")
    }

    @Test func stripsEmojiAndCuesEmotion() {
        #expect(strippingEmoji("Chào bạn 👋🏽 nhé ❤️") == "Chào bạn nhé")
        #expect(strippingEmoji("Room #3 costs 100") == "Room #3 costs 100")
        #expect(EmotionCues.emotion(in: "Haha, đúng rồi!") == .laughing)
        #expect(EmotionCues.emotion(in: "Xin lỗi, mình không biết.") == .sad)
        #expect(EmotionCues.emotion(in: "Tuyệt vời!") == .happy)
        #expect(EmotionCues.emotion(in: "buồnngủ") == nil)
        #expect(EmotionCues.emotion(in: "The weather is fine.") == nil)
        #expect(EmotionCues.emotion(forEmojiIn: "😄 Bunnies can turn their ears") == .happy)
        #expect(EmotionCues.emotion(forEmojiIn: "Ôi không ☹️") == .sad)
        #expect(EmotionCues.emotion(forEmojiIn: "Good job 👍🏽 😎") == .cool)
        #expect(EmotionCues.emotion(forEmojiIn: "❤️") == .loving)
        #expect(EmotionCues.emotion(forEmojiIn: "Hả 😵‍💫") == .confused)
        #expect(EmotionCues.emotion(forEmojiIn: "Room #3, 100%") == nil)
    }
}

@Suite struct BehaviorTests {
    @Test func staysFiniteAndBlinks() {
        let behavior = CharacterBehavior(seed: 42)
        var minOpen: Float = 1
        for i in 0..<(60 * 20) {
            let state: CharacterState = i < 600 ? .idle : .speaking
            let mouth = state == .speaking ? MouthShape(open: 0.6, spread: 0.2, energy: 0.7, rms: 0.1) : .rest
            let pose = behavior.update(1 / 60, BehaviorInput(state: state, mouth: mouth))
            minOpen = min(minOpen, pose.face.eyeOpen.x)
            #expect(pose.body.yaw.isFinite && pose.body.lift.isFinite && pose.face.mouthOpen.isFinite)
            #expect(pose.face.mouthOpen >= 0 && pose.face.mouthOpen <= 1)
        }
        #expect(minOpen < 0.2)
    }

    @Test func emotionDecaysToBaseline() {
        let behavior = CharacterBehavior(seed: 1)
        behavior.setEmotion(.surprised, seconds: 1)
        for _ in 0..<30 { _ = behavior.update(1 / 60, BehaviorInput(state: .listening)) }
        #expect(behavior.emotion == .surprised)
        for _ in 0..<90 { _ = behavior.update(1 / 60, BehaviorInput(state: .listening)) }
        #expect(behavior.emotion == .happy)
    }
}
