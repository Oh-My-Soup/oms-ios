import OmsProtocol
import SwiftUI

/*
 * The composer of the Minimal glass design: an optional row of chips ("@explore ×",
 * "Answering oms ×", "queued ×2") above one glass pill (height 58, radius 29) holding a + circle
 * (commands), the text field and one action circle that morphs between Send (↑), Stop (■) and a
 * disabled send.
 */

/// A small capsule above the composer. `onClear` adds a × that clears it; `onTap` makes it a button.
struct ComposerChip: Identifiable, Equatable {
    let id: String
    let title: String
    var hasClear = false
    var emphasized = false

    static func == (lhs: ComposerChip, rhs: ComposerChip) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.hasClear == rhs.hasClear && lhs.emphasized == rhs.emphasized
    }
}

struct Composer: View {
    @Binding var text: String
    let phase: Phase
    let canSend: Bool
    let isStreaming: Bool
    let isAborting: Bool
    let placeholder: String
    let chips: [ComposerChip]
    let onChip: (ComposerChip) -> Void
    let onClearChip: (ComposerChip) -> Void
    let onSend: () -> Void
    let onStop: () -> Void
    /// Bumped by the parent to put the cursor in the field (answer mode, "Message @id").
    var focusRequest: Int = 0
    /// Completions for a `/` draft; empty when none apply.
    var suggestions: [SlashSuggestion] = []
    var onPickSuggestion: (SlashSuggestion) -> Void = { _ in }
    /// The draft is a `/` command but the host cannot run commands from guests.
    var commandsUnsupported: Bool = false
    /// Shows the + button that opens the command sheet.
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
        placeholder: String,
        chips: [ComposerChip],
        onChip: @escaping (ComposerChip) -> Void,
        onClearChip: @escaping (ComposerChip) -> Void,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void,
        focusRequest: Int = 0,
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
        self.placeholder = placeholder
        self.chips = chips
        self.onChip = onChip
        self.onClearChip = onClearChip
        self.onSend = onSend
        self.onStop = onStop
        self.focusRequest = focusRequest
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

    private enum ActionMode: Equatable {
        case idle, send, stop
    }

    private var mode: ActionMode {
        if hasText { return .send }
        return isStreaming ? .stop : .idle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let run {
                CommandRunCard(run: run, onDismiss: onDismissRun, onCancel: onCancelRun)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !suggestions.isEmpty {
                SlashSuggestionList(suggestions: suggestions, onPick: onPickSuggestion)
            } else if commandsUnsupported {
                CommandsUnsupportedHint()
            }
            if !chips.isEmpty {
                chipRow
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            pill
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .animation(.smooth(duration: 0.25), value: chips)
        .animation(.smooth(duration: 0.25), value: run?.id)
        .appHaptic(.impact(weight: .light), trigger: sendTick)
        .onChange(of: focusRequest) { focused = true }
    }

    private var chipRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    ChipView(chip: chip, onTap: { onChip(chip) }, onClear: { onClearChip(chip) })
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var pill: some View {
        HStack(alignment: .bottom, spacing: 4) {
            if let onOpenCommands {
                Button(action: onOpenCommands) {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Mini.ink(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.press(0.9))
                .disabled(!canSend)
                .accessibilityLabel("Commands")
            }
            TextField(placeholder, text: $text, axis: .vertical)
                .font(isCommand ? Mini.mono(15) : Mini.font(16))
                .lineLimit(1...6)
                .textInputAutocapitalization(isCommand ? .never : .sentences)
                .autocorrectionDisabled(isCommand)
                .focused($focused)
                .padding(.vertical, 11)
                .padding(.leading, onOpenCommands == nil ? 12 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            actionButton
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 7)
        .frame(minHeight: 58)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 29, style: .continuous))
        .animation(.snappy(duration: 0.2), value: mode)
    }

    private var actionButton: some View {
        let mode = self.mode
        let enabled: Bool = {
            switch mode {
            case .send: return canSend
            case .stop: return canSend && !isAborting
            case .idle: return false
            }
        }()
        let solid = mode != .idle && (enabled || (mode == .stop && isAborting))
        return Button {
            switch mode {
            case .send:
                sendTick += 1
                onSend()
            case .stop:
                onStop()
            case .idle:
                break
            }
        } label: {
            ZStack {
                Circle().fill(solid ? Mini.solid : Mini.ink(0.08))
                switch mode {
                case .stop:
                    if isAborting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Mini.onSolid)
                    } else {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(Mini.onSolid)
                            .frame(width: 13, height: 13)
                            .transition(.scale.combined(with: .opacity))
                    }
                case .send, .idle:
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(solid ? Mini.onSolid : Mini.ink(0.3))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(.circle)
        }
        .buttonStyle(.press(0.92))
        .disabled(!enabled)
        .accessibilityLabel(actionLabel(mode))
    }

    private func actionLabel(_ mode: ActionMode) -> String {
        switch mode {
        case .stop: return "Stop agent"
        case .send: return isCommand ? "Run command" : (isStreaming ? "Steer agent" : "Send")
        case .idle: return "Send"
        }
    }
}

private struct ChipView: View {
    let chip: ComposerChip
    let onTap: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onTap) {
                Text(chip.title)
                    .font(Mini.font(12.5, .medium))
                    .lineLimit(1)
                    .foregroundStyle(chip.emphasized ? Mini.onSolid : Color.primary)
            }
            .buttonStyle(.plain)
            if chip.hasClear {
                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(chip.emphasized ? Mini.onSolid.opacity(0.7) : Mini.ink(0.6))
                        .frame(width: 18, height: 18)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear \(chip.title)")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, chip.hasClear ? 6 : 12)
        .frame(height: 30)
        .background(chip.emphasized ? AnyShapeStyle(Mini.solid) : AnyShapeStyle(Mini.ink(0.12)), in: .capsule)
        .overlay {
            Capsule().strokeBorder(Mini.ink(chip.emphasized ? 0 : 0.18), lineWidth: 1)
        }
    }
}

/// Replaces the composer for view-only links.
struct ReadOnlyFooter: View {
    init() {}

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Mini.ink(0.6))
            VStack(alignment: .leading, spacing: 1) {
                Text("View only")
                    .font(Mini.font(14.5, .semibold))
                Text("This link can follow along but can't send prompts.")
                    .font(Mini.font(12.5))
                    .foregroundStyle(Mini.ink(0.55))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 58)
        .glassEffect(.regular, in: .rect(cornerRadius: 29, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}
