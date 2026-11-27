import Foundation

/// Assistant Core public voice protocol (`/v1/voice`), client side.
///
/// The app never sees the developer API key: a backend (the broker) creates a
/// session with it and hands back this single-use grant.
public struct VoiceSessionGrant: Decodable, Sendable, Equatable {
    public var id: String?
    public var model: String?
    public var token: String
    public var expiresAt: String?
    public var websocketURL: URL

    public init(id: String? = nil, model: String? = nil, token: String, expiresAt: String? = nil, websocketURL: URL) {
        self.id = id
        self.model = model
        self.token = token
        self.expiresAt = expiresAt
        self.websocketURL = websocketURL
    }

    enum CodingKeys: String, CodingKey {
        case id, model, token
        case expiresAt = "expires_at"
        case websocketURL = "websocket_url"
    }
}

public enum Emotion: String, CaseIterable, Sendable, Codable {
    case neutral, happy, laughing, loving, kissy, winking, cool, confident, relaxed, delicious
    case silly, thinking, sleepy, embarrassed, confused, surprised, shocked, sad, crying, angry
}

public enum ResponseStatus: String, Sendable, Decodable {
    case completed, cancelled, incomplete, failed
}

public struct VoiceServerError: Sendable, Equatable, Decodable {
    public var code: String
    public var message: String
    public var retryable: Bool

    public init(code: String, message: String, retryable: Bool) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }
}

/// A server JSON event. Unknown types decode to `.unknown`, as the protocol
/// may add events during Preview.
public enum ServerEvent: Sendable, Equatable {
    case sessionCreated(sessionID: String, conversationID: String?)
    case conversationCreated(conversationID: String)
    case speechStarted
    case speechStopped
    case transcriptDelta(String)
    case transcriptCompleted(String)
    /// A response began; it is active until its `responseCompleted`.
    case responseCreated
    case emotion(Emotion, emoji: String)
    case textDelta(String)
    case audioStarted
    case sentenceStart(text: String, displayText: String?)
    case audioStopped
    case toolCallStarted(name: String)
    case toolCallCompleted(name: String)
    case responseCompleted(status: ResponseStatus, text: String?)
    case metrics([String: Double])
    case error(VoiceServerError)
    case pong
    case unknown(String)
}

extension ServerEvent: Decodable {
    private enum Key: String, CodingKey {
        case type, sequence, session_id, conversation_id, delta, transcript, emotion, emoji
        case text, display_text, name, status, error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "session.created":
            self = .sessionCreated(
                sessionID: try c.decodeIfPresent(String.self, forKey: .session_id) ?? "",
                conversationID: try c.decodeIfPresent(String.self, forKey: .conversation_id))
        case "conversation.created":
            self = .conversationCreated(conversationID: try c.decode(String.self, forKey: .conversation_id))
        case "input_audio.speech_started": self = .speechStarted
        case "input_audio.speech_stopped": self = .speechStopped
        case "transcript.delta": self = .transcriptDelta(try c.decode(String.self, forKey: .delta))
        case "transcript.completed": self = .transcriptCompleted(try c.decode(String.self, forKey: .transcript))
        case "response.created": self = .responseCreated
        case "response.emotion":
            // An emotion this client does not know yet is not worth failing over.
            let raw = try c.decode(String.self, forKey: .emotion)
            guard let emotion = Emotion(rawValue: raw) else {
                self = .unknown(type)
                return
            }
            self = .emotion(emotion, emoji: try c.decodeIfPresent(String.self, forKey: .emoji) ?? "")
        case "response.text.delta": self = .textDelta(try c.decode(String.self, forKey: .delta))
        case "output_audio.started": self = .audioStarted
        case "output_audio.sentence_start":
            self = .sentenceStart(
                text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                displayText: try c.decodeIfPresent(String.self, forKey: .display_text))
        case "output_audio.stopped": self = .audioStopped
        case "response.tool_call.started": self = .toolCallStarted(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "response.tool_call.completed": self = .toolCallCompleted(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "response.completed":
            let raw = try c.decodeIfPresent(String.self, forKey: .status) ?? "completed"
            self = .responseCompleted(
                status: ResponseStatus(rawValue: raw) ?? .completed,
                text: try c.decodeIfPresent(String.self, forKey: .text))
        case "response.metrics":
            let all = try decoder.container(keyedBy: AnyKey.self)
            var metrics: [String: Double] = [:]
            for key in all.allKeys {
                if let value = try? all.decode(Double.self, forKey: key) { metrics[key.stringValue] = value }
            }
            metrics.removeValue(forKey: "sequence")
            self = .metrics(metrics)
        case "error": self = .error(try c.decode(VoiceServerError.self, forKey: .error))
        case "pong": self = .pong
        default: self = .unknown(type)
        }
    }

    /// Decodes one text frame; `nil` for malformed JSON.
    public static func decode(_ text: String) -> ServerEvent? {
        try? JSONDecoder().decode(ServerEvent.self, from: Data(text.utf8))
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Client JSON events.
public enum ClientEvent: Sendable, Equatable {
    case sessionStart(token: String, conversationID: String?)
    case inputAudioStart
    case inputText(String)
    case responseCancel
    case ping

    public var json: String {
        var object: [String: String]
        switch self {
        case let .sessionStart(token, conversationID):
            object = ["type": "session.start", "token": token]
            if let conversationID { object["conversation_id"] = conversationID }
        case .inputAudioStart: object = ["type": "input_audio.start"]
        case let .inputText(text): object = ["type": "input_text.create", "text": text]
        case .responseCancel: object = ["type": "response.cancel"]
        case .ping: object = ["type": "ping"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
