import SwiftUI
import UIKit
import UserNotifications

/*
 * Settings (a short take on oms's settings): transcript display, appearance, notifications,
 * haptics, the device name the host sees, and About. Presented as a sheet from Home and from
 * the session's More menu. Values live in `AppSettings.shared` and apply immediately.
 */
struct SettingsView: View {
    /// Shown as "Try demo" in About; nil hides it (e.g. while a live session is open).
    var onOpenDemo: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Bindable private var settings = AppSettings.shared
    @State private var permission: UNAuthorizationStatus?

    init(onOpenDemo: (() -> Void)? = nil) {
        self.onOpenDemo = onOpenDemo
    }

    var body: some View {
        NavigationStack {
            Form {
                transcriptSection
                appearanceSection
                notificationsSection
                generalSection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await refreshPermission() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshPermission() } }
        }
    }

    // MARK: Sections

    private var transcriptSection: some View {
        Section {
            Toggle(isOn: $settings.hideThinking) {
                Label { Text("Hide Thinking Blocks") } icon: { IconTile("brain", color: .purple) }
            }
            Toggle(isOn: $settings.hideToolActivity) {
                Label { Text("Hide Tool Activity") } icon: { IconTile("wrench.and.screwdriver.fill", color: .gray) }
            }
            Toggle(isOn: $settings.expandToolOutput) {
                Label { Text("Expand Tool Output") } icon: { IconTile("rectangle.expand.vertical", color: .blue) }
            }
            .disabled(settings.hideToolActivity)
            Toggle(isOn: $settings.showTokenUsage) {
                Label { Text("Show Token Usage") } icon: { IconTile("gauge.with.dots.needle.50percent", color: .teal) }
            }
        } header: {
            Text("Transcript")
        } footer: {
            Text("Token usage is the context meter next to the model in the session title.")
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker(selection: $settings.theme) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            } label: {
                Label { Text("Appearance") } icon: { IconTile("circle.lefthalf.filled", color: .indigo) }
            }
        }
    }

    private var notificationsSection: some View {
        Section {
            permissionRow
            Toggle(isOn: $settings.notifyApprovals) {
                Label { Text("Approvals & Questions") } icon: { IconTile("checkmark.shield.fill", color: .orange) }
            }
            Toggle(isOn: $settings.notifyTurnFinished) {
                Label { Text("Turn Finished") } icon: { IconTile("flag.checkered", color: .green) }
            }
            Toggle(isOn: $settings.notifySessionEnded) {
                Label { Text("Session Ended") } icon: { IconTile("xmark.circle.fill", color: .red) }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Sent while oms remote is in the background, so you can answer the agent from the lock screen.")
        }
    }

    @ViewBuilder
    private var permissionRow: some View {
        let blocked = permission.map(AppNotifications.isBlocked) ?? false
        HStack {
            Label {
                Text("Allow Notifications")
            } icon: {
                IconTile("bell.badge.fill", color: .red)
            }
            Spacer()
            if let permission {
                if blocked {
                    Button(permission == .notDetermined ? "Turn On" : "Open Settings") {
                        Task { await allowNotifications() }
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text("On")
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
        }
    }

    private var generalSection: some View {
        Section {
            Toggle(isOn: $settings.stayConnected) {
                Label { Text("Stay Connected in Background") } icon: { IconTile("antenna.radiowaves.left.and.right", color: .green) }
            }
            Toggle(isOn: $settings.haptics) {
                Label { Text("Haptics") } icon: { IconTile("iphone.radiowaves.left.and.right", color: .pink) }
            }
            LabeledContent {
                TextField(UIDevice.current.name, text: $settings.deviceName)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            } label: {
                Label { Text("Device Name") } icon: { IconTile("iphone", color: .gray) }
            }
        } header: {
            Text("General")
        } footer: {
            Text("Stay Connected keeps sessions live while oms remote is in the background, so approvals and questions still arrive. It plays silent audio while a session is connected, which uses some battery. Device Name is shown to the host and applies to the next connection.")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent {
                Text(appVersion)
            } label: {
                Label { Text("Version") } icon: { IconTile("info", color: .gray) }
            }
            if let onOpenDemo {
                Button {
                    dismiss()
                    onOpenDemo()
                } label: {
                    Label { Text("Try Demo").foregroundStyle(Color.primary) } icon: { IconTile("play.fill", color: .indigo) }
                }
            }
            if let source = URL(string: "https://github.com/Oh-My-Soup/oms-ios") {
                Button {
                    openURL(source)
                } label: {
                    HStack {
                        Label { Text("Source Code").foregroundStyle(Color.primary) } icon: {
                            IconTile("chevron.left.forwardslash.chevron.right", color: Color(.darkGray))
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        if let build, !build.isEmpty { return "\(version) (\(build))" }
        return version
    }

    private func refreshPermission() async {
        permission = await AppNotifications.authorizationStatus()
    }

    private func allowNotifications() async {
        if await AppNotifications.authorizationStatus() == .notDetermined {
            await AppNotifications.requestAuthorization()
            AppModel.shared.refreshNotificationState()
        } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            _ = await UIApplication.shared.open(url)
        }
        await refreshPermission()
    }
}

#Preview("Settings") {
    OmsTheme {
        SettingsView(onOpenDemo: {})
    }
}
