import OmsProtocol
import SwiftUI

/*
 * Screen entry points used by the app shell (RootView). The UI work implements the `...Impl`
 * views but MUST keep every signature below unchanged.
 */

/// A saved host as shown on the home screen.
struct HostEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let relayHost: String
    let canWrite: Bool
    let lastConnectedMs: Int64?
}

/// Saved hosts + pairing. `linkError` is shown under the paste field after `onPasteLink` fails
/// validation. `activeHostId` marks the host with a live session ("Open" instead of "Connect").
struct HomeScreen: View {
    let hosts: [HostEntry]
    let activeHostId: String?
    let linkError: String?
    let notificationsBlocked: Bool
    let onOpenHost: (HostEntry) -> Void
    let onScanQr: () -> Void
    let onPasteLink: (_ link: String, _ name: String) -> Void
    let onRenameHost: (HostEntry, String) -> Void
    let onDeleteHost: (HostEntry) -> Void
    let onRequestNotifications: () -> Void
    let onOpenDemo: () -> Void

    var body: some View {
        HomeScreenImpl(
            hosts: hosts,
            activeHostId: activeHostId,
            linkError: linkError,
            notificationsBlocked: notificationsBlocked,
            onOpenHost: onOpenHost,
            onScanQr: onScanQr,
            onPasteLink: onPasteLink,
            onRenameHost: onRenameHost,
            onDeleteHost: onDeleteHost,
            onRequestNotifications: onRequestNotifications,
            onOpenDemo: onOpenDemo
        )
    }
}

/// The live session: header, transcript, composer, pending dialogs, agents, toasts.
/// `onRescan` is offered when the room ended (`bye`) or failed, since a new link is needed.
struct SessionScreen: View {
    let state: SessionUiState
    let actions: RemoteActions
    let onBack: () -> Void
    let onDisconnect: () -> Void
    let onRescan: () -> Void

    var body: some View {
        SessionScreenImpl(state: state, actions: actions, onBack: onBack, onDisconnect: onDisconnect, onRescan: onRescan)
    }
}

/// Sample state for previews and the in-app demo (no relay needed).
func demoUiState() -> SessionUiState { buildDemoUiState() }

/// Actions that do nothing; used with `demoUiState()`.
final class NoopActions: RemoteActions, @unchecked Sendable {
    static let shared = NoopActions()

    func sendPrompt(_ text: String) {}
    func abort() {}
    func respond(reqId: Int64, value: String?) {}
    func agentCommand(agentId: String, command: AgentCommand, text: String?) {}
    func loadOlder() {}
    func dismissToast(id: Int64) {}
    func reconnectNow() {}
}
