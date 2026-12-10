import OmsProtocol
import SwiftUI

/*
 * The live session screen (port of SessionScreenImpl.kt), in the iOS 26 visual language:
 * a NavigationStack toolbar (system glass) with title + status subtitle, the transcript scrolling
 * under the bars, and a floating Liquid Glass bottom bar that is the composer, the pending-request
 * panel or the view-only footer. Connection problems show as a glass banner under the toolbar,
 * toasts as a glass capsule above the bottom bar.
 */

/// Bare commands that open the model/thinking picker on the computer; the app opens its own sheet instead.
private let pickerCommands: Set<String> = ["/model", "/models", "/switch", "/effort"]

/// Characters of the prompt the rewind confirmation quotes.
private let rewindPreviewChars = 160

/// Pause after the last keystroke before asking the host for argument completions.
private let completionDebounceMs: Int64 = 150

/// How long a just-answered ask step stays on screen while the host sends the next one.
private let followUpHoldMs: Int64 = 1_200

private enum SessionSheet: String, Identifiable {
    case agents, commands, models, settings
    var id: String { rawValue }
}

private struct CompletionKey: Equatable {
    var draft: String
    var isCommand: Bool
}

struct SessionScreenImpl: View {
    let state: SessionUiState
    let actions: RemoteActions
    let onBack: () -> Void
    let onDisconnect: () -> Void
    let onRescan: () -> Void

    @State private var sheet: SessionSheet?
    /// The prompt whose "Rewind to here" waits for confirmation.
    @State private var confirmRewind: UserItem?
    @State private var draft = ""
    /// reqId of the request the user chose to put aside to type a message instead.
    @State private var composeForReq: Int64?
    /// A just-answered ask step, shown disabled until the host's follow-up request arrives.
    @State private var answered: PendingRequest?
    @State private var answeredUntil: Int64 = 0
    /// The toast on screen (the newest one; older ones are dropped).
    @State private var shownToast: Toast?
    @State private var contentHeight: CGFloat = 0

    init(
        state: SessionUiState,
        actions: RemoteActions,
        onBack: @escaping () -> Void,
        onDisconnect: @escaping () -> Void,
        onRescan: @escaping () -> Void
    ) {
        self.state = state
        self.actions = actions
        self.onBack = onBack
        self.onDisconnect = onDisconnect
        self.onRescan = onRescan
    }

    // MARK: Derived state

    private var header: SessionHeaderInfo? { state.header }
    private var phase: Phase { state.connection.phase }
    private var live: Bool { phase == .live }
    private var writable: Bool { live && !state.readOnly }
    private var isStreaming: Bool { header?.isStreaming == true }
    private var controls: HostControls { state.controls }
    private var isCommandDraft: Bool {
        controls.commands && draft.drop(while: { $0.isWhitespace }).hasPrefix("/")
    }

    private var suggestions: [SlashSuggestion] {
        guard controls.commands else { return [] }
        let hostCompletions = state.completions.flatMap { $0.text == draft ? $0.items : nil } ?? []
        if !hostCompletions.isEmpty { return argumentSuggestions(draft: draft, items: hostCompletions) }
        if let commands = state.commands { return slashSuggestions(draft: draft, commands: commands) }
        return []
    }

    private var showWorking: Bool {
        guard isStreaming else { return false }
        if case .assistant(let last) = state.items.last, last.streaming { return false }
        return true
    }

