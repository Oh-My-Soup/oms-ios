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
 * App-wide owner of the saved hosts and the (single) live session (port of RemoteHub.kt).
 * At most one session exists; connecting replaces it. Main-actor only.
 */
@MainActor
@Observable
final class RemoteHub {
    static let shared = RemoteHub()

    let store: LinkStore

    /// The host with a live (not ended/failed) session, or nil.
    private(set) var activeHostId: String?

    /// The current session. It stays set after it ends or fails so the UI can show why; `disconnect` clears it.
    private(set) var session: SessionStore?

    /// The host `session` belongs to, even after the session ended (until `disconnect`).
    @ObservationIgnored private var sessionHostId: String?

    init() {
        store = LinkStore()
    }

    var hosts: [SavedHost] { store.hosts }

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

    /// Forgets a host, disconnecting first if the current session belongs to it.
    func delete(_ hostId: String) {
        if sessionHostId == hostId { disconnect() }
        store.delete(hostId)
    }

    /// Closes any current session and opens a new one to `hostId`.
    @discardableResult
    func connect(_ hostId: String) throws -> SessionStore {
        guard let host = store.host(id: hostId) else { throw RemoteHubError(AppStrings.errorHostMissing) }
        guard let raw = store.rawLink(for: host), let link = try? CollabSessions.parseLink(raw) else {
            throw RemoteHubError(AppStrings.errorLinkUnreadable)
        }
        let next = SessionStore(session: CollabSessions.open(link: link, deviceName: AppSettings.shared.resolvedDeviceName))
        next.onFinish = { [weak self] store, reason in self?.sessionFinished(store, reason: reason) }
        replaceSession(next, hostId: hostId)
        next.start()
        store.markConnected(hostId, atMs: nowMs())
        return next
    }

    /// Leaves the room (if any) and forgets the session.
    func disconnect() { replaceSession(nil, hostId: nil) }

    /// A notification's Approve / Deny: only for the same room while the request is still pending.
    func respondFromNotification(roomId: String, reqId: Int64, label: String) {
        guard let current = session, current.roomId == roomId else { return }
        guard current.session.state.pending.contains(where: { $0.reqId == reqId }) else { return }
        current.session.respond(reqId: reqId, value: label)
    }

    private func replaceSession(_ next: SessionStore?, hostId: String?) {
        let previous = session
        // Publish the new session before closing the old one: observers ignore the old one's end.
        session = next
        activeHostId = hostId
        sessionHostId = hostId
        if let previous, previous !== next {
            previous.close()
            // Its requests die with it.
            AppNotifications.cancelAllRequests()
        }
        if next == nil { BackgroundKeeper.shared.sessionStopped() }
    }

    /// The session ended on its own (host `bye`, fatal error): Home offers Connect again; tell the user.
    private func sessionFinished(_ finished: SessionStore, reason: String) {
        // Replaced or disconnected by the user: no "ended" notice.
        guard session === finished else { return }
        activeHostId = nil
        AppNotifications.cancelAllRequests()
        AppNotifications.postSessionEnded(
            reason: reason,
            sessionTitle: AppNotifications.sessionTitle(finished.state),
            silent: AppNotifications.appIsActive
        )
        BackgroundKeeper.shared.sessionStopped()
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
