import Foundation

/// One guest connection to a collab room (spec 2, 4).
///
/// Every input (socket callbacks, timers, user actions) is handled in order on one private serial
/// queue, so transport threads only enqueue (spec 9.10) and the `SessionReducer` needs no locking.
/// The published state and the stream continuations sit behind a lock so `state`, `stateUpdates()`
/// and `signals()` work from any thread.
final class CollabSession: RemoteSession, @unchecked Sendable {
    private enum Input {
        case start
        case close
        case retryNow
        /// Reopen immediately, without backoff (protocol downgrade).
        case reconnect
        case opened(gen: Int)
        case binary(gen: Int, data: Data)
        case closed(gen: Int, code: Int, reason: String)
        case retryDue(token: Int64)
        case timerFired(SessionTimer, token: Int64)
        /// A user action; `fallback` edits the published state once the session has ended.
        case action((SessionReducer) -> Void, fallback: ((inout SessionUiState) -> Void)?)
    }

    let link: CollabLink
    private let deviceName: String
    private let transportFactory: WebSocketTransportFactory
    private let clock: @Sendable () -> Int64
    private let random: @Sendable () -> Double
    private let queue = DispatchQueue(label: "oms.collab.session")
    private let cipher: RoomCipher

    // Queue-confined.
    private var reducer: SessionReducer!
    private var effects: Effects!
    private var outbox: [SessionSignal] = []
    private var running = false
    private var buffered: [Input] = []
    private var socket: WebSocketTransport?
    private var socketOpen = false
    private var generation = 0
    private var attempt = 0
    private var retryMissingRoom = false
    private var retryWork: DispatchWorkItem?
    private var retryToken: Int64 = 0
    private var terminated = false
    private var timerWork: [SessionTimer: DispatchWorkItem] = [:]

    // Lock-protected.
    private let lock = NSRecursiveLock()
    private var started = false
    private var published: SessionUiState
    private var streamsFinished = false
    private var stateContinuations: [UUID: AsyncStream<SessionUiState>.Continuation] = [:]
    private var signalContinuations: [UUID: AsyncStream<SessionSignal>.Continuation] = [:]

    init(
        link: CollabLink,
        deviceName: String,
        transportFactory: @escaping WebSocketTransportFactory,
        clock: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.link = link
        self.deviceName = deviceName
        self.transportFactory = transportFactory
        self.clock = clock
        self.random = random
        self.cipher = RoomCipher(key: link.key)
        let effects = Effects()
        let reducer = SessionReducer(link: link, deviceName: deviceName, effects: effects, clock: clock)
        self.published = reducer.uiState()
        self.reducer = reducer
        self.effects = effects
        effects.session = self
    }

    deinit {
        // Dropped without close(): nothing references the socket any more, so abort it.
        socket?.cancel()
        lock.lock()
        for continuation in stateContinuations.values { continuation.finish() }
        for continuation in signalContinuations.values { continuation.finish() }
        lock.unlock()
    }

    // MARK: RemoteSession

    var state: SessionUiState {
        lock.lock()
        defer { lock.unlock() }
        return published
    }

