import SwiftUI

/*
 * Home (port of HomeScreenImpl.kt, restyled for iOS 26): saved hosts in an inset-grouped list
 * (tap to Connect / Open, swipe or long-press to rename/delete), a glass notifications banner,
 * an empty state with the pairing steps, and a floating glass bar with Paste a link / Scan QR.
 * The paste flow is a medium-detent sheet with a Form.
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

    var body: some View {
        NavigationStack {
            List {
                if notificationsBlocked {
                    Section {
                        NotificationsBanner(onAllow: onRequestNotifications)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if hosts.isEmpty {
                    Section {
                        EmptyHosts()
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section("Saved hosts") {
                        ForEach(hosts) { host in
                            hostRow(host)
                        }
                    }
                }
                Section {
                    Button("Demo", systemImage: "play.rectangle", action: onOpenDemo)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("oms remote")
            .safeAreaInset(edge: .bottom) { actionBar }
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
        .sensoryFeedback(trigger: linkError) { _, error in error != nil ? SensoryFeedback.error : nil }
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

    // MARK: Rows

    private func hostRow(_ host: HostEntry) -> some View {
        let active = host.id == activeHostId
        return Button { onOpenHost(host) } label: {
            HostRow(host: host, active: active)
        }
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
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button { pasteOpen = true } label: {
                    Label("Paste a link", systemImage: "link")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                Button(action: onScanQr) {
                    Label("Scan QR", systemImage: "qrcode.viewfinder")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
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
            Image(systemName: "laptopcomputer")
                .font(.title3)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 40, height: 40)
                .background(
                    Circle().fill(active ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(.fill.tertiary))
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(host.relayHost)
                    .font(Oms.monoSmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    AccessBadge(canWrite: host.canWrite)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(lastConnected(now: context.date))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if active {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("Open")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func lastConnected(now: Date) -> String {
        guard let ms = host.lastConnectedMs else { return "never connected" }
        return relativeTime(ms, now: Int64(now.timeIntervalSince1970 * 1000))
    }
}

private struct AccessBadge: View {
    let canWrite: Bool

    var body: some View {
        Label(canWrite ? "control" : "view only", systemImage: canWrite ? "slider.horizontal.3" : "eye")
            .labelStyle(BadgeLabelStyle())
            .font(.caption.weight(.medium))
            .foregroundStyle(canWrite ? AnyShapeStyle(.teal) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(canWrite ? AnyShapeStyle(Color.teal.opacity(0.14)) : AnyShapeStyle(.fill.tertiary))
            )
    }
}

private struct BadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

// MARK: - Banner and empty state

private struct NotificationsBanner: View {
    let onAllow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "bell.slash.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Notifications are off")
                    .font(.headline)
                Text("Allow them to hear when the agent needs your approval or finishes a turn.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Allow notifications", action: onAllow)
                    .buttonStyle(.glassProminent)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .glassEffect(in: .rect(cornerRadius: 20))
    }
}

private struct EmptyHosts: View {
    var body: some View {
        VStack(spacing: 8) {
            ContentUnavailableView {
                Label("Connect to oms", systemImage: "terminal")
            } description: {
                Text("Follow the transcript, send prompts and answer approvals from your phone.")
            }
            VStack(alignment: .leading, spacing: 14) {
                Step(number: 1) { Text(runCollab) }
                Step(number: 2) { Text("Tap Scan QR and point the camera at the QR code it prints.") }
                Step(number: 3) {
                    Text("Works anywhere your phone can reach the relay, including over Tailscale. The relay only forwards encrypted traffic.")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }

    private var runCollab: AttributedString {
        var code = AttributedString(" /collab ")
        code.font = .system(.subheadline, design: .monospaced)
        code.backgroundColor = Color(.tertiarySystemFill)
        return AttributedString("On your computer, run ") + code + AttributedString(" in oms.")
    }
}

private struct Step<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor.opacity(0.15)))
            content
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
