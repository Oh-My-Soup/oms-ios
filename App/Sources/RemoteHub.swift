import Foundation
import Observation
import OmsProtocol
import UIKit

/// User-visible strings of the app shell (from the Android strings.xml).
enum AppStrings {
    static let sessionDefaultTitle = "oms session"
    static let notifNeedsInputPublic = "oms needs your input"
    static func notifApproveTitle(_ tool: String) -> String { "Approve \(tool)?" }
    static func notifAskingTitle(_ question: String) -> String { "oms is asking: \(question)" }
    static func notifTurnFinished(_ title: String) -> String { "Turn finished · \(title)" }
    static func notifSessionEnded(_ reason: String) -> String { "Session ended: \(reason)" }
    static let sessionEndedDefault = "the host closed the session"
    static let sessionFailedDefault = "the connection failed"

    static let errorEmptyLink = "Paste or scan a collab link."
    static let errorInvalidLink = "That is not a valid collab link."
    static let errorHostMissing = "That host was removed."
    static let errorLinkUnreadable = "This saved link can no longer be read. Scan the QR code again."
    static let errorLinkStoreFailed = "Couldn't store the link securely on this device."
    static func errorScanFailed(_ reason: String) -> String { "Couldn't scan: \(reason)" }
    static let errorQrEmpty = "That QR code has no text."

    // iOS only (no Android counterpart): background limits and camera permission.
    static let notifPausedTitle = "Connection paused"
    static let notifPausedBody = "iOS stopped the connection in the background. Open oms remote to reconnect."
    static let cameraDeniedTitle = "Camera access is off"
    static let cameraDeniedBody = "Allow camera access in Settings to scan the QR code that /collab prints, or paste the link instead."
    static let scanHint = "Point the camera at the QR code /collab prints."
    static let noCamera = "no camera is available"
}

/// A user-readable failure from `RemoteHub`.
struct RemoteHubError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/**
 * App-wide owner of the saved hosts and their live sessions (port of RemoteHub.kt, extended to
 * several rooms at once): every host can stay connected while another one is on screen.
 * `currentHostId` is the session the Session screen shows. Main-actor only.
 */
@MainActor
@Observable
final class RemoteHub {
    static let shared = RemoteHub()

    let store: LinkStore

    /// Sessions by host id. A session stays here after it ends or fails so the UI can show why;
    /// `disconnect` removes it.
    private(set) var sessions: [String: SessionStore] = [:]

    /// The host whose session the Session screen shows.
    private(set) var currentHostId: String?

    init() {
        store = LinkStore()
    }

    var hosts: [SavedHost] { store.hosts }

    /// The session on screen.
    var session: SessionStore? { currentHostId.flatMap { sessions[$0] } }

    /// Hosts with a session that has not ended or failed.
    var liveHostIds: Set<String> {
        Set(sessions.filter { !$0.value.isTerminal }.map(\.key))
    }

    var liveSessions: [SessionStore] { sessions.values.filter { !$0.isTerminal } }

    /**
     * Validates and saves a link found in `text` (see `LinkText.extract`). A link for an already
     * saved room replaces that host's link. A blank `name` keeps the old name or uses the relay host.
     */
    func addLink(_ text: String, name: String) throws -> SavedHost {
        if text.isWhitespaceOnly { throw RemoteHubError(AppStrings.errorEmptyLink) }
        let link: CollabLink
        do {
            link = try LinkText.extract(text)
        } catch let error as InvalidCollabLinkError {
            throw error
        } catch {
            throw RemoteHubError(AppStrings.errorInvalidLink)
        }
        do {
            return try store.upsert(link, name: name)
        } catch {
            print("RemoteHub: storing a link failed (\(type(of: error)))")
            throw RemoteHubError(AppStrings.errorLinkStoreFailed)
        }
    }

    func rename(_ hostId: String, to name: String) { store.rename(hostId, to: name) }

    /// Forgets a host, disconnecting it first.
    func delete(_ hostId: String) {
        disconnect(hostId)
        store.delete(hostId)
    }

    /// Shows `hostId`'s session: the live one if there is one, else a new connection.
    @discardableResult
    func connect(_ hostId: String) throws -> SessionStore {
        if let existing = sessions[hostId], !existing.isTerminal {
            currentHostId = hostId
            return existing
        }
        guard let host = store.host(id: hostId) else { throw RemoteHubError(AppStrings.errorHostMissing) }
        guard let raw = store.rawLink(for: host), let link = try? CollabSessions.parseLink(raw) else {
            throw RemoteHubError(AppStrings.errorLinkUnreadable)
        }
        let next = SessionStore(session: CollabSessions.open(link: link, deviceName: AppSettings.shared.resolvedDeviceName))
        next.onFinish = { [weak self] store, reason in self?.sessionFinished(store, reason: reason) }
        next.onTitle = { [weak self] title in self?.store.setTitle(hostId, title: title) }
        sessions.removeValue(forKey: hostId)?.close()
        sessions[hostId] = next
        currentHostId = hostId
        next.start()
        store.markConnected(hostId, atMs: nowMs())
        BackgroundKeeper.shared.refresh()
        return next
    }

    /// Leaves the room on screen and forgets its session.
    func disconnect() {
        if let currentHostId { disconnect(currentHostId) }
    }