    private var runningSubagents: Int {
        state.agents.filter { $0.kind == "sub" && $0.status == "running" }.count
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            Transcript(
                items: state.items,
                hasOlder: state.hasOlder,
                loadingOlder: state.loadingOlder,
                showWorking: showWorking,
                aborting: header?.isAborting == true,
                phase: phase,
                onLoadOlder: { actions.loadOlder() },
                onRewind: writable && controls.rewind ? { confirmRewind = $0 } : nil
            )
            .overlay(alignment: .bottom) { toastOverlay }
            .safeAreaBar(edge: .top) {
                if phase != .live {
                    ConnectionBanner(
                        connection: state.connection,
                        onRetry: { actions.reconnectNow() },
                        onRescan: onRescan
                    )
                }
            }
            .safeAreaBar(edge: .bottom) { bottomBar }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar { toolbarContent }
        }
        // Measured on the whole screen, which its bars cannot resize (no layout feedback loop).
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        .animation(.smooth(duration: 0.3), value: phase)
        .appHaptic(trigger: phase) { _, newPhase in newPhase.isTerminal ? .error : nil }
        .appHaptic(trigger: shownToast?.id) { _, newId in
            guard newId != nil, let level = shownToast?.level else { return nil }
            switch level {
            case .error: return .error
            case .warning: return .warning
            case .info: return nil
            }
        }
        // Command drafts: the host completes a command's argument (`/switch @sm` → model selectors).
        .task(id: CompletionKey(draft: draft, isCommand: isCommandDraft)) {
            guard isCommandDraft else { return }
            do {
                try await Task.sleep(for: .milliseconds(completionDebounceMs))
            } catch {
                return
            }
            actions.complete(draft)
        }
        // A finished rewind hands back the prompt it went past, to edit and send again.
        .onChange(of: state.rewoundPrompt?.id, initial: true) { _, _ in
            guard let rewound = state.rewoundPrompt else { return }
            draft = rewound.text
            actions.consumeRewoundPrompt(id: rewound.id)
        }
        // Drop the optimistic "answered" ghost once its hold time is over.
        .task(id: answeredUntil) {
            let wait = answeredUntil - nowMs()
            if wait > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(wait))
                } catch {
                    return
                }
            }
            answered = nil
        }
        // Show the newest toast; dismiss it once shown or superseded.
        .task(id: state.toasts.last?.id) {
            await runToast(state.toasts)
        }
        .sheet(item: $sheet) { which in
            sheetContent(which)
        }
        .alert(
            "Rewind to here?",
            isPresented: Binding(get: { confirmRewind != nil }, set: { if !$0 { confirmRewind = nil } }),
            presenting: confirmRewind
        ) { prompt in
            if isStreaming {
                Button("Cancel", role: .cancel) { confirmRewind = nil }
            } else {
                Button("Rewind") {
                    confirmRewind = nil
                    actions.rewind(entryId: prompt.key)
                }
                Button("Cancel", role: .cancel) { confirmRewind = nil }
            }
        } message: { prompt in
            Text(rewindMessage(prompt: prompt, busy: isStreaming))
        }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        let firstRequest = state.pending.first
        let ghost = firstRequest == nil ? answered : nil
        let panelRequest = firstRequest ?? ghost
        let composing = firstRequest != nil && composeForReq == firstRequest?.reqId
        Group {
            if state.readOnly {
                ReadOnlyFooter()
            } else if let panelRequest, !composing {
                PendingPanel(
                    request: panelRequest,
                    total: max(state.pending.count, 1),
                    enabled: live,
                    waiting: ghost != nil,
                    isStreaming: isStreaming,
                    onRespond: respond,
                    onStop: { actions.abort() },
                    onWriteInstead: { composeForReq = state.pending.first?.reqId }
                )
                .frame(maxHeight: contentHeight > 0 ? contentHeight * 0.62 : nil)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                composer(firstRequest: firstRequest)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: bottomMode(panelRequest: panelRequest, composing: composing))
    }

    private func bottomMode(panelRequest: PendingRequest?, composing: Bool) -> Int {
        if state.readOnly { return 0 }
        if panelRequest != nil && !composing { return 1 }
        return 2
    }

    private func composer(firstRequest: PendingRequest?) -> some View {
        let latestRun = state.commandRuns.last
        let notice: PendingNotice? = firstRequest.map { $0.isApproval ? .approval : .question }
        return Composer(
            text: $draft,
            phase: phase,
            canSend: writable,
            isStreaming: isStreaming,
            isAborting: header?.isAborting == true,
            queuedCount: header?.queuedCount ?? 0,
            pendingNotice: notice,
            onBackToRequest: { composeForReq = nil },
            onSend: send,
            onStop: { actions.abort() },
            suggestions: suggestions,
            onPickSuggestion: { draft = $0.insert },
            commandsUnsupported: live && !controls.commands && draft.drop(while: { $0.isWhitespace }).hasPrefix("/"),
            onOpenCommands: controls.commands ? { sheet = .commands } : nil,
            isCommand: isCommandDraft,
            run: latestRun,
            onDismissRun: { if let latestRun { actions.dismissCommandRun(id: latestRun.id) } },
            onCancelRun: { if let latestRun { actions.cancelCommandRun(id: latestRun.id) } }
        )
    }

    // MARK: Actions

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return }
        if isCommandDraft {
            runCommand(text)
        } else {
            actions.sendPrompt(text)
            draft = ""
        }
    }

    private func runCommand(_ text: String) {
        if controls.modelPicker && pickerCommands.contains(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            // On the computer these open a picker; here the native sheet is that picker.
            sheet = .models
            draft = ""
        } else {
            actions.runCommand(text)
            draft = ""
        }
    }

    private func respond(_ request: PendingRequest, _ value: String?) {
        actions.respond(reqId: request.reqId, value: value)
        let expectsFollowUp = !request.isApproval && value != PendingRequest.chat
            && !(request.kind == .select && value == nil)
        if expectsFollowUp {
            answered = optimisticToggle(request, value)
            answeredUntil = nowMs() + followUpHoldMs
        } else {
            answered = nil
        }
    }

    private func runToast(_ toasts: [Toast]) async {
        guard let newest = toasts.last else {
            shownToast = nil
            return
        }
        for toast in toasts where toast.id != newest.id {
            actions.dismissToast(id: toast.id)
        }
        withAnimation(.snappy) { shownToast = newest }
        let seconds: Int = newest.level == .error ? 10 : 4
        try? await Task.sleep(for: .seconds(seconds))
        // Shown long enough, or superseded by a newer toast (the task was cancelled).
        actions.dismissToast(id: newest.id)
        if shownToast?.id == newest.id {
            withAnimation(.snappy) { shownToast = nil }
        }
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetContent(_ which: SessionSheet) -> some View {
        switch which {
        case .agents:
            AgentsSheet(
                agents: state.agents,
                controlsEnabled: writable,
                onCommand: { id, command, text in actions.agentCommand(agentId: id, command: command, text: text) }
            )
        case .commands:
            CommandPaletteSheet(commands: state.commands) { command in
                if controls.modelPicker && pickerCommands.contains("/\(command.name)") {
                    sheet = .models
                } else if command.takesArgs {
                    sheet = nil
                    draft = "/\(command.name) "
                } else {
                    sheet = nil
                    runCommand("/\(command.name)")
                }
            }
        case .models:
            ModelSheet(
                supported: controls.modelPicker,
                commandsAvailable: controls.commands,
                catalog: state.models,
                loading: state.loadingModels,
                currentModelName: header?.modelName ?? header?.modelId,
                currentThinking: header?.thinkingLevel,
                onLoad: { actions.loadModels() },
                onPickModel: { model in
                    sheet = nil
                    actions.setModel(provider: model.provider, id: model.id)
                },
                onPickThinking: { actions.setThinking($0) },
                onSearch: { actions.searchModels($0) }
            )
        case .settings:
            SettingsView()
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: onBack) {
                Image(systemName: "chevron.backward")
            }
            .accessibilityLabel("Back")
        }
        ToolbarItem(placement: .principal) {
            SessionTitle(
                header: header,
                hostLabel: state.hostLabel,
                phase: phase,
                onModels: writable && header != nil ? { sheet = .models } : nil
            )
        }
        .sharedBackgroundVisibility(.hidden)
        if state.readOnly {
            ToolbarItem(placement: .topBarTrailing) {
                ReadOnlyBadge()
            }
            .sharedBackgroundVisibility(.hidden)
        }
        if runningSubagents > 0 {
            ToolbarItem(placement: .topBarTrailing) {
                RunningAgentsChip(count: runningSubagents) { sheet = .agents }
            }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            if writable {
                Button("Model & thinking", systemImage: "brain") { sheet = .models }
            }
            if writable && controls.commands {
                Button("Commands", systemImage: "slash.circle") { sheet = .commands }
            }
            Button(
                state.agents.isEmpty ? "Agents" : "Agents (\(state.agents.count))",
                systemImage: "point.3.connected.trianglepath.dotted"
            ) { sheet = .agents }
            Button("Settings", systemImage: "gearshape") { sheet = .settings }
            Divider()
            Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: onDisconnect)
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More options")
    }

    // MARK: Toasts

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = shownToast {
            ToastView(toast: toast) {
                actions.dismissToast(id: toast.id)
                withAnimation(.snappy) { shownToast = nil }
            }
            .id(toast.id)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// For a multi-select toggle, flip the option locally so the waiting panel already shows the new check.
private func optimisticToggle(_ request: PendingRequest, _ value: String?) -> PendingRequest {
    guard request.selectionMarker == "checkbox", let value else { return request }
    guard let index = request.options.firstIndex(where: { $0.label == value }), index < request.markableCount else {
        return request
    }
    var copy = request
    if copy.checkedIndices.contains(index) {
        copy.checkedIndices.remove(index)
    } else {
        copy.checkedIndices.insert(index)
    }
    return copy
}

private func rewindMessage(prompt: UserItem, busy: Bool) -> String {
    if busy { return "The agent is still working. Stop it first, then rewind." }
    let preview = String(prompt.text.prefix(rewindPreviewChars))
    let ellipsis = prompt.text.count > rewindPreviewChars ? "\u{2026}" : ""
    return "The session on the computer goes back to before this prompt. The later turns stay there as a "
        + "branch, and the prompt comes back in your composer to edit and send again.\n\n"
        + "\u{201C}\(preview)\(ellipsis)\u{201D}"
}

// MARK: - Title

private struct SessionTitle: View {
    let header: SessionHeaderInfo?
    let hostLabel: String
    let phase: Phase
    let onModels: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ConnectionDot(phase: phase)
                Text(displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let onModels {
                Button(action: onModels) { subtitle }
                    .buttonStyle(.plain)
                    .accessibilityHint("Model & thinking")
            } else {
                subtitle
            }
        }
        .frame(maxWidth: 260)
    }

    /// The title without glyphs iOS cannot draw (terminal icon-font / private-use characters show as
    /// a boxed "?").
    private var displayTitle: String {
        let raw = header?.title ?? hostLabel
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .privateUse, .unassigned, .surrogate:
                continue
            default:
                scalars.append(scalar)
            }
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw : cleaned
    }

    private var modelText: String {
        guard let header else { return phase == .connecting ? "Connecting…" : hostLabel }
        if let model = header.modelName ?? header.modelId,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model
        }
        if let cwd = header.cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return shortenPath(cwd, maxLen: 24)
        }
        return hostLabel
    }

    /// model · thinking level · context ring, all plain secondary text.
    private var subtitle: some View {
        HStack(spacing: 4) {
            Text(modelText)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(-1)
            if let level = header?.thinkingLevel, !level.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("·")
                Text(level)
                    .lineLimit(1)
                    .accessibilityLabel("Thinking level \(level)")
            }
            if let percent = header?.contextPercent, AppSettings.shared.showTokenUsage {
                Text("·")
                ContextMeter(percent: percent)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

private struct ContextMeter: View {
    let percent: Double

    var body: some View {
        let rounded = min(max(Int(percent.rounded()), 0), 100)
        let color: Color = percent >= 90 ? .red : (percent >= 75 ? Oms.Status.warn : .secondary)
        HStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(Color(.tertiarySystemFill), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: min(max(percent / 100, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            Text("\(rounded)%")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText(value: Double(rounded)))
        }
        .animation(.snappy, value: rounded)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context \(rounded) percent used")
    }
}

private struct ConnectionDot: View {
    let phase: Phase

    private var color: Color {
        switch phase {
        case .live: return Oms.Status.live
        case .connecting, .reconnecting: return Oms.Status.warn
        case .ended, .failed: return .red
        }
    }

    private var label: String {
        switch phase {
        case .live: return "Connected"
        case .connecting: return "Connecting"
        case .reconnecting: return "Reconnecting"
        case .ended: return "Session ended"
        case .failed: return "Connection failed"
        }
    }

    var body: some View {
        Group {
            if phase == .connecting || phase == .reconnecting {
                // Only animate while pulsing so a live session schedules no frames.
                Circle().fill(color)
                    .phaseAnimator([1.0, 0.3]) { view, alpha in
                        view.opacity(alpha)
                    } animation: { _ in
                        .easeInOut(duration: 0.7)
                    }
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityLabel(label)
    }
}

private struct ReadOnlyBadge: View {
    var body: some View {
        Label("View only", systemImage: "eye")
            .font(.caption.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
    }
}

private struct RunningAgentsChip: View {
    let count: Int
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .symbolEffect(.pulse, options: .repeating)
                Text("\(count)")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(count)))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.teal)
        }
        .animation(.snappy, value: count)
        .accessibilityLabel("\(count) subagents running. Show agents")
    }
}

// MARK: - Connection banner

private struct ConnectionBanner: View {
    let connection: ConnectionStatus
    let onRetry: () -> Void
    let onRescan: () -> Void

    var body: some View {
        Group {
            switch connection.phase {
            case .live:
                EmptyView()
            case .connecting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Connecting…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .transition(.move(edge: .top).combined(with: .opacity))
            case .reconnecting:
                reconnecting
                    .transition(.move(edge: .top).combined(with: .opacity))
            case .ended, .failed:
                ended
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var reconnecting: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.body.weight(.semibold))
                .foregroundStyle(Oms.Status.warn)
                .symbolEffect(.rotate, options: .repeating)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let text = reconnectText(nowMs: Int64(context.date.timeIntervalSince1970 * 1000))
                Text(text)
                    .font(.subheadline)
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry now", action: onRetry)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(Oms.Status.warn.opacity(0.18)), in: .rect(cornerRadius: 22))
    }

    private func reconnectText(nowMs: Int64) -> String {
        var text = "Reconnecting"
        if let target = connection.nextRetryAtMs {
            let seconds = (max(target - nowMs, 0) + 999) / 1000
            text += seconds > 0 ? " in \(seconds)s" : "…"
        } else {
            text += "…"
        }
        if connection.attempt > 0 { text += " · attempt \(connection.attempt)" }
        return text
    }

    private var ended: some View {
        let isEnded = connection.phase == .ended
        return HStack(spacing: 12) {
            Image(systemName: isEnded ? "xmark.circle" : "exclamationmark.triangle")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(isEnded ? "Session ended" : "Connection failed")
                    .font(.subheadline.weight(.semibold))
                if let message = connection.message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRescan) {
                Label("Scan new link", systemImage: "qrcode.viewfinder")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(Color.red.opacity(0.14)), in: .rect(cornerRadius: 22))
    }
}

// MARK: - Toast

private struct ToastView: View {
    let toast: Toast
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
            Text(toast.text)
                .font(.subheadline)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .glassEffect(tinted, in: .rect(cornerRadius: 22))
        .gesture(
            DragGesture(minimumDistance: 12).onEnded { value in
                if value.translation.height > 20 { onDismiss() }
            }
        )
    }

    private var tinted: Glass {
        switch toast.level {
        case .error: return .regular.tint(Color.red.opacity(0.22))
        case .warning: return .regular.tint(Color.orange.opacity(0.22))
        case .info: return .regular
        }
    }

    private var icon: String {
        switch toast.level {
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var iconColor: Color {
        switch toast.level {
        case .error: return .red
        case .warning: return .orange
        case .info: return .accentColor
        }
    }
}

#Preview("Session") {
    SessionScreenImpl(
        state: buildDemoUiState(),
        actions: NoopActions.shared,
        onBack: {},
        onDisconnect: {},
        onRescan: {}
    )
    .tint(Oms.accent)
}

#Preview("Reconnecting, view only") {
    var state = buildDemoUiState()
    state.readOnly = true
    state.pending = []
    state.connection = ConnectionStatus(phase: .reconnecting, attempt: 2, nextRetryAtMs: nowMs() + 5_000)
    return SessionScreenImpl(state: state, actions: NoopActions.shared, onBack: {}, onDisconnect: {}, onRescan: {})
        .tint(Oms.accent)
}
