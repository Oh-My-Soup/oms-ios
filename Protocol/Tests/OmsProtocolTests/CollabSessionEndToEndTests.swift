import Foundation
import XCTest
@testable import OmsProtocol

/// A thread-safe FIFO with a blocking, timed `take`.
final class BlockingQueue<Element>: @unchecked Sendable {
    private let condition = NSCondition()
    private var items: [Element] = []

    func put(_ item: Element) {
        condition.lock()
        items.append(item)
        condition.signal()
        condition.unlock()
    }

    func take(timeout: TimeInterval = 10) -> Element? {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while items.isEmpty {
            if !condition.wait(until: deadline) { return nil }
        }
        return items.removeFirst()
    }
}

/// The relay+host end of one fake socket.
class FakeRoom: @unchecked Sendable {
    func onOpen(_ socket: FakeSocket) {}

    func onMessage(_ socket: FakeSocket, _ data: Data) {}
}

/// Plays relay and host: decrypts the guest's frames and answers with sealed host frames.
final class HostSide: FakeRoom, @unchecked Sendable {
    let frames = BlockingQueue<JSONObject>()
    private let lock = NSLock()
    private var _socket: FakeSocket?
    private let onFrame: (FakeSocket, JSONObject) -> Void

    init(onFrame: @escaping (FakeSocket, JSONObject) -> Void) {
        self.onFrame = onFrame
    }

    var socket: FakeSocket? {
        lock.lock()
        defer { lock.unlock() }
        return _socket
    }

    override func onOpen(_ socket: FakeSocket) {
        lock.lock()
        _socket = socket
        lock.unlock()
    }

    override func onMessage(_ socket: FakeSocket, _ data: Data) {
        let envelope = Envelope.unpack(data)!
        let plaintext = try! RoomCipher(key: Fixtures.key).open(envelope.sealed)
        let frame = JSON.parseObject(String(decoding: plaintext, as: UTF8.self))!
        frames.put(frame)
        onFrame(socket, frame)
    }
}

/// One in-memory WebSocket: the guest side is the `WebSocketTransport`, the host side is `room`.
final class FakeSocket: WebSocketTransport, @unchecked Sendable {
    private let room: FakeRoom?
    private let listener: WebSocketListener
    private let server = DispatchQueue(label: "fake.relay.socket")
    private let lock = NSLock()
    private var closed = false

    init(room: FakeRoom?, listener: WebSocketListener) {
        self.room = room
        self.listener = listener
        server.async { [self] in
            guard let room else {
                // No room enqueued: the upgrade fails like a refused handshake.
                hostClose(code: 1006, reason: "upgrade refused")
                return
            }
            listener.onOpen()
            room.onOpen(self)
        }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    // Guest side.

    func send(_ data: Data) {
        server.async { [self] in
            guard !isClosed else { return }
            room?.onMessage(self, data)
        }
    }

    func close(code: Int, reason: String?) {
        lock.lock()
        closed = true
        lock.unlock()
    }

    func cancel() { close(code: 1006, reason: nil) }

    // Host side.

    func sendHostFrame(_ json: String, cipher: RoomCipher = RoomCipher(key: Fixtures.key)) {
        let envelope = Envelope.pack(cipher.seal(Data(json.utf8)), peerId: 1)
        server.async { [self] in
            guard !isClosed else { return }
            listener.onBinary(envelope)
        }
    }

    func hostClose(code: Int, reason: String) {
        server.async { [self] in
            lock.lock()
            let wasClosed = closed
            closed = true
            lock.unlock()
            if !wasClosed { listener.onClosed(code: code, reason: reason) }
        }
    }
}

/// Hands each new connection the next enqueued room, like MockWebServer's response queue.
final class FakeRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var rooms: [FakeRoom] = []
    private var _urls: [URL] = []

    func enqueue(_ room: FakeRoom) {
        lock.lock()
        rooms.append(room)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _urls
    }

    var requestCount: Int { urls.count }

    var factory: WebSocketTransportFactory {
        { [self] url, listener in
            lock.lock()
            _urls.append(url)
            let room = rooms.isEmpty ? nil : rooms.removeFirst()
            lock.unlock()
            return FakeSocket(room: room, listener: listener)
        }
    }
}

final class PhaseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _phases: [Phase] = []
    private var task: Task<Void, Never>?
    private let done = BlockingQueue<Bool>()

    init(_ session: RemoteSession) {
        let stream = session.stateUpdates()
        task = Task { [self] in
            for await state in stream { append(state.connection.phase) }
            done.put(true)
        }
    }

    private func append(_ phase: Phase) {
        lock.lock()
        _phases.append(phase)
        lock.unlock()
    }

    var phases: [Phase] {
        lock.lock()
        defer { lock.unlock() }
        return _phases
    }

    /// True when the stream finished (it does after a terminal state).
    func awaitFinished(timeout: TimeInterval = 10) -> Bool { done.take(timeout: timeout) ?? false }
}

final class CollabSessionEndToEndTests: XCTestCase {
    private static let timeout: TimeInterval = 10
    private static let firstRetryMaxMs = 1_250

