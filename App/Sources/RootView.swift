import OmsProtocol
import SwiftUI

/**
 * Switches Home / Session / Demo as root views (port of MainActivity.kt's content). The session
 * screens bring their own NavigationStack, so nothing here wraps or pushes them.
 */
struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        OmsTheme {
            ZStack {
                switch model.screen {
                case .session:
                    if let store = model.session {
                        SessionRoute(store: store, model: model)
                            .id(ObjectIdentifier(store))
                            .transition(.move(edge: .trailing))
                    } else {
                        homeRoute
                    }
                case .demo:
                    DemoRoute(model: model)
                        .transition(.move(edge: .trailing))
                case .home:
                    homeRoute
                }
            }
            .animation(.snappy, value: model.screen)
        }
        .fullScreenCover(isPresented: $model.scannerPresented) {
            QrScannerView { model.onScanOutcome($0) }
        }
        .onOpenURL { model.onOpenURL($0) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.refreshNotificationState() }
        }
    }

    private var homeRoute: some View {
        HomeScreen(
            hosts: model.hosts,
            linkError: model.linkError,
            notificationsBlocked: model.notificationsBlocked,
            onOpenHost: { model.openHost($0) },
            onScanQr: { model.startScan() },
            onPasteLink: { link, name in model.pasteLink(link, name: name) },
            onRenameHost: { host, name in model.rename(host, to: name) },
            onDeleteHost: { model.delete($0) },
            onDisconnectHost: { model.disconnect($0) },
            onRequestNotifications: { model.requestNotifications() },
            onOpenDemo: { model.openDemo() }
        )
    }
}

/// Observes one session store, so only this subtree re-renders on state updates.
private struct SessionRoute: View {
    let store: SessionStore
    let model: AppModel

    var body: some View {
        SessionScreen(
            state: store.state,
            actions: store.session,
            onBack: { model.goHome() },
            onDisconnect: { model.disconnect() },
            onRescan: { model.startScan() }
        )
    }
}

/// The in-app demo: sample state, actions do nothing.
private struct DemoRoute: View {
    let model: AppModel
    @State private var state: SessionUiState = {
        var state = demoUiState()
        // CI screenshot of the question sheet: put the ask question first.
        if LaunchSwitches.demoSheet == "question" { state.pending.reverse() }
        return state
    }()

    var body: some View {
        SessionScreen(
            state: state,
            actions: DemoActions { id in
                state.agentView = id.map { demoAgentTranscript(agentId: $0) }
            },
            onBack: { model.goHome() },
            onDisconnect: { model.goHome() },
            onRescan: { model.startScan() }
        )
    }
}
