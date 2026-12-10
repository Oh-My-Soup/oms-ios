import Foundation

/// A parsed collab link. `key` is 32 bytes; `writeToken` is 16 bytes or nil for view-only links.
public struct CollabLink: Sendable, Hashable {
    /// WebSocket URL of the room without query, e.g. `wss://relay.example/r/AbCdEf1234`.
    public let roomUrl: String
    public let roomId: String
    public let key: Data
    public let writeToken: Data?
    /// The original text, trimmed, for storage and display.
    public let raw: String

    public init(roomUrl: String, roomId: String, key: Data, writeToken: Data?, raw: String) {
        self.roomUrl = roomUrl
        self.roomId = roomId
        self.key = key
        self.writeToken = writeToken
        self.raw = raw
    }

    public var canWrite: Bool { writeToken != nil }

    /// Host part of `roomUrl` for display (e.g. `laptop.tail1234.ts.net`).
    public var relayHost: String {
        var rest = Substring(roomUrl)
        if let range = rest.range(of: "://") { rest = rest[range.upperBound...] }
        if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
        return String(rest)
    }
}

/// A link that cannot be parsed; `message` is user-readable.
public struct InvalidCollabLinkError: Error, LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}

/// A live connection to one collab room. Create with `CollabSessions.open`.
///
/// Thread-safe: every member may be called from any thread (the UI calls from the main actor).
public protocol RemoteSession: RemoteActions {
    var link: CollabLink { get }

    /// The latest state snapshot.
    var state: SessionUiState { get }

    /// A new stream that yields the current state at once and then every change (conflated: a slow
    /// consumer only sees the newest state). Ends after the session reached a terminal phase and
    /// that state was delivered. Any number of streams may be open.
    func stateUpdates() -> AsyncStream<SessionUiState>

    /// A new stream of one-shot signals emitted from now on (not replayed).
    func signals() -> AsyncStream<SessionSignal>

    /// Open the socket and join. Idempotent.
    func start()

    /// Leave the room and stop reconnecting. Terminal: state becomes `.ended`.
    func close()
}

public enum CollabSessions {
    /// Parse any accepted link form (spec section 1): bare `<roomId>.<secret>`, `host/r/<id>.<secret>`,
    /// ws/wss/http/https URLs, browser links `https://web/#<inner link>`, and `oms join "<link>"`.
    /// - Throws: `InvalidCollabLinkError` with a user-readable message.
    public static func parseLink(_ input: String) throws -> CollabLink {
        try CollabLinks.parse(input)
    }

    /// Create a session; `deviceName` is sent as `hello.name`. Call `start()` to connect.
    public static func open(link: CollabLink, deviceName: String) -> RemoteSession {
        CollabSession(link: link, deviceName: deviceName, transportFactory: URLSessionTransport.factory)
    }
}
