import OmsProtocol
import SwiftUI

/*
 * Prompt composer (port of Composer.kt): one floating Liquid Glass capsule (Messages-style) holding
 * the `/` commands button, the multi-line field and a single trailing send / stop button that morphs.
 */

/// What the composer warns about when the user chose to type instead of answering a pending request.
enum PendingNotice {
    case approval, question
}

struct Composer: View {
    @Binding var text: String
    let phase: Phase
    let canSend: Bool
    let isStreaming: Bool
    let isAborting: Bool
    let queuedCount: Int
    let pendingNotice: PendingNotice?
    let onBackToRequest: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void
    /// Completions for a `/` draft; empty when none apply.
    var suggestions: [SlashSuggestion] = []
    var onPickSuggestion: (SlashSuggestion) -> Void = { _ in }
    /// The draft is a `/` command but the host cannot run commands from guests.
    var commandsUnsupported: Bool = false
    /// Shows the `/` button that opens the command palette.
    var onOpenCommands: (() -> Void)? = nil
    /// The draft runs as a command when sent.
    var isCommand: Bool = false
    var run: CommandRun? = nil
    var onDismissRun: () -> Void = {}
    var onCancelRun: () -> Void = {}

    @FocusState private var focused: Bool
    @State private var sendTick = 0

    init(
        text: Binding<String>,
        phase: Phase,
        canSend: Bool,
        isStreaming: Bool,
        isAborting: Bool,
        queuedCount: Int,
        pendingNotice: PendingNotice?,
        onBackToRequest: @escaping () -> Void,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void,
        suggestions: [SlashSuggestion] = [],
        onPickSuggestion: @escaping (SlashSuggestion) -> Void = { _ in },
        commandsUnsupported: Bool = false,
        onOpenCommands: (() -> Void)? = nil,
        isCommand: Bool = false,
        run: CommandRun? = nil,
        onDismissRun: @escaping () -> Void = {},
        onCancelRun: @escaping () -> Void = {}
    ) {
        _text = text
        self.phase = phase
        self.canSend = canSend
        self.isStreaming = isStreaming
        self.isAborting = isAborting
        self.queuedCount = queuedCount
        self.pendingNotice = pendingNotice
        self.onBackToRequest = onBackToRequest
        self.onSend = onSend
        self.onStop = onStop
        self.suggestions = suggestions
        self.onPickSuggestion = onPickSuggestion
        self.commandsUnsupported = commandsUnsupported
        self.onOpenCommands = onOpenCommands
        self.isCommand = isCommand
        self.run = run
        self.onDismissRun = onDismissRun
        self.onCancelRun = onCancelRun
    }

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What the single trailing button inside the capsule does.
    private enum ActionMode: Equatable {
        case idle, send, run, stop
    }