    func stateUpdates() -> AsyncStream<SessionUiState> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            lock.lock()
            defer { lock.unlock() }
            continuation.yield(published)
            if streamsFinished {
                continuation.finish()
                return
            }
            let id = UUID()
            stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.stateContinuations[id] = nil
                self.lock.unlock()
            }
        }
    }

    func signals() -> AsyncStream<SessionSignal> {
        AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            lock.lock()
            defer { lock.unlock() }
            if streamsFinished {
                continuation.finish()
                return
            }
            let id = UUID()
            signalContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.signalContinuations[id] = nil
                self.lock.unlock()
            }
        }
    }

    func start() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        queue.async { [self] in
            running = true
            handle(.start)
            let pending = buffered
            buffered = []
            for input in pending { receive(input) }
        }
    }

    func close() {
        lock.lock()
        if !started {
            // Never started: nothing will ever run, so finish now.
            started = true
            lock.unlock()
            queue.sync { [self] in
                buffered = []
                handle(.close)
            }
            return
        }
        lock.unlock()
        enqueue(.close)
    }

    func sendPrompt(_ text: String) { post { $0.sendPrompt(text) } }

    func abort() { post { $0.abort() } }

    func respond(reqId: Int64, value: String?) { post { $0.respond(reqId: reqId, value: value) } }

    func agentCommand(agentId: String, command: AgentCommand, text: String?) {
        post { $0.agentCommand(agentId: agentId, command: command, text: text) }
    }

    func loadOlder() { post { $0.loadOlder() } }

    func watchAgent(_ agentId: String?) { post { $0.watchAgent(agentId) } }

    func dismissToast(id: Int64) {
        // After the session ends nothing drives the reducer; toasts can still be dismissed.
        enqueue(.action({ $0.dismissToast(id: id) }, fallback: { $0.toasts.removeAll { $0.id == id } }))
    }

    func reconnectNow() { enqueue(.retryNow) }

    func runCommand(_ text: String) { post { $0.runCommand(text) } }

    func cancelCommandRun(id: Int64) { post { $0.cancelCommandRun(id: id) } }

    func complete(_ text: String) { post { $0.complete(text) } }

    func loadModels() { post { $0.loadModels() } }

    func searchModels(_ query: String) { post { $0.searchModels(query) } }

    func setModel(provider: String, id: String) { post { $0.setModel(provider: provider, id: id) } }

    func setThinking(_ level: String) { post { $0.setThinking(level) } }

    func dismissCommandRun(id: Int64) {
        enqueue(.action({ $0.dismissCommandRun(id: id) }, fallback: { $0.commandRuns.removeAll { $0.id == id } }))
    }

    func rewind(entryId: String) { post { $0.rewind(entryId: entryId) } }

    func consumeRewoundPrompt(id: Int64) {
        enqueue(.action({ $0.consumeRewoundPrompt(id: id) }, fallback: { state in
            if state.rewoundPrompt?.id == id { state.rewoundPrompt = nil }
        }))
    }

    private func post(_ action: @escaping (SessionReducer) -> Void) {
        enqueue(.action(action, fallback: nil))
    }

    private func enqueue(_ input: Input) {
        queue.async { [self] in receive(input) }
    }

    // MARK: Actor (runs on `queue`)

    private func receive(_ input: Input) {
        if terminated {
            if case .action(_, let fallback?) = input {
                lock.lock()
                fallback(&published)
                lock.unlock()
            }
            return
        }
        if !running {
            buffered.append(input)
            return
        }
        handle(input)
    }

    private func handle(_ input: Input) {
        switch input {
        case .start:
            reducer.start()
            connect()
        case .close:
            reducer.end(Self.reasonClosed)
        case .retryNow:
            if !terminated && socket == nil && retryWork != nil { connect() }
        case .reconnect:
            if !terminated && socket == nil { connect() }
        case .opened(let gen):
            onOpened(gen)
        case .binary(let gen, let data):
            onBinary(gen, data)
        case .closed(let gen, let code, let reason):
            onClosed(gen, code, reason)
        case .retryDue(let token):
            if token == retryToken && !terminated && socket == nil { connect() }
        case .timerFired(let timer, let token):
            timerWork[timer] = nil
            reducer.onTimer(timer, token: token)
        case .action(let block, _):
            block(reducer)
        }
        publish()
    }

    /// State first, then the signals it caused, so observers reacting to a signal see the new state.
    private func publish() {
        let next = reducer.uiState()
        let signals = outbox
        outbox = []
        lock.lock()
        defer { lock.unlock() }
        if streamsFinished { return }
        let changed = next != published
        published = next
        if changed {
            for continuation in stateContinuations.values { continuation.yield(next) }
        }
        for signal in signals {
            for continuation in signalContinuations.values { continuation.yield(signal) }
        }
        if next.connection.phase.isTerminal {
            streamsFinished = true
            let states = stateContinuations.values
            let signalStreams = signalContinuations.values
            stateContinuations = [:]
            signalContinuations = [:]
            for continuation in states { continuation.finish() }
            for continuation in signalStreams { continuation.finish() }
        }
    }

    private func connect() {
        retryWork?.cancel()
        retryWork = nil
        retryToken += 1
        generation += 1
        let gen = generation
        socketOpen = false
        reducer.onConnecting()
        guard let url = URL(string: "\(link.roomUrl)?role=guest") else {
            reducer.fail(Self.errBadUrl)
            socket = nil
            return
        }
        do {
            socket = try transportFactory(url, Listener(session: self, gen: gen))
        } catch {
            reducer.fail(Self.errBadUrl)
            socket = nil
        }
    }

    private func onOpened(_ gen: Int) {
        if gen != generation || terminated { return }
        socketOpen = true
        if !retryMissingRoom { attempt = 0 }
        reducer.onSocketOpen()
    }

    private func onBinary(_ gen: Int, _ data: Data) {
        if gen != generation || terminated { return }
        guard let envelope = Envelope.unpack(data) else { return }
        let plaintext: Data
        do {
            plaintext = try cipher.open(envelope.sealed)
        } catch {
            reducer.fail(Self.errDecrypt)
            return
        }
        retryMissingRoom = false
        attempt = 0
        let frame = HostFrames.decode(String(decoding: plaintext, as: UTF8.self))
        reducer.onFrame(frame)
    }

    /// Close-code policy of spec 2.4. A 4004 is retried after a 4001 or once the guest has joined
    /// (the host usually returns to the same room); on the first join it is fatal.
    private func onClosed(_ gen: Int, _ code: Int, _ reason: String) {
        if gen != generation || terminated { return }
        generation += 1 // the rest of this socket's callbacks are stale
        socket = nil
        socketOpen = false
        if code == Self.closeRoomClosed || (code == Self.closeNoRoom && (retryMissingRoom || reducer.hasJoined)) {
            retryMissingRoom = true
            reducer.onSocketLost(Self.reasonHostAway)
            scheduleRetry()
        } else if code == Self.closeNoRoom {
            reducer.fail(Self.errNoRoom)
        } else if code == Self.closeRoomFull {
            reducer.fail(Self.errRoomFull)
        } else if code == Self.closeHostTaken {
            reducer.fail(Self.errHostTaken)
        } else {
            reducer.onSocketLost(reason.isNotBlank ? "Connection lost: \(reason)" : "Connection lost (code \(code))")
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        let base = min(Self.backoffBaseMs << Int64(min(attempt, 15)), Self.backoffMaxMs)
        attempt += 1
        let delayMs = Int64(Double(base) * (0.75 + random() * 0.5))
        reducer.onRetryScheduled(attempt: attempt, atMs: clock() + delayMs)
        retryToken += 1
        let token = retryToken
        let work = DispatchWorkItem { [weak self] in self?.receive(.retryDue(token: token)) }
        retryWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
    }

    private func closeSocket() {
        generation += 1
        socketOpen = false
        socket?.close(code: 1000, reason: nil)
        socket = nil
    }

    /// The reducer's side effects; every call happens on `queue`.
    private final class Effects: SessionEffects {
        weak var session: CollabSession?

        func send(_ frame: JSONObject) {
            guard let session, let socket = session.socket, session.socketOpen else { return }
            socket.send(Envelope.pack(session.cipher.seal(GuestFrames.encode(frame))))
        }

        func signal(_ signal: SessionSignal) {
            session?.outbox.append(signal)
        }

        func schedule(_ timer: SessionTimer, token: Int64, delayMs: Int64) {
            guard let session else { return }
            session.timerWork.removeValue(forKey: timer)?.cancel()
            let work = DispatchWorkItem { [weak session] in session?.receive(.timerFired(timer, token: token)) }
            session.timerWork[timer] = work
            session.queue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
        }

        func cancel(_ timer: SessionTimer) {
            session?.timerWork.removeValue(forKey: timer)?.cancel()
        }

        func reconnect() {
            // Stale the current socket now so none of its remaining frames are applied; the
            // reconnect itself runs as the next input, outside the reducer call.
            guard let session else { return }
            session.retryWork?.cancel()
            session.retryWork = nil
            session.closeSocket()
            session.enqueue(.reconnect)
        }

        func shutdown() {
            guard let session else { return }
            session.terminated = true
            session.retryWork?.cancel()
            session.retryWork = nil
            for work in session.timerWork.values { work.cancel() }
            session.timerWork.removeAll()
            session.closeSocket()
        }
    }

    /// Runs on transport threads: only enqueue, never block.
    private final class Listener: WebSocketListener, @unchecked Sendable {
        private weak var session: CollabSession?
        private let gen: Int

        init(session: CollabSession, gen: Int) {
            self.session = session
            self.gen = gen
        }

        func onOpen() { session?.enqueue(.opened(gen: gen)) }

        func onBinary(_ data: Data) { session?.enqueue(.binary(gen: gen, data: data)) }

        func onText(_ text: String) {
            // Relay control (`room-closed`) is always followed by close 4001, which drives retry.
        }

        func onClosed(code: Int, reason: String) { session?.enqueue(.closed(gen: gen, code: code, reason: reason)) }
    }

    // MARK: Constants

    private static let backoffBaseMs: Int64 = 1_000
    private static let backoffMaxMs: Int64 = 30_000
    static let closeAbnormal = 1006
    private static let closeRoomClosed = 4001
    private static let closeNoRoom = 4004
    private static let closeHostTaken = 4009
    private static let closeRoomFull = 4029

    static let reasonClosed = "Disconnected"
    static let reasonHostAway = "The host disconnected; waiting for it to come back"
    static let errDecrypt = "Could not decrypt a frame from the host (wrong key or corrupted data)"
    static let errNoRoom = "No such room: the host is not sharing this session (the link may be stale)"
    static let errRoomFull = "The room is full"
    static let errHostTaken = "The relay refused the connection: a host is already connected"
    static let errBadUrl = "The link's relay address is not a valid URL"
}
