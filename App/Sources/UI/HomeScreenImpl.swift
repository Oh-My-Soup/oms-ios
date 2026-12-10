import OmsProtocol
import SwiftUI

/*
 * Home in the Minimal glass design: a near-black canvas, "Sessions" large title with glass
 * circles (more · settings), status chips (needs you / working / idle), one card per saved host
 * showing its session title, live status (pulsing green while working, "Needs you" when a request
 * waits), model · thinking and a context bar. Several hosts can be live at once. A floating glass
 * bar holds Paste link / Scan QR. Long-press a card to rename, disconnect or delete.
 */
struct HomeScreenImpl: View {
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

    @State private var pasteOpen = false
    @State private var pasteLink = ""
    @State private var pasteName = ""
    @State private var renameTarget: HostEntry?
    @State private var renameText = ""
    @State private var deleteTarget: HostEntry?
    @State private var showSettings = false

    private var needsYou: Int { hosts.filter { $0.status.needsInput > 0 }.count }
    private var working: Int { hosts.filter { $0.status.live && $0.status.working && $0.status.needsInput == 0 }.count }
    private var idle: Int { hosts.filter { $0.status.live && !$0.status.working && $0.status.needsInput == 0 }.count }
    private var anyLive: Bool { hosts.contains { $0.status.live } }

