import Foundation

public struct VoiceConnectError: Error, Equatable {
    public var code: Int
    public var reason: String
    /// The server's error code (`CONVERSATION_NOT_FOUND`...) when it sent one
    /// before refusing the session.
    public var serverCode: String? = nil
}

/// One public voice WebSocket. Sends `session.start` with the single-use
/// token, opens continuous input, and turns frames into typed events.
@MainActor
public final class VoiceClient {
    public var onEvent: (ServerEvent) -> Void = { _ in }
    /// Output audio, PCM16 little-endian mono at the negotiated rate.
    public var onAudio: (Data) -> Void = { _ in }
    /// The socket closed after the session started.
    public var onClose: (Int, String) -> Void = { _, _ in }

    /// Mic frames dropped because the network fell behind.
    public private(set) var droppedFrames = 0
    /// The error event, while it is the last JSON event received. The server
    /// sends one just before it closes the socket for a reason (idle, limits,
    /// credits), so `onClose` and connect failures can tell why.
    public private(set) var lastError: VoiceServerError?

    private let makeTransport: (URL) -> any VoiceTransport
    private var transport: (any VoiceTransport)?
    private var pump: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    private var created = false
    /// Audio may flow only after `input_audio.start`.
    private var inputOpen = false
    private var pendingConnect: CheckedContinuation<Void, any Error>?

    /// Past this many unsent messages (~320 ms of mic audio) the network is
    /// behind; drop mic frames rather than build latency.
    private static let maxPendingSends = 8
    private static let connectTimeout: Duration = .seconds(15)
    private static let pingInterval: Duration = .seconds(25)

    public init(makeTransport: @escaping (URL) -> any VoiceTransport = { URLSessionVoiceTransport(url: $0) }) {
        self.makeTransport = makeTransport
    }

    /// Returns once the server sends `session.created` and continuous input is open.
    public func connect(_ grant: VoiceSessionGrant, conversationID: String? = nil) async throws {
        let transport = makeTransport(grant.websocketURL)
        self.transport = transport
        created = false
        lastError = nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            pendingConnect = continuation
            pump = Task { [weak self] in
                for await event in transport.events {
                    guard let self else { return }
                    self.handle(event, token: grant.token, conversationID: conversationID)
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: Self.connectTimeout)
                guard let self, !self.created, self.transport === transport else { return }
                self.fail(VoiceConnectError(code: 1006, reason: "timeout"))
                transport.close(code: 1000, reason: "timeout")
            }
        }
    }

    /// Session started and continuous input open.
    public var isConnected: Bool { inputOpen && transport != nil }

    public func sendAudio(_ pcm: Data) {
        guard let transport, inputOpen else { return }
        if transport.pendingSends > Self.maxPendingSends {
            droppedFrames += 1
            return
        }
        transport.send(binary: pcm)
    }

    public func sendText(_ text: String) {
        send(.inputText(text))
    }

    public func cancelResponse() {
        send(.responseCancel)
    }

    public func close() {
        stopPing()
        inputOpen = false
        pump?.cancel()
        pump = nil
        let transport = self.transport
        self.transport = nil
        transport?.close(code: 1000, reason: "client_closed")
        fail(VoiceConnectError(code: 1000, reason: "client_closed"))
    }

    private func handle(_ event: TransportEvent, token: String, conversationID: String?) {
        switch event {
        case .open:
            send(.sessionStart(token: token, conversationID: conversationID))
        case let .binary(data):
            onAudio(data)
        case let .text(text):
            guard let event = ServerEvent.decode(text) else { return }
            if case let .error(error) = event { lastError = error } else { lastError = nil }
            if case .sessionCreated = event, !created {
                created = true
                send(.inputAudioStart)
                inputOpen = true
                startPing()
                pendingConnect?.resume()
                pendingConnect = nil
            }
            onEvent(event)
        case let .closed(code, reason):
            stopPing()
            inputOpen = false
            transport = nil
            if pendingConnect != nil {
                fail(VoiceConnectError(code: code, reason: reason, serverCode: lastError?.code))
            } else {
                onClose(code, reason)
            }
        }
    }

    private func fail(_ error: VoiceConnectError) {
        pendingConnect?.resume(throwing: error)
        pendingConnect = nil
    }

    private func send(_ event: ClientEvent) {
        transport?.send(text: event.json)
    }

    private func startPing() {
        pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pingInterval)
                guard !Task.isCancelled else { return }
                self?.send(.ping)
            }
        }
    }

    private func stopPing() {
        pinger?.cancel()
        pinger = nil
    }
}
