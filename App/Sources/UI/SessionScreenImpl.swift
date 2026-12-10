import OmsProtocol
import SwiftUI

/*
 * The live session screen in the Minimal glass design (2c): a near-black canvas with soft glows,
 * the transcript scrolling under a floating glass top bar (back · title capsule → model sheet ·
 * subagents · more) and a floating bottom stack (approval capsule, chips, composer pill).
 * Questions open a bottom sheet over a scrim; free-text answers use the composer's answer mode.
 * Toasts are a glass capsule under the top bar.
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

/// A toast raised by the app itself ("Steering the current turn", "Model → Opus").
private struct LocalToast: Equatable {
    let id = UUID()
    let text: String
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
    /// reqId of the question the user put aside to type a message instead.
    @State private var composeForReq: Int64?
    /// A just-answered ask step, shown disabled until the host's follow-up request arrives.
    @State private var answered: PendingRequest?
    @State private var answeredUntil: Int64 = 0
    /// The server toast on screen (the newest one; older ones are dropped).
    @State private var shownToast: Toast?
    @State private var localToast: LocalToast?
    /// Subagent the composer messages instead of the main agent.
    @State private var target: AgentInfo?
    @State private var focusRequest = 0
    /// The subagent opened full-screen (its own transcript).
    @State private var viewingAgent: String?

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
        target == nil && answerRequest == nil && controls.commands && draft.drop(while: { $0.isWhitespace }).hasPrefix("/")
    }

    private var firstRequest: PendingRequest? { state.readOnly ? nil : state.pending.first }

    /// An editor request: the composer answers it ("Answering oms").
    private var answerRequest: PendingRequest? {
        guard let first = firstRequest, first.kind == .editor else { return nil }
        return first
    }

    private var approvalRequest: PendingRequest? {
        guard let first = firstRequest, first.isApproval else { return nil }
        return first
    }

    /// The question the sheet shows: the first pending select, or the just-answered ghost.
    private var questionRequest: (request: PendingRequest, waiting: Bool)? {
        if let first = firstRequest {
            guard first.isQuestion, composeForReq != first.reqId else { return nil }
            return (first, false)
        }
        if let answered, !state.readOnly { return (answered, true) }
        return nil
    }

    /// The question the user put aside ("Question waiting" chip).
    private var setAsideQuestion: PendingRequest? {
        guard let first = firstRequest, first.isQuestion, composeForReq == first.reqId else { return nil }
        return first
    }

    private var suggestions: [SlashSuggestion] {
        guard controls.commands, isCommandDraft else { return [] }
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

    private var subagents: [AgentInfo] { state.agents.filter { $0.kind != "main" } }
    private var runningSubagents: Int { subagents.filter { $0.status == "running" }.count }

    private var placeholder: String {
        switch phase {
        case .connecting: return "Connecting\u{2026}"
        case .reconnecting: return "Reconnecting\u{2026}"
        case .ended, .failed: return "Disconnected"
        case .live:
            if answerRequest != nil { return "Type your answer\u{2026}" }
            if let target { return "Message @\(target.displayName)\u{2026}" }
            return isStreaming ? "Steer the agent\u{2026}" : "Ask oms\u{2026}"
        }
    }

    private var chips: [ComposerChip] {
        var out: [ComposerChip] = []
        if setAsideQuestion != nil {
            out.append(ComposerChip(id: "question", title: "Question waiting", emphasized: true))
        }
        if answerRequest != nil {
            out.append(ComposerChip(id: "answer", title: "Answering oms", hasClear: true))
        }
        if let target {
            out.append(ComposerChip(id: "target", title: "@\(target.displayName)", hasClear: true))
        }
        if approvalRequest != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && target == nil {
            out.append(ComposerChip(id: "denies", title: "Sending denies the approval"))
        }
        if let queued = header?.queuedCount, queued > 0 {
            out.append(ComposerChip(id: "queued", title: "queued \u{00D7}\(queued)"))
        }
        return out
    }

    // MARK: Body

    var body: some View {
        ZStack {
            MiniBackground()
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
            .safeAreaBar(edge: .top) { topStack }
            .safeAreaBar(edge: .bottom) { bottomStack }
            .overlay(alignment: .top) { if viewingAgent == nil { toastOverlay } }
        }
        .overlay {
            if let agentId = viewingAgent {
                AgentScreen(
                    agent: state.agents.first { $0.id == agentId },
                    agentId: agentId,
                    view: state.agentView?.agentId == agentId ? state.agentView : nil,
                    approval: approvalRequest,
                    pendingCount: state.pending.count,
                    writable: writable,
                    live: live,
                    phase: phase,
                    onBack: closeAgent,
                    onCommand: { command, text in actions.agentCommand(agentId: agentId, command: command, text: text) },
                    onRespond: { request, label in actions.respond(reqId: request.reqId, value: label) },
                    onToast: { showLocalToast($0) }
                )
                .transition(.move(edge: .trailing))
                .zIndex(1)
            }
        }
        .overlay(alignment: .top) {
            // Toasts stay visible over an open subagent.
            if viewingAgent != nil { toastOverlay }
        }
        .overlay {
            if let question = questionRequest {
                QuestionOverlay(
                    request: question.request,
                    total: max(state.pending.count, 1),
                    enabled: live,
                    waiting: question.waiting,
                    onRespond: respond,
                    onWriteInstead: {
                        composeForReq = state.pending.first?.reqId
                        focusRequest += 1
                    },
                    onToast: { showLocalToast($0) }
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.smooth(duration: 0.3), value: questionRequest?.request.reqId)
        .animation(.smooth(duration: 0.3), value: approvalRequest?.reqId)
        .animation(.smooth(duration: 0.3), value: phase)
        .tint(Color.primary)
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
        // Typing "/" into an empty composer opens the command sheet.
        .onChange(of: draft) { old, new in
            if old.isEmpty && new == "/" && controls.commands && writable && target == nil && answerRequest == nil {
                draft = ""
                sheet = .commands
            }
        }
        // A finished rewind hands back the prompt it went past, to edit and send again.
        .onChange(of: state.rewoundPrompt?.id, initial: true) { _, _ in
            guard let rewound = state.rewoundPrompt else { return }
            draft = rewound.text
            actions.consumeRewoundPrompt(id: rewound.id)
        }
        // Answer mode puts the cursor in the composer.
        .onChange(of: answerRequest?.reqId) { _, id in
            if id != nil, let prefill = answerRequest?.prefill, draft.isEmpty { draft = prefill }
            if id != nil { focusRequest += 1 }
        }
        // A subagent that went away can't be messaged.
        .onChange(of: state.agents) { _, agents in
            if let target, !agents.contains(where: { $0.id == target.id }) { self.target = nil }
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
        .task(id: localToast?.id) {
            guard let current = localToast else { return }
            try? await Task.sleep(for: .milliseconds(1_900))
            guard !Task.isCancelled else { return }
            if localToast?.id == current.id {
                withAnimation(.snappy) { localToast = nil }
            }
        }
        .onAppear {
            switch LaunchSwitches.consumeDemoSheet() {
            case "models": sheet = .models
            case "agents": sheet = .agents
            case "commands": sheet = .commands
            case "subagent":
                if let first = subagents.first { openAgent(first.id) }
            default: break
            }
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
                    showLocalToast("Rewound last prompt")
                }
                Button("Cancel", role: .cancel) { confirmRewind = nil }
            }
        } message: { prompt in
            Text(rewindMessage(prompt: prompt, busy: isStreaming))
        }
    }

    // MARK: Top

    private var topStack: some View {
        VStack(spacing: 8) {
            TopBar(
                title: displayTitle,
                status: statusLine,
                dot: dotStyle,
                subagents: subagents.isEmpty ? nil : runningSubagents,
                canOpenModels: writable && header != nil,
                onBack: onBack,
                onModels: { sheet = .models },
                onAgents: { sheet = .agents },
                menu: { moreMenuItems }
            )
            if phase != .live {
                ConnectionBanner(
                    connection: state.connection,
                    onRetry: { actions.reconnectNow() },
                    onRescan: onRescan
                )
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var moreMenuItems: some View {
        if writable {
            Button("Model & thinking", systemImage: "cpu") { sheet = .models }
        }
        if writable && controls.commands {
            Button("Commands", systemImage: "slash.circle") { sheet = .commands }
        }
        Button(
            subagents.isEmpty ? "Subagents" : "Subagents (\(subagents.count))",
            systemImage: "circle.circle"
        ) { sheet = .agents }
        Button("Settings", systemImage: "gearshape") { sheet = .settings }
        Divider()
        Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: onDisconnect)
    }

    /// The title without glyphs iOS cannot draw (terminal icon-font / private-use characters show as
    /// a boxed "?").
    private var displayTitle: String {
        let raw = header?.title ?? state.hostLabel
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

    /// "Opus 4.5 · high · 18%".
    private var statusLine: String {
        guard let header else {
            switch phase {
            case .connecting: return "Connecting\u{2026}"
            case .reconnecting: return "Reconnecting\u{2026}"
            default: return state.hostLabel
            }
        }
        var parts: [String] = []
        if let model = shortModelName(header.modelName ?? header.modelId) {
            parts.append(model)
        } else if let cwd = header.cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(shortenPath(cwd, maxLen: 24))
        }
        if let level = header.thinkingLevel, !level.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(level)
        }
        if let percent = header.contextPercent, AppSettings.shared.showTokenUsage {
            parts.append("\(min(max(Int(percent.rounded()), 0), 100))%")
        }
        if state.readOnly { parts.append("view only") }
        return parts.isEmpty ? state.hostLabel : parts.joined(separator: " \u{00B7} ")
    }

    private var dotStyle: StatusDot {
        switch phase {
        case .live: return isStreaming ? .working : .idle
        case .connecting, .reconnecting: return .connecting
        case .ended, .failed: return .down
        }
    }

    // MARK: Bottom

    @ViewBuilder
    private var bottomStack: some View {
        VStack(spacing: 10) {
            if state.readOnly {
                ReadOnlyFooter()
            } else {
                if let approval = approvalRequest {
                    ApprovalCapsule(
                        request: approval,
                        total: state.pending.count,
                        enabled: live
                    ) { label in actions.respond(reqId: approval.reqId, value: label) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                composer
            }
        }
        .padding(.bottom, 4)
    }

    private var composer: some View {
        let latestRun = state.commandRuns.last
        return Composer(
            text: $draft,
            phase: phase,
            canSend: writable,
            isStreaming: isStreaming,
            isAborting: header?.isAborting == true,
            placeholder: placeholder,
            chips: chips,
            onChip: { chip in
                if chip.id == "question" { composeForReq = nil }
            },
            onClearChip: { chip in
                switch chip.id {
                case "target": target = nil
                case "answer":
                    if let request = answerRequest {
                        actions.respond(reqId: request.reqId, value: nil)
                        draft = ""
                    }
                default: break
                }
            },
            onSend: send,
            onStop: { stop() },
            focusRequest: focusRequest,
            suggestions: suggestions,
            onPickSuggestion: { draft = $0.insert },
            commandsUnsupported: live && !controls.commands && target == nil && answerRequest == nil
                && draft.drop(while: { $0.isWhitespace }).hasPrefix("/"),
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
        if let request = answerRequest {
            actions.respond(reqId: request.reqId, value: text)
            draft = ""
        } else if let target {
            actions.agentCommand(agentId: target.id, command: .chat, text: text)
            draft = ""
            showLocalToast("Sent to @\(target.displayName)")
        } else if isCommandDraft {
            runCommand(text)
        } else {
            if isStreaming { showLocalToast("Steering the current turn") }
            actions.sendPrompt(text)
            draft = ""
        }
    }

    private func openAgent(_ id: String) {
        sheet = nil
        actions.watchAgent(id)
        withAnimation(.smooth(duration: 0.32)) { viewingAgent = id }
    }

    private func closeAgent() {
        actions.watchAgent(nil)
        withAnimation(.smooth(duration: 0.32)) { viewingAgent = nil }
    }

    private func stop() {
        actions.abort()
        composeForReq = nil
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
        if value == PendingRequest.chat { focusRequest += 1 }
        let expectsFollowUp = request.isQuestion && value != PendingRequest.chat && value != nil
        if expectsFollowUp {
            answered = optimisticToggle(request, value)
            answeredUntil = nowMs() + followUpHoldMs
        } else {
            answered = nil
        }
    }

    private func showLocalToast(_ text: String) {
        withAnimation(.snappy) { localToast = LocalToast(text: text) }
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
        let seconds: Int = newest.level == .error ? 8 : 3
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
        Group {
            switch which {
            case .agents:
                AgentsSheet(
                    agents: state.agents,
                    controlsEnabled: writable,
                    onCommand: { id, command, text in actions.agentCommand(agentId: id, command: command, text: text) },
                    onMessage: { agent in
                        target = agent
                        focusRequest += 1
                    },
                    onOpen: { agent in openAgent(agent.id) },
                    onToast: { showLocalToast($0) }
                )
            case .commands:
                CommandPaletteSheet(commands: state.commands) { command in
                    if controls.modelPicker && pickerCommands.contains("/\(command.name)") {
                        sheet = .models
                    } else if command.takesArgs {
                        sheet = nil
                        draft = "/\(command.name) "
                        focusRequest += 1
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
                        showLocalToast("Model \u{2192} \(model.name)")
                    },
                    onPickThinking: { actions.setThinking($0) },
                    onSearch: { actions.searchModels($0) }
                )
            case .settings:
                SettingsView()
            }
        }
        .tint(Color.primary)
    }

    // MARK: Toasts

    @ViewBuilder
    private var toastOverlay: some View {
        VStack(spacing: 6) {
            if let toast = localToast {
                ToastCapsule(text: toast.text, level: .info, onDismiss: {
                    withAnimation(.snappy) { localToast = nil }
                })
                .id(toast.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let toast = shownToast {
                ToastCapsule(text: toast.text, level: toast.level, onDismiss: {
                    actions.dismissToast(id: toast.id)
                    withAnimation(.snappy) { shownToast = nil }
                })
                .id(toast.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 62)
        .padding(.horizontal, 24)
    }
}

/// For a multi-select toggle, flip the option locally so the waiting sheet already shows the new check.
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

/// "Claude Opus 4.5" → "Opus 4.5"; "anthropic/claude-opus-4-5" → "claude-opus-4-5".
private func shortModelName(_ raw: String?) -> String? {
    guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
    if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
    for prefix in ["Claude ", "claude "] where name.hasPrefix(prefix) {
        name = String(name.dropFirst(prefix.count))
    }
    return name
}

// MARK: - Top bar

/// Back circle · title capsule (→ model sheet) · subagents circle · more circle, all Liquid Glass.
private enum StatusDot { case working, idle, connecting, down }

private struct TopBar<MenuItems: View>: View {

    let title: String
    let status: String
    let dot: StatusDot
    /// Running subagent count, or nil to hide the subagents circle.
    let subagents: Int?
    let canOpenModels: Bool
    let onBack: () -> Void
    let onModels: () -> Void
    let onAgents: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.press(0.92))
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back")

                Button(action: onModels) {
                    VStack(spacing: 1) {
                        Text(title)
                            .font(Mini.font(14, .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 5) {
                            dotView
                            Text(status)
                                .font(Mini.font(11))
                                .foregroundStyle(Mini.ink(0.55))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(.capsule)
                }
                .buttonStyle(.press(0.97))
                .disabled(!canOpenModels)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityHint(canOpenModels ? "Model and thinking" : "")

                if let subagents {
                    Button(action: onAgents) {
                        SubagentsGlyph()
                            .frame(width: 44, height: 44)
                            .overlay(alignment: .topTrailing) {
                                if subagents > 0 {
                                    Text("\(subagents)")
                                        .font(Mini.font(10, .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(Mini.onSolid)
                                        .frame(minWidth: 17, minHeight: 17)
                                        .background(Mini.solid, in: .capsule)
                                        .offset(x: 3, y: -3)
                                        .contentTransition(.numericText(value: Double(subagents)))
                                }
                            }
                            .contentShape(.circle)
                    }
                    .buttonStyle(.press(0.92))
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(subagents > 0 ? "\(subagents) subagents running" : "Subagents")
                    .transition(.scale.combined(with: .opacity))
                }

                Menu {
                    menu()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .animation(.snappy, value: subagents)
    }

    @ViewBuilder
    private var dotView: some View {
        switch dot {
        case .working: PulseDot(color: Mini.live, size: 6)
        case .idle: Circle().fill(Mini.ink(0.4)).frame(width: 6, height: 6)
        case .connecting: PulseDot(color: Oms.Status.warn, size: 6)
        case .down: Circle().fill(Mini.diffDel).frame(width: 6, height: 6)
        }
    }
}

/// Two overlapping 9pt rings.
private struct SubagentsGlyph: View {
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 9, height: 9)
                .offset(x: -3, y: 2.5)
            Circle().stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 9, height: 9)
                .offset(x: 3, y: -2.5)
        }
    }
}

// MARK: - Toast

private struct ToastCapsule: View {
    let text: String
    let level: ToastLevel
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            switch level {
            case .error:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Mini.diffDel)
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Oms.Status.warn)
            case .info:
                EmptyView()
            }
            Text(text)
                .font(Mini.font(13.5, .medium))
                .lineLimit(3)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .onTapGesture(perform: onDismiss)
        .gesture(
            DragGesture(minimumDistance: 10).onEnded { value in
                if value.translation.height < -12 { onDismiss() }
            }
        )
        .accessibilityAddTraits(.isStaticText)
        .accessibilityAction(named: "Dismiss", onDismiss)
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

#Preview("Session") {
    SessionScreenImpl(
        state: buildDemoUiState(),
        actions: NoopActions.shared,
        onBack: {},
        onDisconnect: {},
        onRescan: {}
    )
    .preferredColorScheme(.dark)
}