    /// Leaves `hostId`'s room (if connected) and forgets its session.
    func disconnect(_ hostId: String) {
        guard let previous = sessions.removeValue(forKey: hostId) else { return }
        if currentHostId == hostId { currentHostId = nil }
        previous.close()
        if sessions.isEmpty { AppNotifications.cancelAllRequests() }
        if liveSessions.isEmpty { BackgroundKeeper.shared.sessionStopped() }
    }

    /// The session of a room, live or not.
    func session(roomId: String) -> SessionStore? {
        sessions.values.first { $0.roomId == roomId }
    }

    /// Puts the session of `roomId` on screen (a notification was tapped).
    @discardableResult
    func show(roomId: String) -> Bool {
        guard let (hostId, _) = sessions.first(where: { $0.value.roomId == roomId }) else { return false }
        currentHostId = hostId
        return true
    }

    /// A notification's Approve / Deny: only for the same room while the request is still pending.
    func respondFromNotification(roomId: String, reqId: Int64, label: String) {
        guard let target = session(roomId: roomId) else { return }
        guard target.session.state.pending.contains(where: { $0.reqId == reqId }) else { return }
        target.session.respond(reqId: reqId, value: label)
    }

    /// A session ended on its own (host `bye`, fatal error): Home offers Connect again; tell the user.
    private func sessionFinished(_ finished: SessionStore, reason: String) {
        // Disconnected by the user: no "ended" notice.
        guard sessions.values.contains(where: { $0 === finished }) else { return }
        AppNotifications.postSessionEnded(
            reason: reason,
            sessionTitle: AppNotifications.sessionTitle(finished.state),
            silent: AppNotifications.appIsActive
        )
        if liveSessions.isEmpty { BackgroundKeeper.shared.sessionStopped() }
    }
}

/**
 * Observable wrapper around one `RemoteSession`: mirrors `stateUpdates()` into `state` for SwiftUI
 * and turns `signals()` into notifications (the notification half of Android's CollabService).
 */
@MainActor
@Observable
final class SessionStore {
    let session: RemoteSession
    private(set) var state: SessionUiState

    /// Called once when the session reaches a terminal phase (whichever of state or signal comes first).
    @ObservationIgnored var onFinish: (@MainActor (SessionStore, String) -> Void)?
    /// Called when the agent session's title changes (to remember it on Home).
    @ObservationIgnored var onTitle: (@MainActor (String) -> Void)?
    @ObservationIgnored private var lastTitle: String?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var finished = false

    init(session: RemoteSession) {
        self.session = session
        self.state = session.state
    }

    var roomId: String { session.link.roomId }
    var isTerminal: Bool { state.connection.phase.isTerminal }

    /// Starts observing, then connects.
    func start() {
        let states = session.stateUpdates()
        let signals = session.signals()
        tasks.append(Task { [weak self] in
            for await next in states {
                guard let self else { return }
                self.apply(next)
            }
        })
        tasks.append(Task { [weak self] in
            for await signal in signals {
                guard let self else { return }
                self.handle(signal)
            }
        })
        session.start()
    }

    /// Stops observing and leaves the room. No "ended" notification follows.
    func close() {
        finished = true
        tasks.forEach { $0.cancel() }
        tasks = []
        session.close()
    }

    /// A request that arrived while the app was active got no notification; when the user leaves
    /// without answering, notify for everything still pending.
    func notifyPending() {
        let current = session.state
        guard !current.connection.phase.isTerminal else { return }
        let title = AppNotifications.sessionTitle(current)
        for request in current.pending {
            AppNotifications.postNeedsInput(roomId: roomId, sessionTitle: title, request: request)
        }
    }

    private func apply(_ next: SessionUiState) {
        state = next
        if let title = next.header?.title, !title.isWhitespaceOnly, title != "session", title != lastTitle {
            lastTitle = title
            onTitle?(title)
        }
        switch next.connection.phase {
        case .ended: finish(nonBlank(next.connection.message) ?? AppStrings.sessionEndedDefault)
        case .failed: finish(nonBlank(next.connection.message) ?? AppStrings.sessionFailedDefault)
        default: break
        }
    }

    private func handle(_ signal: SessionSignal) {
        switch signal {
        case .needsInput(let request):
            if !AppNotifications.appIsActive {
                AppNotifications.postNeedsInput(
                    roomId: roomId, sessionTitle: AppNotifications.sessionTitle(session.state), request: request
                )
            }
        case .requestResolved(let reqId):
            AppNotifications.cancelRequest(roomId: roomId, reqId: reqId)
        case .turnFinished(let title):
            if !AppNotifications.appIsActive {
                AppNotifications.postTurnFinished(
                    title: nonBlank(title) ?? AppNotifications.sessionTitle(session.state)
                )
            }
        case .ended(let reason):
            finish(nonBlank(reason) ?? AppStrings.sessionEndedDefault)
        case .failed(let message):
            finish(nonBlank(message) ?? AppStrings.sessionFailedDefault)
        }
    }

    private func finish(_ reason: String) {
        guard !finished else { return }
        finished = true
        onFinish?(self, reason)
    }

    private func nonBlank(_ text: String?) -> String? {
        guard let text, !text.isWhitespaceOnly else { return nil }
        return text
    }
}
