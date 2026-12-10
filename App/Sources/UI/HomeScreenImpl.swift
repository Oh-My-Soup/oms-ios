import SwiftUI

/*
 * Home (port of HomeScreenImpl.kt, restyled as a first-party iOS 26 screen): saved hosts in an
 * inset-grouped list with Settings-style icon tiles (tap to Connect / Open, swipe or long-press
 * to rename/delete), a notifications row when they're off, an empty state with the pairing steps,
 * a toolbar with Settings and a More menu (Try demo, Paste a link), and a floating glass bar with
 * Paste a link / Scan QR. The paste flow is a medium-detent sheet with a Form; Settings is a sheet.
 */
struct HomeScreenImpl: View {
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

    @State private var pasteOpen = false
    @State private var pasteLink = ""
    @State private var pasteName = ""
    @State private var renameTarget: HostEntry?
    @State private var renameText = ""
    @State private var deleteTarget: HostEntry?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            List {
                if notificationsBlocked {
                    Section {
                        NotificationsRow(onAllow: onRequestNotifications)
                    }
                }
                if hosts.isEmpty {
                    EmptyHosts()
                } else {
                    Section {
                        ForEach(hosts) { host in
                            hostRow(host)
                        }
                    } header: {
                        Text("Hosts")
                    } footer: {
                        Text("Run /collab in oms on your computer to share a session, then scan its QR code.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("oms remote")
            .toolbar { toolbarContent }
            .safeAreaBar(edge: .bottom) { actionBar }
            .sheet(isPresented: $pasteOpen) {
                PasteLinkSheet(
                    link: $pasteLink,
                    name: $pasteName,
                    linkError: linkError,
                    onConnect: { onPasteLink(pasteLink.homeTrimmed, pasteName.homeTrimmed) },
                    onCancel: { pasteOpen = false }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(onOpenDemo: onOpenDemo)
            }
        }
        .onAppear {
            if LaunchSwitches.consumeOpenSettings() { showSettings = true }
        }
        // A pairing problem (bad paste, scan error) shows in the paste sheet, like Android's paste section.
        .onChange(of: linkError, initial: true) { _, error in
            guard error != nil else { return }
            // Let a dismissing scanner cover finish first, or the sheet presentation is dropped.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                pasteOpen = true
            }
        }
        .appHaptic(trigger: linkError) { _, error in error != nil ? SensoryFeedback.error : nil }
        .alert("Rename host", isPresented: isPresent($renameTarget), presenting: renameTarget) { host in
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { onRenameHost(host, renameText.homeTrimmed) }
                .disabled(renameText.homeTrimmed.isEmpty)
        }
        .alert(
            deleteTarget.map { "Delete “\($0.name)”?" } ?? "",
            isPresented: isPresent($deleteTarget),
            presenting: deleteTarget
        ) { host in
            Button("Delete", role: .destructive) { onDeleteHost(host) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The saved link is removed from this phone. To reconnect you'll need to scan the QR code again.")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Try Demo", systemImage: "play.rectangle", action: onOpenDemo)
                Button("Paste a Link", systemImage: "link") { pasteOpen = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }

    // MARK: Rows

    private func hostRow(_ host: HostEntry) -> some View {
        let active = host.id == activeHostId
        return Button { onOpenHost(host) } label: {
            HostRow(host: host, active: active)
        }
        // Rows read as content, not as accent-colored buttons.
        .tint(Color.primary)
        .accessibilityHint(active ? "Open session" : "Connect")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { deleteTarget = host } label: { Label("Delete", systemImage: "trash") }
                .tint(.red)
            Button { startRename(host) } label: { Label("Rename", systemImage: "pencil") }
                .tint(.orange)
        }
        .contextMenu {
            Button { startRename(host) } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { deleteTarget = host } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private var actionBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button { pasteOpen = true } label: {
                    Label("Paste Link", systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: 170)
                }
                .buttonStyle(.glass)
                Button(action: onScanQr) {
                    Label("Scan QR", systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: 170)
                }
                .buttonStyle(.glassProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func startRename(_ host: HostEntry) {
        renameText = host.name
        renameTarget = host
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

private extension String {
    var homeTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Host row

private struct HostRow: View {
    let host: HostEntry
    let active: Bool

    var body: some View {
        HStack(spacing: 14) {
            IconTile("laptopcomputer", color: active ? Color.green : Color(.systemGray), size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    subtitle(now: context.date)
                }
                .font(.footnote)
                .foregroundStyle(Color(.secondaryLabel))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if active {
                LiveBadge()
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }

    /// "relay.host · Full control · 5 min ago" (the relay only when it differs from the name).
    private func subtitle(now: Date) -> Text {
        let relay = host.relayHost
        let prefix = !relay.isEmpty && relay.caseInsensitiveCompare(host.name) != .orderedSame ? "\(relay) · " : ""
        let icon = Image(systemName: host.canWrite ? "keyboard" : "eye")
        let access = host.canWrite ? "Full control" : "View only"
        let time = lastConnected(now: now)
        return Text("\(prefix)\(icon) \(access) · \(time)")
    }

    private func lastConnected(now: Date) -> String {
        guard let ms = host.lastConnectedMs else { return "Never connected" }
        return relativeTime(ms, now: Int64(now.timeIntervalSince1970 * 1000))
    }
}

private struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.green).frame(width: 6, height: 6)
            Text("Live")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color.green)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.green.opacity(0.15), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live session")
    }
}

// MARK: - Notifications row and empty state

private struct NotificationsRow: View {
    let onAllow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile("bell.slash.fill", color: .orange, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text("Notifications Are Off")
                    .font(.body.weight(.medium))
                Text("Turn them on to hear when the agent needs your approval or finishes a turn.")
                    .font(.footnote)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn On Notifications", action: onAllow)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

private struct EmptyHosts: View {
    var body: some View {
        // Compact intro (a full ContentUnavailableView pushed the steps under the bottom buttons).
        Section {
            HStack(spacing: 14) {
                IconTile("qrcode.viewfinder", color: .indigo, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("No Hosts Yet").font(.headline)
                    Text("Pair with oms on your computer to follow the session and answer approvals from your phone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
        Section {
            Step(number: 1) { Text(runCollab) }
            Step(number: 2) { Text("Tap Scan QR and point the camera at the code it prints.") }
            Step(number: 3) { Text("Done. Traffic is end-to-end encrypted; the relay only forwards it.") }
        } header: {
            Text("How to Connect")
        }
    }

    private var runCollab: AttributedString {
        var code = AttributedString("/collab")
        code.font = .system(.subheadline, design: .monospaced).weight(.semibold)
        return AttributedString("On your computer, run ") + code + AttributedString(" in oms.")
    }
}

private struct Step<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(Color.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: .circle)
            content
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Paste sheet

private struct PasteLinkSheet: View {
    @Binding var link: String
    @Binding var name: String
    let linkError: String?
    let onConnect: () -> Void
    let onCancel: () -> Void

    @FocusState private var linkFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://… or room.secret", text: $link, axis: .vertical)
                        .font(Oms.mono)
                        .lineLimit(1...4)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($linkFocused)
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !text.isEmpty else { return }
                        Task { @MainActor in link = text }
                    }
                    .buttonBorderShape(.capsule)
                } header: {
                    Text("Collab link")
                } footer: {
                    if let linkError {
                        Label(linkError, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("Use the link /collab prints when you can't scan.")
                    }
                }
                Section("Name (optional)") {
                    TextField("Work laptop", text: $name)
                        .submitLabel(.go)
                        .onSubmit { if canConnect { onConnect() } }
                }
            }
            .navigationTitle("Paste a link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", action: onConnect)
                        .disabled(!canConnect)
                }
            }
        }
    }

    private var canConnect: Bool { !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

// MARK: - Previews

private let previewHosts: [HostEntry] = [
    HostEntry(id: "h1", name: "Work laptop", relayHost: "laptop.tail1234.ts.net", canWrite: true, lastConnectedMs: nowMs() - 5 * 60_000),
    HostEntry(id: "h2", name: "Build box", relayHost: "relay.example.dev", canWrite: false, lastConnectedMs: nowMs() - 3 * 24 * 3_600_000),
    HostEntry(id: "h3", name: "Home desktop", relayHost: "192.168.1.20:7466", canWrite: true, lastConnectedMs: nil),
]

@MainActor
private func previewHome(hosts: [HostEntry], activeHostId: String?, linkError: String?, notificationsBlocked: Bool) -> some View {
    OmsTheme {
        HomeScreenImpl(
            hosts: hosts,
            activeHostId: activeHostId,
            linkError: linkError,
            notificationsBlocked: notificationsBlocked,
            onOpenHost: { _ in },
            onScanQr: {},
            onPasteLink: { _, _ in },
            onRenameHost: { _, _ in },
            onDeleteHost: { _ in },
            onRequestNotifications: {},
            onOpenDemo: {}
        )
    }
}

#Preview("Home · empty") {
    previewHome(hosts: [], activeHostId: nil, linkError: nil, notificationsBlocked: true)
}

#Preview("Home · hosts") {
    previewHome(hosts: previewHosts, activeHostId: "h1", linkError: nil, notificationsBlocked: false)
}

#Preview("Home · hosts · dark") {
    previewHome(hosts: previewHosts, activeHostId: nil, linkError: nil, notificationsBlocked: false)
        .preferredColorScheme(.dark)
}

#Preview("Home · link error") {
    previewHome(hosts: previewHosts, activeHostId: nil, linkError: "That is not a valid collab link.", notificationsBlocked: false)
}