    private var mode: ActionMode {
        if hasText { return isCommand ? .run : .send }
        return isStreaming ? .stop : .idle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let run {
                CommandRunCard(run: run, onDismiss: onDismissRun, onCancel: onCancelRun)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let pendingNotice {
                PendingWarning(notice: pendingNotice, onBackToRequest: onBackToRequest)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !suggestions.isEmpty {
                SlashSuggestionList(suggestions: suggestions, onPick: onPickSuggestion)
            } else if commandsUnsupported {
                CommandsUnsupportedHint()
            }
            if queuedCount > 0 {
                QueuedBadge(count: queuedCount)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }
            inputRow
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(.smooth(duration: 0.25), value: queuedCount > 0)
        .animation(.smooth(duration: 0.25), value: run?.id)
        .animation(.smooth(duration: 0.25), value: pendingNotice)
        .appHaptic(.impact(weight: .light), trigger: sendTick)
    }

    /// One Messages-style glass capsule: `/` button, the field, and the send / stop button.
    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if let onOpenCommands {
                Button(action: onOpenCommands) {
                    Text("/")
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(.fill.tertiary, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .padding(.bottom, 2)
                .accessibilityLabel("Commands")
            }
            TextField(placeholder, text: $text, axis: .vertical)
                .font(isCommand ? Oms.mono : .body)
                .lineLimit(1...6)
                .textInputAutocapitalization(isCommand ? .never : .sentences)
                .autocorrectionDisabled(isCommand)
                .focused($focused)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isStreaming && hasText {
                // Sending steers the running turn; stop stays one tap away.
                stopButton(size: 28)
                    .padding(.bottom, 2)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            actionButton
        }
        .padding(.leading, onOpenCommands == nil ? 14 : 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .animation(.snappy(duration: 0.2), value: mode)
        .animation(.snappy(duration: 0.2), value: isStreaming && hasText)
    }

    private var actionButton: some View {
        let mode = self.mode
        return Button {
            switch mode {
            case .send, .run:
                sendTick += 1
                onSend()
            case .stop:
                onStop()
            case .idle:
                break
            }
        } label: {
            ZStack {
                Circle().fill(actionFill(mode))
                Image(systemName: actionSymbol(mode))
                    .font(.system(size: mode == .stop ? 12 : 15, weight: .bold))
                    .foregroundStyle(actionGlyph(mode))
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(mode == .stop && isAborting ? 0 : 1)
                if mode == .stop && isAborting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.red)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(actionDisabled(mode))
        .accessibilityLabel(actionLabel(mode))
    }

    private func stopButton(size: CGFloat) -> some View {
        Button(action: onStop) {
            ZStack {
                Circle().fill(Color.red.opacity(0.18))
                if isAborting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.red)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.red)
                }
            }
            .frame(width: size, height: size)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!canSend || isAborting)
        .accessibilityLabel("Stop agent")
    }

    private func actionSymbol(_ mode: ActionMode) -> String {
        switch mode {
        case .idle, .send: return "arrow.up"
        case .run: return "play.fill"
        case .stop: return "stop.fill"
        }
    }

    private func actionFill(_ mode: ActionMode) -> Color {
        switch mode {
        case .send, .run: return canSend ? Color.accentColor : Color(.tertiarySystemFill)
        case .stop: return Color.red.opacity(0.18)
        case .idle: return Color(.tertiarySystemFill)
        }
    }

    private func actionGlyph(_ mode: ActionMode) -> Color {
        switch mode {
        case .send, .run: return canSend ? Color.white : Color(.tertiaryLabel)
        case .stop: return Color.red
        case .idle: return Color(.tertiaryLabel)
        }
    }

    private func actionDisabled(_ mode: ActionMode) -> Bool {
        switch mode {
        case .send, .run: return !canSend
        case .stop: return !canSend || isAborting
        case .idle: return true
        }
    }

    private func actionLabel(_ mode: ActionMode) -> String {
        switch mode {
        case .run: return "Run command"
        case .stop: return "Stop agent"
        case .send, .idle: return isStreaming ? "Steer agent" : "Send"
        }
    }

    private var placeholder: String {
        switch phase {
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .ended, .failed: return "Disconnected"
        case .live: return isStreaming ? "Steer the agent…" : "Message oms…"
        }
    }
}

private struct PendingWarning: View {
    let notice: PendingNotice
    let onBackToRequest: () -> Void

    var body: some View {
        let approval = notice == .approval
        HStack(spacing: 10) {
            Image(systemName: approval ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.body)
                .foregroundStyle(approval ? Color.red : Color.accentColor)
            Text(
                approval
                    ? "Sending a message denies the pending approval."
                    : "The question stays open; your message is delivered after it is answered."
            )
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(approval ? "Review" : "Answer", action: onBackToRequest)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(
            .regular.tint(approval ? Color.red.opacity(0.18) : Color.accentColor.opacity(0.12)),
            in: .rect(cornerRadius: 20)
        )
    }
}

struct QueuedBadge: View {
    let count: Int

    init(count: Int) {
        self.count = count
    }

    var body: some View {
        Text("queued ×\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(count)))
            .foregroundStyle(.teal)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(Color.teal.opacity(0.2)), in: .capsule)
            .animation(.snappy, value: count)
    }
}

/// Replaces the composer for view-only links.
struct ReadOnlyFooter: View {
    init() {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("View only")
                    .font(.subheadline.weight(.semibold))
                Text("You can follow along, but this link can't send prompts or answer requests.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