    var body: some View {
        ZStack {
            MiniBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if needsYou + working + idle > 0 {
                        statusChips
                    }
                    if notificationsBlocked {
                        NotificationsCard(onAllow: onRequestNotifications)
                    }
                    if hosts.isEmpty {
                        EmptyHosts()
                    } else {
                        ForEach(hosts) { host in
                            hostCard(host)
                        }
                        Text("Run /collab in oms on your computer to share a session, then scan its QR code.")
                            .font(Mini.font(12.5))
                            .foregroundStyle(Mini.ink(0.4))
                            .padding(.horizontal, 6)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .animation(.smooth, value: hosts)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .safeAreaBar(edge: .bottom) { actionBar }
        }
        .tint(Color.primary)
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
        .onAppear {
            if LaunchSwitches.consumeOpenSettings() { showSettings = true }
        }
        // A pairing problem (bad paste, scan error) shows in the paste sheet.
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
            deleteTarget.map { "Delete \u{201C}\($0.name)\u{201D}?" } ?? "",
            isPresented: isPresent($deleteTarget),
            presenting: deleteTarget
        ) { host in
            Button("Delete", role: .destructive) { onDeleteHost(host) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The saved link is removed from this phone. To reconnect you'll need to scan the QR code again.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if anyLive {
                        PulseDot(color: Mini.live, size: 6, pulsing: working > 0)
                    }
                    Text("oms remote")
                        .font(Mini.mono(12, .medium))
                        .foregroundStyle(anyLive ? Mini.live : Mini.ink(0.5))
                }
                Text("Sessions")
                    .font(Mini.font(34, .bold))
                    .tracking(-0.6)
            }
            Spacer()
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        Button("Try Demo", systemImage: "play.rectangle", action: onOpenDemo)
                        Button("Paste a Link", systemImage: "link") { pasteOpen = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("More")
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.press(0.92))
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Settings")
                }
            }
            .padding(.bottom, 2)
        }
        .padding(.horizontal, 4)
    }

    private var statusChips: some View {
        HStack(spacing: 6) {
            if needsYou > 0 { StatusChip(text: "\(needsYou) needs you", solid: true) }
            if working > 0 { StatusChip(text: "\(working) working") }
            if idle > 0 { StatusChip(text: "\(idle) idle", dim: true) }
        }
        .padding(.horizontal, 2)
    }

    // MARK: Cards

    private func hostCard(_ host: HostEntry) -> some View {
        Button { onOpenHost(host) } label: {
            HostCard(host: host)
        }
        .buttonStyle(.press(0.98))
        .accessibilityHint(host.status.live ? "Open session" : "Connect")
        .contextMenu {
            Button { onOpenHost(host) } label: {
                Label(host.status.live ? "Open" : "Connect", systemImage: host.status.live ? "arrow.up.forward" : "bolt.horizontal")
            }
            Button { startRename(host) } label: { Label("Rename", systemImage: "pencil") }
            if host.status.live {
                Button { onDisconnectHost(host) } label: {
                    Label("Disconnect", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
            Button(role: .destructive) { deleteTarget = host } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button { pasteOpen = true } label: {
                Label("Paste Link", systemImage: "link")
                    .font(Mini.font(15, .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .contentShape(.capsule)
            }
            .buttonStyle(.press(0.96))
            .glassEffect(.regular.interactive(), in: .capsule)
            Button(action: onScanQr) {
                Label("Scan QR", systemImage: "qrcode.viewfinder")
                    .font(Mini.font(15, .bold))
                    .foregroundStyle(Mini.onSolid)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Mini.solid, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.press(0.96))
        }
        .padding(.horizontal, 16)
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

private struct StatusChip: View {
    let text: String
    var solid = false
    var dim = false

    var body: some View {
        Text(text)
            .font(Mini.font(12.5, .semibold))
            .foregroundStyle(solid ? Mini.onSolid : Mini.ink(dim ? 0.5 : 0.85))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(solid ? AnyShapeStyle(Mini.solid) : AnyShapeStyle(Mini.ink(0.1)), in: .capsule)
    }
}

// MARK: - Host card

private struct HostCard: View {
    let host: HostEntry

    private var status: HostStatus { host.status }

    /// The session title, else the host's name.
    private var title: String {
        if let title = host.title, !title.homeTrimmed.isEmpty { return title }
        return host.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(Mini.font(17, .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(subtitle(now: context.date))
                    .font(Mini.mono(11.5))
                    .foregroundStyle(Mini.ink(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let pending = status.pendingSummary, status.needsInput > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(pending)
                        .font(Mini.font(13.5, .medium))
                        .lineLimit(2)
                }
                .foregroundStyle(.primary)
                .padding(.top, 2)
            }
            if let percent = status.contextPercent, status.live, AppSettings.shared.showTokenUsage {
                ContextBar(percent: percent)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(status.needsInput > 0 ? Mini.ink(0.1) : Mini.ink(0.05), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Mini.ink(status.needsInput > 0 ? 0.22 : 0.08), lineWidth: 1)
        }
        .contentShape(.rect(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder
    private var trailing: some View {
        if status.needsInput > 0 {
            Text("Needs you")
                .font(Mini.font(11.5, .bold))
                .foregroundStyle(Mini.onSolid)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Mini.solid, in: .capsule)
        } else if status.live {
            HStack(spacing: 5) {
                if status.reconnecting {
                    PulseDot(color: Oms.Status.warn, size: 7)
                    Text("reconnecting")
                } else if status.working {
                    PulseDot(color: Mini.live, size: 7)
                    Text("working")
                } else {
                    Circle().fill(Mini.live.opacity(0.9)).frame(width: 7, height: 7)
                    Text("live")
                }
            }
            .font(Mini.mono(11.5, .medium))
            .foregroundStyle(status.working ? Mini.live : Mini.ink(0.6))
        } else {
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Mini.ink(0.3))
        }
    }

    /// Live: "Work laptop · Opus 4.5 · high · 2 subagents"; offline: "Work laptop · relay · 5 min ago".
    private func subtitle(now: Date) -> String {
        var parts: [String] = []
        if host.title != nil && !host.name.homeTrimmed.isEmpty && host.name != title { parts.append(host.name) }
        if status.live {
            if let model = status.model { parts.append(shortModel(model)) }
            if let thinking = status.thinking { parts.append(thinking) }
            if status.runningSubagents > 0 { parts.append(pluralize(status.runningSubagents, "subagent")) }
        } else {
            if host.relayHost != host.name { parts.append(host.relayHost) }
            if let ms = host.lastConnectedMs {
                parts.append(relativeTime(ms, now: Int64(now.timeIntervalSince1970 * 1000)))
            } else {
                parts.append("never connected")
            }
        }
        if !host.canWrite { parts.append("view only") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func shortModel(_ raw: String) -> String {
        var name = raw
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if name.hasPrefix("Claude ") { name = String(name.dropFirst(7)) }
        return name
    }
}

/// Thin context-usage bar with its percentage.
private struct ContextBar: View {
    let percent: Double

    var body: some View {
        let clamped = min(max(percent / 100, 0), 1)
        HStack(spacing: 8) {
            Capsule()
                .fill(Mini.ink(0.1))
                .frame(height: 3)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(percent >= 90 ? Mini.diffDel : Mini.ink(0.7))
                            .frame(width: geo.size.width * clamped)
                    }
                }
            Text("\(Int(percent.rounded()))%")
                .font(Mini.mono(10.5))
                .foregroundStyle(Mini.ink(0.5))
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context \(Int(percent.rounded())) percent used")
    }
}

// MARK: - Notifications card and empty state

private struct NotificationsCard: View {
    let onAllow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell.slash")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Mini.ink(0.7))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text("Notifications are off")
                    .font(Mini.font(15, .semibold))
                Text("Turn them on to hear when the agent needs your approval or finishes a turn.")
                    .font(Mini.font(13))
                    .foregroundStyle(Mini.ink(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn on notifications", action: onAllow)
                    .font(Mini.font(13.5, .semibold))
                    .foregroundStyle(.primary)
                    .underline()
                    .buttonStyle(.plain)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(Mini.ink(0.05), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Mini.ink(0.08), lineWidth: 1)
        }
    }
}

private struct EmptyHosts: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("No sessions yet")
                    .font(Mini.font(17, .semibold))
                Text("Pair with oms on your computer to follow the session and answer approvals from your phone.")
                    .font(Mini.font(14))
                    .foregroundStyle(Mini.ink(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1) { Text(runCollab) }
                Step(number: 2) { Text("Tap Scan QR and point the camera at the code it prints.") }
                Step(number: 3) { Text("Done. Traffic is end-to-end encrypted; the relay only forwards it.") }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Mini.ink(0.05), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Mini.ink(0.08), lineWidth: 1)
        }
    }

    private var runCollab: AttributedString {
        var code = AttributedString("/collab")
        code.font = Mini.mono(13.5, .semibold)
        return AttributedString("On your computer, run ") + code + AttributedString(" in oms.")
    }
}

private struct Step<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(Mini.font(12, .bold))
                .monospacedDigit()
                .foregroundStyle(Mini.onSolid)
                .frame(width: 22, height: 22)
                .background(Mini.solid, in: .circle)
            content
                .font(Mini.font(14))
                .foregroundStyle(Mini.ink(0.8))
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
                        .font(Mini.mono(14))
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

#Preview("Home") {
    HomeScreenImpl(
        hosts: [
            HostEntry(id: "h1", name: "Work laptop", relayHost: "my.omp.sh", canWrite: true, lastConnectedMs: nowMs() - 5 * 60_000, title: "Rate-limit bookings API"),
            HostEntry(id: "h2", name: "my.omp.sh", relayHost: "my.omp.sh", canWrite: true, lastConnectedMs: nowMs() - 3 * 3_600_000),
        ],
        linkError: nil,
        notificationsBlocked: true,
        onOpenHost: { _ in }, onScanQr: {}, onPasteLink: { _, _ in }, onRenameHost: { _, _ in },
        onDeleteHost: { _ in }, onDisconnectHost: { _ in }, onRequestNotifications: {}, onOpenDemo: {}
    )
    .preferredColorScheme(.dark)
}