    private let relay = FakeRelay()

    private let welcome =
        #"{"t":"welcome","proto":5,"header":{"type":"session","id":"s1","title":"Fix login"},"#
            + #""state":{"isStreaming":false,"isAborting":false,"queuedMessageCount":0,"participants":[{"name":"alice","role":"host"}]},"#
            + #""agents":[],"entryCount":2,"history":{"beforeId":null,"afterId":null,"total":2}}"#

    private let firstEntry = #"{"type":"message","id":"e1","parentId":null,"timestamp":"t","message":{"role":"user","content":"deploy it"}}"#
    private let secondEntry =
        #"{"type":"message","id":"e2","parentId":"e1","timestamp":"t","message":{"role":"assistant","content":[{"type":"text","text":"Deploying"}],"stopReason":"stop"}}"#
    private var snapshot: String { #"{"t":"snapshot-chunk","final":true,"entries":[\#(firstEntry),\#(secondEntry)]}"# }

    private let approval =
        #"{"t":"ui-request","request":{"reqId":4,"kind":"select","title":"Allow tool: bash\nReason: deploy","options":["Approve","Deny"]}}"#

    /// A v5 room that paces the snapshot as `CollabHost` does: the second chunk is sent only once
    /// the guest acknowledged the first, so a guest that never acks never finishes joining.
    private func pacedRoom(afterSnapshot: @escaping (FakeSocket) -> Void = { _ in }) -> HostSide {
        let welcome = welcome, firstEntry = firstEntry, secondEntry = secondEntry
        return HostSide { ws, frame in
            switch frame.str("t") {
            case "hello":
                ws.sendHostFrame(welcome)
                ws.sendHostFrame(#"{"t":"snapshot-chunk","final":false,"entries":[\#(firstEntry)]}"#)
            case "snapshot-ack":
                if frame.long("chunks") == 1 {
                    ws.sendHostFrame(#"{"t":"snapshot-chunk","final":true,"entries":[\#(secondEntry)]}"#)
                    afterSnapshot(ws)
                }
            default:
                break
            }
        }
    }

    private func ack(_ chunks: Int) -> JSONObject { Fixtures.json(#"{"t":"snapshot-ack","chunks":\#(chunks)}"#) }

    private func link() -> CollabLink { Fixtures.link(roomUrl: "ws://relay.test:7466/r/\(Fixtures.roomId)") }

    private func awaitState(
        _ session: RemoteSession,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ predicate: (SessionUiState) -> Bool
    ) -> SessionUiState? {
        let deadline = Date().addingTimeInterval(Self.timeout)
        while Date() < deadline {
            let state = session.state
            if predicate(state) { return state }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTFail("timed out; last state: \(session.state.connection)", file: file, line: line)
        return nil
    }

    func testJoinsRendersSnapshotAndRejoinsAfterRoomClosed() throws {
        let firstRoom = pacedRoom { [approval] ws in ws.sendHostFrame(approval) }
        let secondRoom = pacedRoom()
        relay.enqueue(firstRoom)
        relay.enqueue(secondRoom)

        let session = CollabSession(link: link(), deviceName: "Pixel", transportFactory: relay.factory)
        let recorder = PhaseRecorder(session)
        session.start()
        session.start() // idempotent

        let expectedHello = Fixtures.json(#"{"t":"hello","proto":5,"name":"Pixel","history":"paged","writeToken":"oKGio6SlpqeoqaqrrK2urw"}"#)
        XCTAssertEqual(expectedHello, firstRoom.frames.take())
        // Every chunk is acknowledged, the final one included.
        XCTAssertEqual(ack(1), firstRoom.frames.take())
        XCTAssertEqual(ack(2), firstRoom.frames.take())
        let url = try XCTUnwrap(relay.urls.first)
        XCTAssertEqual("/r/\(Fixtures.roomId)", url.path)
        XCTAssertEqual("role=guest", url.query)

        let live = try XCTUnwrap(awaitState(session) { $0.connection.phase == .live && !$0.pending.isEmpty })
        XCTAssertEqual("Fix login", live.header?.title)
        XCTAssertEqual(["e1", "e2"], live.items.map(\.key))
        guard case .user(let first) = live.items[0] else { return XCTFail("not a user row") }
        XCTAssertEqual("deploy it", first.text)
        XCTAssertEqual(["bash"], live.pending.map(\.approvalTool))

        session.respond(reqId: 4, value: "Approve")
        XCTAssertEqual(Fixtures.json(#"{"t":"ui-response","reqId":4,"value":"Approve"}"#), firstRoom.frames.take())

        try XCTUnwrap(firstRoom.socket).hostClose(code: 4001, reason: "room closed")
        XCTAssertEqual(expectedHello, secondRoom.frames.take(), "every reconnect starts with a fresh hello")
        XCTAssertEqual(ack(1), secondRoom.frames.take(), "the chunk count restarts with each welcome")
        let rejoined = try XCTUnwrap(awaitState(session) { $0.connection.phase == .live && $0.pending.isEmpty })
        XCTAssertEqual(["e1", "e2"], rejoined.items.map(\.key))
        XCTAssertTrue(recorder.phases.contains(.reconnecting), "phases seen: \(recorder.phases)")

        session.close()
        XCTAssertEqual(.ended, awaitState(session) { $0.connection.phase == .ended }?.connection.phase)
        XCTAssertTrue(recorder.awaitFinished(), "state streams end after the terminal state")
        XCTAssertEqual(.ended, recorder.phases.last)
    }

    /// An oms 18.11 host (collab v3) refuses the v5 hello; the guest rejoins at once speaking v3.
    func testNegotiatesDownToAV3Host() throws {
        let refusingRoom = HostSide { ws, frame in
            if frame.str("t") == "hello" {
                ws.sendHostFrame(#"{"t":"error","message":"protocol mismatch: host speaks v3, guest sent v5"}"#)
            }
        }
        let snapshot = snapshot
        let v3Room = HostSide { ws, frame in
            guard frame.str("t") == "hello" else { return }
            ws.sendHostFrame(
                #"{"t":"welcome","proto":3,"header":{"type":"session","id":"s1","title":"Fix login"},"#
                    + #""state":{"isStreaming":false,"participants":[]},"agents":[],"entryCount":2}"#
            )
            ws.sendHostFrame(snapshot)
        }
        relay.enqueue(refusingRoom)
        relay.enqueue(v3Room)

        let session = CollabSession(link: link(), deviceName: "Pixel", transportFactory: relay.factory)
        let recorder = PhaseRecorder(session)
        session.start()

        XCTAssertEqual(5, refusingRoom.frames.take()?.long("proto"))
        XCTAssertEqual(
            Fixtures.json(#"{"t":"hello","proto":3,"name":"Pixel","writeToken":"oKGio6SlpqeoqaqrrK2urw"}"#),
            v3Room.frames.take()
        )
        let live = try XCTUnwrap(awaitState(session) { $0.connection.phase == .live })
        XCTAssertEqual(["e1", "e2"], live.items.map(\.key))
        XCTAssertFalse(live.hasOlder)
        let phases = recorder.phases
        XCTAssertTrue(!phases.contains(.reconnecting) && !phases.contains(.failed), "phases seen: \(phases)")
        session.close()
    }

    func testMissingRoomOnFirstJoinIsFatal() {
        final class MissingRoom: FakeRoom, @unchecked Sendable {
            override func onOpen(_ socket: FakeSocket) { socket.hostClose(code: 4004, reason: "no such room") }
        }
        let failed = joinAndAwaitFailure(MissingRoom())
        XCTAssertEqual(CollabSession.errNoRoom, failed?.connection.message)
    }

    func testUndecryptableFrameIsFatal() {
        final class WrongKeyRoom: FakeRoom, @unchecked Sendable {
            override func onMessage(_ socket: FakeSocket, _ data: Data) {
                socket.sendHostFrame(#"{"t":"bye","reason":"x"}"#, cipher: RoomCipher(key: Data(count: 32)))
            }
        }
        let failed = joinAndAwaitFailure(WrongKeyRoom())
        XCTAssertEqual(CollabSession.errDecrypt, failed?.connection.message)
    }

    /// Swift-port extra: signals reach `signals()` streams, and a session closed before `start()` ends at once.
    func testSignalsStreamAndCloseBeforeStart() throws {
        let room = pacedRoom { [approval] ws in ws.sendHostFrame(approval) }
        relay.enqueue(room)
        let session = CollabSession(link: link(), deviceName: "Pixel", transportFactory: relay.factory)
        let signals = BlockingQueue<SessionSignal>()
        let stream = session.signals()
        let task = Task {
            for await signal in stream { signals.put(signal) }
        }
        session.start()
        guard case .needsInput(let request)? = signals.take() else { return XCTFail("expected needsInput") }
        XCTAssertEqual(4, request.reqId)
        session.close()
        XCTAssertEqual(.ended(reason: CollabSession.reasonClosed), signals.take())
        task.cancel()

        let idle = CollabSession(link: link(), deviceName: "Pixel", transportFactory: relay.factory)
        idle.sendPrompt("ignored")
        idle.close()
        XCTAssertEqual(.ended, idle.state.connection.phase)
        idle.dismissToast(id: 1)
        XCTAssertEqual(1, relay.requestCount, "a session closed before start never connects")
    }

    /// Joins a room served by `room` and waits for `.failed`; asserts no reconnect was attempted.
    private func joinAndAwaitFailure(_ room: FakeRoom, file: StaticString = #filePath, line: UInt = #line) -> SessionUiState? {
        relay.enqueue(room)
        let session = CollabSession(link: link(), deviceName: "Pixel", transportFactory: relay.factory)
        session.start()
        let failed = awaitState(session, file: file, line: line) { $0.connection.phase == .failed }
        Thread.sleep(forTimeInterval: Double(Self.firstRetryMaxMs + 250) / 1000)
        XCTAssertEqual(1, relay.requestCount, "a fatal close must not reconnect", file: file, line: line)
        return failed
    }
}
