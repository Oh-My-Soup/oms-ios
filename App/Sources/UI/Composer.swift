import OmsProtocol
import SwiftUI

/*
 * Prompt composer (port of Composer.kt): a floating Liquid Glass bar at the bottom of the session.
 * The text field is a glass rounded rect; send / stop are prominent glass circles that morph.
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

    @Namespace private var glass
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
            if isStreaming || queuedCount > 0 {
                HStack(spacing: 8) {
                    Text(isStreaming ? "Sending now steers the current turn" : "")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if queuedCount > 0 { QueuedBadge(count: queuedCount) }
                }
                .padding(.horizontal, 8)
            }
            inputRow
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .animation(.smooth(duration: 0.25), value: isStreaming)
        .animation(.smooth(duration: 0.25), value: run?.id)
        .animation(.smooth(duration: 0.25), value: pendingNotice)
        .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
    }

    private var inputRow: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                HStack(alignment: .bottom, spacing: 4) {
                    if let onOpenCommands {
                        Button(action: onOpenCommands) {
                            Text("/")
                                .font(.system(.body, design: .monospaced).weight(.bold))
                                .foregroundStyle(.tint)
                                .frame(width: 32, height: 32)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                        .accessibilityLabel("Commands")
                    }
                    TextField(placeholder, text: $text, axis: .vertical)
                        .font(isCommand ? Oms.mono : Oms.body)
                        .lineLimit(1...6)
                        .textInputAutocapitalization(isCommand ? .never : .sentences)
                        .autocorrectionDisabled(isCommand)
                        .focused($focused)
                        .padding(.vertical, 7)
                }
                .padding(.leading, onOpenCommands == nil ? 16 : 8)
                .padding(.trailing, 14)
                .padding(.vertical, 5)
                .frame(minHeight: 48)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
                .glassEffectID("field", in: glass)

                if isStreaming {
                    Button(action: onStop) {
                        Group {
                            if isAborting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .frame(width: 48, height: 48)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .tint(.red)
                    .disabled(!canSend || isAborting)
                    .accessibilityLabel("Stop agent")
                    .glassEffectID("stop", in: glass)
                }

                Button {
                    sendTick += 1
                    onSend()
                } label: {
                    Image(systemName: isCommand ? "play.fill" : "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(!canSend || !hasText)
                .accessibilityLabel(isCommand ? "Run command" : "Send")
                .glassEffectID("send", in: glass)
            }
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
