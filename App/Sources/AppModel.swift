import Foundation
import Observation
import OmsProtocol
import UIKit
import UserNotifications

/**
 * Navigation and pairing state (port of MainViewModel.kt plus the permission logic of
 * MainActivity.kt). Not persisted: a relaunched app always lands on Home (v1 does not
 * auto-reconnect).
 */
@MainActor
@Observable
final class AppModel {
    enum Screen { case home, session, demo }

    static let shared = AppModel()

    let hub: RemoteHub

    private(set) var screen: Screen = .home
    private(set) var linkError: String?
    private(set) var notificationsBlocked = false
    /// The QR scanner cover.
    var scannerPresented = false

    init() {
        hub = RemoteHub.shared
        // CI screenshots: `-OmsOpenDemo YES` launches straight into the demo (argument domain, not persisted).
        if LaunchSwitches.openDemo { screen = .demo }
    }

    /// Saved hosts, most recently connected first (never-connected last, in saved order), with the
    /// live state of their sessions.
    var hosts: [HostEntry] {
        if LaunchSwitches.demoHosts { return demoHostEntries() }
        return hub.hosts.enumerated()
            .sorted { a, b in
                let ta = a.element.lastConnectedMs ?? 0
                let tb = b.element.lastConnectedMs ?? 0
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map { _, host in
                let store = hub.sessions[host.id]
                let live = store.map { !$0.isTerminal } ?? false
                let state = live ? store?.state : nil
                var title = host.lastTitle
                if let current = state?.header?.title, !current.isWhitespaceOnly, current != "session" { title = current }
                return HostEntry(
                    id: host.id,
                    name: host.name,
                    relayHost: host.relayHost,
                    canWrite: host.canWrite,
                    lastConnectedMs: host.lastConnectedMs,
                    title: title,
                    status: HostStatus(state: state, live: live)
                )
            }
    }

    var session: SessionStore? { hub.session }

    // MARK: Home

    func openHost(_ host: HostEntry) { connect(host.id) }

    /// Leaves one host's room from Home.
    func disconnect(_ host: HostEntry) { hub.disconnect(host.id) }

    func pasteLink(_ text: String, name: String) { addAndConnect(text, name: name) }

    func onScanned(_ text: String) { addAndConnect(text, name: "") }

    /// iOS has no "share text to app" intent; links arrive as `omsremote://join?link=<percent-encoded link>`
    /// or as an https collab link opened with the app (universal link, if configured).
    func onOpenURL(_ url: URL) {
        guard let text = Self.linkText(from: url) else { return }
        addAndConnect(text, name: "")
    }

    /// Shows a pairing problem on Home.
    func showLinkError(_ message: String) {
        linkError = message
        screen = .home
    }

    func rename(_ host: HostEntry, to name: String) { hub.rename(host.id, to: name) }

    func delete(_ host: HostEntry) {
        hub.delete(host.id)
        leaveSessionIfGone()
    }

    /// From a notification: show that room's session (or the current one).
    func openSession(roomId: String? = nil) {
        if let roomId, hub.show(roomId: roomId) {
            screen = .session
        } else if session != nil {
            screen = .session
        }
    }

    func openDemo() { screen = .demo }

    func goHome() { screen = .home }

    func disconnect() {
        hub.disconnect()
        screen = .home
    }

    func startScan() { scannerPresented = true }

    func onScanOutcome(_ outcome: QrScanOutcome) {
        scannerPresented = false
        switch outcome {
        case .scanned(let text): onScanned(text)
        case .error(let message): showLinkError(message)
        case .cancelled: break
        }
    }

    // MARK: Notification permission

    /// Re-read whenever the app becomes active: the user may change it in Settings.
    func refreshNotificationState() {
        Task {
            let status = await AppNotifications.authorizationStatus()
            notificationsBlocked = AppNotifications.isBlocked(status)
        }
    }

    /// Home's "Allow notifications": the system prompt if iOS still shows it, else the app's Settings page.
    func requestNotifications() {
        Task {
            if await AppNotifications.authorizationStatus() == .notDetermined {
                await AppNotifications.requestAuthorization()
                refreshNotificationState()
            } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                _ = await UIApplication.shared.open(url)
            }
        }
    }

    /// Asks once, on the first successful connect (iOS shows the prompt only once anyway).
    private func askNotificationsOnFirstConnect() {
        Task {
            guard await AppNotifications.authorizationStatus() == .notDetermined else { return }
            await AppNotifications.requestAuthorization()
            refreshNotificationState()
        }
    }

    // MARK: Internals

    private func addAndConnect(_ text: String, name: String) {
        do {
            let host = try hub.addLink(text, name: name)
            connect(host.id)
        } catch {
            showLinkError(error.localizedDescription)
        }
    }

    private func connect(_ hostId: String) {
        do {
            try hub.connect(hostId)
            linkError = nil
            screen = .session
            askNotificationsOnFirstConnect()
        } catch {
            showLinkError(error.localizedDescription)
        }
    }

    private func leaveSessionIfGone() {
        if screen == .session, session == nil { screen = .home }
    }

    /// The link text carried by an opened URL, or nil when there is none.
    nonisolated static func linkText(from url: URL) -> String? {
        switch url.scheme?.lowercased() {
        case "omsremote":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let link = items.first(where: { $0.name == "link" })?.value, !link.isWhitespaceOnly else { return nil }
            return link
        case "https", "http", "wss", "ws":
            return url.absoluteString
        default:
            return nil
        }
    }
}
