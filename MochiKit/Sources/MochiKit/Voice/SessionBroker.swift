import Foundation

public enum VoiceMode: String, Sendable, Codable {
    /// Speech recognition, chat model, speech synthesis; emotion events.
    case standard
    /// A speech-to-speech model.
    case realtime
}

public enum SessionBrokerError: Error, Equatable {
    /// The broker or the API asked us to slow down.
    case rateLimited(retryAfter: TimeInterval?)
    /// The broker refused or failed; `code` is its error code when it sent one.
    case failed(status: Int, code: String?)
    /// No response (offline, wrong address, TLS).
    case unreachable
}

/// Asks a backend for a single-use voice session.
///
/// The developer API key stays on that backend (the assistant-character broker
/// or your own server); the app only ever sees the short-lived token.
public struct SessionBroker: Sendable {
    public var endpoint: URL
    public var session: URLSession

    public init(endpoint: URL, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    public func createSession(mode: VoiceMode) async throws(SessionBrokerError) -> VoiceSessionGrant {
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(#"{"mode":"\#(mode.rawValue)"}"#.utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw .unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 {
            let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw .rateLimited(retryAfter: retry)
        }
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.code
            throw .failed(status: status, code: code)
        }
        guard let grant = try? JSONDecoder().decode(VoiceSessionGrant.self, from: data) else {
            throw .failed(status: status, code: "INVALID_BROKER_RESPONSE")
        }
        return grant
    }

    private struct ErrorBody: Decodable {
        var code: String?
    }
}
