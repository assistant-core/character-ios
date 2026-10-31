import Foundation
import Synchronization

public enum TransportEvent: Sendable, Equatable {
    case open
    case text(String)
    case binary(Data)
    /// The socket closed; `code` is the WebSocket close code (1006 when the
    /// connection dropped without a close frame).
    case closed(code: Int, reason: String)
}

/// Minimal socket surface, so tests can supply a fake.
public protocol VoiceTransport: AnyObject, Sendable {
    /// Ends after `.closed`.
    var events: AsyncStream<TransportEvent> { get }
    /// Messages handed to the socket but not yet written.
    var pendingSends: Int { get }
    func send(text: String)
    func send(binary: Data)
    func close(code: Int, reason: String)
}

/// `URLSessionWebSocketTask` transport. Native apps send no `Origin` header,
/// so the server's browser-origin allowlist does not apply to them.
public final class URLSessionVoiceTransport: NSObject, VoiceTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    public let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private let pending = Atomic<Int>(0)
    private let finished = Atomic<Bool>(false)

    public init(url: URL) {
        (events, continuation) = AsyncStream.makeStream(of: TransportEvent.self, bufferingPolicy: .unbounded)
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        // The delegate queue only forwards events; keep it off the main thread.
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        task = session.webSocketTask(with: url)
        // Server frames are at most 256 KiB of audio or 16 KiB of JSON.
        task.maximumMessageSize = 1 << 20
        task.resume()
        receive()
    }

    public var pendingSends: Int { pending.load(ordering: .relaxed) }

    public func send(text: String) { send(.string(text)) }

    public func send(binary: Data) { send(.data(binary)) }

    private func send(_ message: URLSessionWebSocketTask.Message) {
        pending.add(1, ordering: .relaxed)
        task.send(message) { [weak self] error in
            guard let self else { return }
            self.pending.subtract(1, ordering: .relaxed)
            if error != nil { self.finish(code: self.closeCode, reason: "") }
        }
    }

    public func close(code: Int, reason: String) {
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: Data(reason.utf8))
        finish(code: code, reason: reason)
        session.finishTasksAndInvalidate()
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(.string(text)):
                self.continuation.yield(.text(text))
                self.receive()
            case let .success(.data(data)):
                self.continuation.yield(.binary(data))
                self.receive()
            case .success:
                self.receive()
            case .failure:
                self.finish(code: self.closeCode, reason: self.closeReason)
            }
        }
    }

    private var closeCode: Int {
        let code = task.closeCode
        return code == .invalid ? 1006 : code.rawValue
    }

    private var closeReason: String {
        task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func finish(code: Int, reason: String) {
        guard !finished.exchange(true, ordering: .acquiringAndReleasing) else { return }
        continuation.yield(.closed(code: code, reason: reason))
        continuation.finish()
    }

    // MARK: URLSessionWebSocketDelegate

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        continuation.yield(.open)
    }

    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        finish(code: closeCode.rawValue, reason: reason.map { String(decoding: $0, as: UTF8.self) } ?? "")
        session.finishTasksAndInvalidate()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(code: closeCode, reason: closeReason)
        session.finishTasksAndInvalidate()
    }
}
