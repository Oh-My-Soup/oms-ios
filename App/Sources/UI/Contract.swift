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
    /// The agent session's title (live, or the last one seen).
    var title: String? = nil
    var status = HostStatus()
}

/// What Home shows about a host's session.
struct HostStatus: Hashable {
    /// Connected (or reconnecting) right now.
    var live = false
    var reconnecting = false
    var working = false
    var needsInput = 0
    /// "Allow bash?" / the question, for the first pending request.
    var pendingSummary: String?
    var model: String?
    var thinking: String?
    var contextPercent: Double?
    var runningSubagents = 0

    init() {}

    init(state: SessionUiState?, live: Bool) {
        self.live = live
        guard let state, live else { return }
        reconnecting = state.connection.phase != .live
        working = state.header?.isStreaming == true
        needsInput = state.pending.count
        if let first = state.pending.first {
            if first.isApproval {
                pendingSummary = "Allow \(first.approvalTool ?? "tool")?"
            } else {
                pendingSummary = first.title.split(separator: "\n").first.map(String.init)
            }
        }
        model = state.header?.modelName ?? state.header?.modelId
        thinking = state.header?.thinkingLevel
        contextPercent = state.header?.contextPercent
        runningSubagents = state.agents.filter { $0.kind != "main" && $0.status == "running" }.count
    }
}

/// Saved hosts + pairing. `linkError` is shown under the paste field after `onPasteLink` fails
/// validation. Each host carries its session's live status; several can be connected at once.
struct HomeScreen: View {
    let hosts: [HostEntry]
    let linkError: String?
    let notificationsBlocked: Bool
    let onOpenHost: (HostEntry) -> Void
    let onScanQr: () -> Void
    let onPasteLink: (_ link: String, _ name: String) -> Void
    let onRenameHost: (HostEntry, String) -> Void
    let onDeleteHost: (HostEntry) -> Void
    let onDisconnectHost: (HostEntry) -> Void
    let onRequestNotifications: () -> Void
    let onOpenDemo: () -> Void

    var body: some View {
        HomeScreenImpl(
            hosts: hosts,
            linkError: linkError,
            notificationsBlocked: notificationsBlocked,
            onOpenHost: onOpenHost,
            onScanQr: onScanQr,
            onPasteLink: onPasteLink,
            onRenameHost: onRenameHost,
            onDeleteHost: onDeleteHost,
            onDisconnectHost: onDisconnectHost,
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

/// Demo actions: only following a subagent does something (shows a canned transcript).
final class DemoActions: RemoteActions, @unchecked Sendable {
    let onWatch: @MainActor (String?) -> Void

    init(onWatch: @escaping @MainActor (String?) -> Void) { self.onWatch = onWatch }

    func sendPrompt(_ text: String) {}
    func abort() {}
    func respond(reqId: Int64, value: String?) {}
    func agentCommand(agentId: String, command: AgentCommand, text: String?) {}
    func loadOlder() {}
    func dismissToast(id: Int64) {}
    func reconnectNow() {}
    func watchAgent(_ agentId: String?) {
        MainActor.assumeIsolated { onWatch(agentId) }
    }
}
