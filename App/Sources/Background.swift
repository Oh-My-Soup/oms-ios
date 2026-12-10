import Foundation
import OmsProtocol
import UIKit

/**
 * Keeps the live session going after the app leaves the screen, as far as iOS allows
 * (the iOS stand-in for Android's CollabService foreground service).
 *
 * LIMITATION: iOS has no equivalent of a foreground service. A regular app cannot keep a
 * WebSocket open indefinitely in the background: `beginBackgroundTask` buys a short grace period
 * (typically ~30 seconds on current iOS, never guaranteed), after which the app is suspended and
 * the socket goes silent. VoIP/PushKit or `UIBackgroundModes` audio/location would be App Review
 * violations for this use, and a remote push needs a server the relay doesn't have. So:
 * - Approvals and "turn finished" notifications only arrive during that grace period.
 * - When the grace period runs out while the session is still live, a quiet notification tells
 *   the user the connection is paused.
 * - On returning to the foreground the session reconnects at once (`reconnectNow`) instead of
 *   waiting for its backoff timer; the host replays the snapshot, so nothing is lost except the
 *   notifications.
 * - A notification's Approve / Deny action wakes the app briefly; it answers only if the session
 *   still shows that request (it may have been suspended, in which case the request comes back
 *   when the app is opened).
 */
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()

    private var sessionTask: UIBackgroundTaskIdentifier = .invalid
    private var briefTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Starts following app lifecycle notifications. Idempotent.
    func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeeper.shared.didEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeeper.shared.willEnterForeground() }
        })
    }

    /// The session ended or was closed: nothing left to keep alive.
    func sessionStopped() {
        endSessionTask()
    }

    /// Keeps the app running for a few seconds so an answer from a notification action is sent.
    func holdBriefly() {
        endBriefTask()
        let id = UIApplication.shared.beginBackgroundTask(withName: "oms-respond") {
            MainActor.assumeIsolated { BackgroundKeeper.shared.endBriefTask() }
        }
        briefTask = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if self.briefTask == id { self.endBriefTask() }
        }
    }

    // MARK: Lifecycle

    private func didEnterBackground() {
        guard let store = RemoteHub.shared.session, !store.isTerminal else { return }
        store.notifyPending()
        guard sessionTask == .invalid else { return }
        sessionTask = UIApplication.shared.beginBackgroundTask(withName: "oms-session") {
            MainActor.assumeIsolated { BackgroundKeeper.shared.expired() }
        }
    }

    private func expired() {
        if let store = RemoteHub.shared.session, !store.isTerminal {
            AppNotifications.postBackgroundPaused(sessionTitle: AppNotifications.sessionTitle(store.state))
        }
        endSessionTask()
    }

    private func willEnterForeground() {
        endSessionTask()
        AppNotifications.cancelBackgroundPaused()
        guard let store = RemoteHub.shared.session else { return }
        if store.session.state.connection.phase == .reconnecting {
            store.session.reconnectNow()
        }
    }

    private func endSessionTask() {
        guard sessionTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(sessionTask)
        sessionTask = .invalid
    }

    private func endBriefTask() {
        guard briefTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(briefTask)
        briefTask = .invalid
    }
}
