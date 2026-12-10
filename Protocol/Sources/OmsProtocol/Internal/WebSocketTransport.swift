import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Receives one socket's events. Called on any thread; implementations only enqueue.
protocol WebSocketListener: AnyObject, Sendable {
    func onOpen()
    func onBinary(_ data: Data)
    func onText(_ text: String)
    /// The socket is gone: a close frame (`code`, `reason`) or a failure (1006). Called at most once.
    func onClosed(code: Int, reason: String)
}

/// One client WebSocket, already connecting when the factory returns it.
protocol WebSocketTransport: AnyObject, Sendable {
    func send(_ data: Data)
    /// Graceful close; no further listener calls are needed afterwards.
    func close(code: Int, reason: String?)
    /// Abort without a close handshake.
    func cancel()
}

/// Opens a transport to `url` reporting to `listener`. Throws when the URL cannot be used.
typealias WebSocketTransportFactory = @Sendable (URL, WebSocketListener) throws -> WebSocketTransport

/// `URLSessionWebSocketTask` transport with the native-client keepalive (spec 2.5): a protocol PING
/// every 15 s, and close 1006 "relay stopped responding" after 40 s without any inbound traffic.
final class URLSessionTransport: NSObject, WebSocketTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let factory: WebSocketTransportFactory = { url, listener in
        try URLSessionTransport(url: url, listener: listener)
    }

    struct UnsupportedURL: Error {}

    static let pingIntervalMs: Int64 = 15_000
    static let silenceLimitMs: Int64 = 40_000

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "oms.collab.websocket")
    private let listener: WebSocketListener
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var pingTimer: DispatchSourceTimer?
    private var lastInbound = DispatchTime.now()
    private var closed = false
    private var finished = false

    init(url: URL, listener: WebSocketListener) throws {
        guard let scheme = url.scheme?.lowercased(), ["ws", "wss"].contains(scheme), url.host != nil else {
            throw UnsupportedURL()
        }
        self.listener = listener
        super.init()
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
        task = session.webSocketTask(with: url)
        task.resume()
        receive()
    }

    // MARK: WebSocketTransport

    func send(_ data: Data) {
        guard !isFinished else { return }
        task.send(.data(data)) { [weak self] error in
            guard let self, let error else { return }
            self.report(code: 1006, reason: error.localizedDescription)
        }
    }

    func close(code: Int, reason: String?) {
        guard markFinished() else { return }
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.map { Data($0.utf8) })
        teardown()
    }

    func cancel() {
        guard markFinished() else { return }
        task.cancel()
        teardown()
    }

    // MARK: Internals

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished || closed
    }

    /// True the first time: the owner closed the socket; no listener calls follow.
    private func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    private func teardown() {
        queue.async { [self] in
            pingTimer?.cancel()
            pingTimer = nil
        }
        session.finishTasksAndInvalidate()
    }

    /// Reports the socket's end once, unless the owner closed it first.
    private func report(code: Int, reason: String) {
        lock.lock()
        let first = !closed && !finished
        closed = true
        lock.unlock()
        guard first else { return }
        listener.onClosed(code: code, reason: reason)
        task.cancel()
        teardown()
    }

    private func touch() {
        queue.async { [self] in lastInbound = .now() }
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                self.touch()
                if !self.isFinished {
                    switch message {
                    case .data(let data): self.listener.onBinary(data)
                    case .string(let text): self.listener.onText(text)
                    @unknown default: break
                    }
                }
                self.receive()
            case .failure(let error):
                // A close frame usually reaches `didCloseWith` too; give it a moment to win with its code.
                let code = self.task.closeCode
                if code != .invalid {
                    self.report(code: code.rawValue, reason: Self.reasonText(self.task.closeReason))
                } else {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
                        let late = self.task.closeCode
                        if late != .invalid {
                            self.report(code: late.rawValue, reason: Self.reasonText(self.task.closeReason))
                        } else {
                            self.report(code: 1006, reason: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private static func reasonText(_ data: Data?) -> String {
        data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func startKeepalive() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = DispatchTimeInterval.milliseconds(Int(Self.pingIntervalMs))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.keepalive() }
        lastInbound = .now()
        pingTimer = timer
        timer.resume()
    }

    /// Runs on `queue`.
    private func keepalive() {
        guard !isFinished else { return }
        let silentMs = (DispatchTime.now().uptimeNanoseconds - lastInbound.uptimeNanoseconds) / 1_000_000
        if silentMs >= UInt64(Self.silenceLimitMs) {
            report(code: 1006, reason: "relay stopped responding")
            return
        }
        task.sendPing { [weak self] error in
            if error == nil { self?.touch() }
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard !isFinished else { return }
        startKeepalive()
        listener.onOpen()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        report(code: closeCode.rawValue, reason: Self.reasonText(reason))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let code = webSocketCloseCode
        if code != .invalid {
            report(code: code.rawValue, reason: Self.reasonText(self.task.closeReason))
        } else {
            report(code: 1006, reason: error?.localizedDescription ?? "")
        }
    }

    private var webSocketCloseCode: URLSessionWebSocketTask.CloseCode { task.closeCode }
}
