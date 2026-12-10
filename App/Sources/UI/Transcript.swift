import MarkdownUI
import OmsProtocol
import SwiftUI
import UIKit

/*
 * The transcript (port of Transcript.kt). Sticks to the bottom while the user is at the bottom;
 * once they scroll up it stays put and offers a glass "jump to latest" button.
 *
 * Rows are Equatable and wrapped in `.equatable()`, so a streaming update re-renders only the
 * row that changed (and Markdown is re-parsed only for text that changed).
 */

/// Distance from the end (points) that still counts as "at the bottom".
private let bottomSlack: CGFloat = 32

/// The Settings › Transcript choices a row renders with (part of each row's equality, so a change
/// re-renders the `.equatable()` rows).
private struct TranscriptDisplay: Equatable {
    var hideThinking = false
    var hideTools = false
    var expandTools = false

    @MainActor static var current: TranscriptDisplay {
        let settings = AppSettings.shared
        return TranscriptDisplay(
            hideThinking: settings.hideThinking,
            hideTools: settings.hideToolActivity,
            expandTools: settings.expandToolOutput
        )
    }
}

struct Transcript: View {
    let items: [TranscriptItem]
    let hasOlder: Bool
    let loadingOlder: Bool
    let showWorking: Bool
    let aborting: Bool
    let phase: Phase
    let onLoadOlder: () -> Void
    /// Offers "Rewind to here" on each prompt; nil when this guest cannot rewind the host.
    var onRewind: ((UserItem) -> Void)? = nil

    @State private var position = ScrollPosition(idType: String.self)
    @State private var follow = true
    @State private var atBottom = true
    @State private var userScrolling = false

    init(
        items: [TranscriptItem],
        hasOlder: Bool,
        loadingOlder: Bool,
        showWorking: Bool,
        aborting: Bool,
        phase: Phase,
        onLoadOlder: @escaping () -> Void,
        onRewind: ((UserItem) -> Void)? = nil
    ) {
        self.items = items
        self.hasOlder = hasOlder
        self.loadingOlder = loadingOlder
        self.showWorking = showWorking
        self.aborting = aborting
        self.phase = phase
        self.onLoadOlder = onLoadOlder
        self.onRewind = onRewind
    }

    /// What changes when the bottom of the transcript changes: following reacts to this (data),
    /// never to scroll geometry. Scrolling in response to geometry fed back into the lazy stack's
    /// row measuring and could loop until the watchdog killed the app (0x8BADF00D).
    private struct Tail: Equatable {
        var count: Int
        var last: TranscriptItem?
        var showWorking: Bool
    }

    var body: some View {
        let display = TranscriptDisplay.current
        let rows = transcriptRows(items, hideTools: display.hideTools)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if hasOlder {
                    LoadOlderRow(loading: loadingOlder, onLoadOlder: onLoadOlder)
                        .id("__older__")
                } else if !items.isEmpty {
                    Text("Joined \u{00B7} end-to-end encrypted")
                        .font(Mini.font(12))
                        .foregroundStyle(Mini.ink(0.4))
                        .frame(maxWidth: .infinity)
                        .id("__joined__")
                }
                ForEach(rows) { row in
                    TranscriptRow(row: row, display: display, onRewind: onRewind)
                        .equatable()
                }
                if showWorking {
                    WorkingRow(aborting: aborting)
                        .id("__working__")
                        .transition(.opacity)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: Bool.self) { geo in
            let maxOffset = geo.contentSize.height + geo.contentInsets.bottom - geo.containerSize.height
            return geo.contentOffset.y >= maxOffset - bottomSlack
        } action: { _, isAtBottom in
            atBottom = isAtBottom
            // Only user gestures flip `follow`; programmatic scrolls never do.
            if userScrolling { follow = isAtBottom }
        }
        .onChange(of: Tail(count: items.count, last: items.last, showWorking: showWorking)) {
            guard follow, !userScrolling else { return }
            position.scrollTo(edge: .bottom)
        }
        .onScrollPhaseChange { _, newPhase in
            switch newPhase {
            case .tracking, .interacting, .decelerating:
                userScrolling = true
            case .idle:
                if userScrolling { follow = atBottom }
                userScrolling = false
            case .animating:
                userScrolling = false
            @unknown default:
                userScrolling = false
            }
        }
        .overlay {
            if items.isEmpty && !hasOlder {
                EmptyTranscript(phase: phase)
                    .padding(32)
            }
        }
        .overlay(alignment: .bottom) {
            if !follow && !atBottom {
                Button {
                    follow = true
                    withAnimation(.smooth) { position.scrollTo(edge: .bottom) }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(.circle)
                }
                .buttonStyle(.press)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Jump to latest")
                .padding(.bottom, 8)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: !follow && !atBottom)
    }
}

// MARK: - Rows

/// What the transcript draws: consecutive standalone tool items merge into one steps card.
private enum DisplayRow: Identifiable, Equatable {
    case item(TranscriptItem)
    case steps(key: String, calls: [ToolCallView])

    var id: String {
        switch self {
        case .item(let item): return item.key
        case .steps(let key, _): return "steps-\(key)"
        }
    }
}

private func transcriptRows(_ items: [TranscriptItem], hideTools: Bool) -> [DisplayRow] {
    var out: [DisplayRow] = []
    var runKey: String?
    var run: [ToolCallView] = []
    func flush() {
        if let runKey, !run.isEmpty { out.append(.steps(key: runKey, calls: run)) }
        runKey = nil
        run = []
    }
    for item in items {
        if case .tool(let key, let call) = item {
            if hideTools { continue }
            if runKey == nil { runKey = key }
            run.append(call)
        } else {
            flush()
            out.append(.item(item))
        }
    }
    flush()
    return out
}

private struct TranscriptRow: View, Equatable {
    let row: DisplayRow
    let display: TranscriptDisplay
    let onRewind: ((UserItem) -> Void)?

    static func == (lhs: TranscriptRow, rhs: TranscriptRow) -> Bool {
        lhs.row == rhs.row && lhs.display == rhs.display && (lhs.onRewind == nil) == (rhs.onRewind == nil)
    }

    var body: some View {
        switch row {
        case .steps(_, let calls):
            StepsGroup(calls: calls, expandAll: display.expandTools).equatable()
        case .item(let item):
            switch item {
            case .user(let user):
                UserBubble(item: user, onRewind: onRewind.map { rewind in { rewind(user) } })
            case .assistant(let assistant):
                AssistantMessage(item: assistant, display: display)
            case .tool(_, let call):
                StepsGroup(calls: [call], expandAll: display.expandTools).equatable()
            case .custom(_, let customType, let text):
                CustomRow(customType: customType, text: text)
            case .marker(_, _, let text):
                SystemNote(text: text)
            }
        }
    }
}

/// Centered quiet pill: "run stopped from phone", "compacted · 40% → 14%", model changes.
struct SystemNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Mini.font(12))
            .foregroundStyle(Mini.ink(0.45))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Mini.ink(0.05), in: .capsule)
            .frame(maxWidth: .infinity)
    }
}

private struct UserBubble: View {
    let item: UserItem
    let onRewind: (() -> Void)?

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if let from = item.from {
                Text(from)
                    .font(Mini.font(11, .semibold))
                    .foregroundStyle(Mini.ink(0.5))
                    .lineLimit(1)
                    .padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.text)
                        .font(Mini.font(15.5))
                        .lineSpacing(3)
                }
                if item.imageCount > 0 {
                    ImagesLabel(count: item.imageCount)
                        .foregroundStyle(Mini.ink(0.6))
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(Mini.ink(0.13), in: .rect(cornerRadius: 21, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(Mini.ink(0.10), lineWidth: 1)
            }
            .overlay(alignment: .top) {
                // Inset top highlight.
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .stroke(Mini.ink(0.12), lineWidth: 1)
                    .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.12)))
            }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 21, style: .continuous))
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = item.text
                }
                if let onRewind {
                    Button("Rewind to here", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90", action: onRewind)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Bubbles stay within ~84% of the row (no geometry reading in rows).
        .padding(.leading, 56)
    }
}

private struct AssistantMessage: View {
    let item: AssistantItem
    let display: TranscriptDisplay

    /// What the message renders: consecutive tool blocks merge into one steps card; empty or
    /// punctuation-only text and empty thinking render nothing.
    private enum Segment {
        case text(String)
        case thinking(text: String, redacted: Bool, live: Bool)
        case tools([ToolCallView])
    }

    /// A segment keyed by the offset of its first block (stable while the message streams).
    private struct Piece: Identifiable {
        let id: Int
        let segment: Segment
    }

    var body: some View {
        let blocks = item.blocks
        let pieces = segments(blocks)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(pieces) { piece in
                switch piece.segment {
                case .text(let markdown):
                    MarkdownText(markdown)
                case .thinking(let text, let redacted, let live):
                    ThinkingBlock(text: text, redacted: redacted, live: live)
                        .equatable()
                case .tools(let calls):
                    StepsGroup(calls: calls, expandAll: display.expandTools)
                        .equatable()
                }
            }
            if display.hideTools {
                HiddenToolsLine(calls: toolCalls(blocks))
            }
            if let stop = item.stopReason, stop == "error" || stop == "aborted" {
                StopReasonNote(reason: stop, message: item.errorMessage)
            }
            if item.streaming, !isTool(blocks.last), !isThinking(blocks.last) {
                StreamingCaret()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func segments(_ blocks: [AssistantBlock]) -> [Piece] {
        var out: [Piece] = []
        var toolStart = -1
        var tools: [ToolCallView] = []
        func flushTools() {
            if !tools.isEmpty { out.append(Piece(id: toolStart, segment: .tools(tools))) }
            tools = []
            toolStart = -1
        }
        for (index, block) in blocks.enumerated() {
            switch block {
            case .text(let markdown):
                guard !isStrayText(markdown) else { continue }
                flushTools()
                out.append(Piece(id: index, segment: .text(markdown)))
            case .thinking(let text, let redacted):
                guard !display.hideThinking else { continue }
                let live = item.streaming && index == blocks.count - 1
                guard live || redacted || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                flushTools()
                out.append(Piece(id: index, segment: .thinking(text: text, redacted: redacted, live: live)))
            case .tool(let call):
                guard !display.hideTools else { continue }
                if tools.isEmpty { toolStart = index }
                tools.append(call)
            }
        }
        flushTools()
        return out
    }

    /// Empty text, or a lone punctuation mark (".", "…", "-") some models emit between tool calls.
    private func isStrayText(_ markdown: String) -> Bool {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        guard trimmed.count == 1 else { return false }
        return trimmed.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
    }

    private func isTool(_ block: AssistantBlock?) -> Bool {
        if case .tool = block { return true }
        return false
    }

    private func isThinking(_ block: AssistantBlock?) -> Bool {
        if case .thinking = block { return true }
        return false
    }

    private func toolCalls(_ blocks: [AssistantBlock]) -> [ToolCallView] {
        blocks.compactMap { block in
            if case .tool(let call) = block { return call }
            return nil
        }
    }
}

/// With Hide Tool Activity on: one quiet line per assistant message instead of its steps.
private struct HiddenToolsLine: View {
    let calls: [ToolCallView]

    var body: some View {
        if !calls.isEmpty {
            let running = calls.contains { $0.status == .running }
            let failed = calls.filter { $0.status == .error }.count
            HStack(spacing: 6) {
                if running { PulseDot(size: 6) }
                Text(calls.count == 1 ? "1 step" : "\(calls.count) steps")
                if failed > 0 {
                    Text("\u{00B7} \(failed) failed").foregroundStyle(Mini.diffDel)
                }
            }
            .font(Mini.font(13))
            .foregroundStyle(Mini.ink(0.45))
            .accessibilityElement(children: .combine)
        }
    }
}

/// Assistant Markdown, themed to the app. Re-parses only when the text changes.
struct MarkdownText: View {
    let markdown: String

    init(_ markdown: String) {
        self.markdown = markdown
    }

    var body: some View {
        MarkdownRender(markdown: markdown).equatable()
    }
}

private struct MarkdownRender: View, Equatable {
    let markdown: String

    var body: some View {
        Markdown(markdown)
            .markdownTheme(.oms)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension MarkdownUI.Theme {
    /// `.basic` tuned to the Minimal transcript: 15.5pt / 1.5 body, monochrome, dark code wells.
    static let oms = MarkdownUI.Theme.basic
        .text {
            ForegroundColor(.primary)
            FontSize(15.5)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.86))
            BackgroundColor(Mini.ink(0.08))
        }
        .strong {
            FontWeight(.semibold)
        }
        .link {
            ForegroundColor(.primary)
            UnderlineStyle(.single)
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(.em(1.3))
                }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.18))
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.8), bottom: .em(0.4))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.06))
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.3))
                .markdownMargin(top: .zero, bottom: .em(0.6))
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(0.2))
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle {
                    ForegroundColor(Mini.ink(0.62))
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(Mini.ink(0.2)).frame(width: 2)
                }
        }
        .codeBlock { configuration in
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.35))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.76))
                        ForegroundColor(Mini.ink(0.85))
                    }
                    .padding(12)
            }
            .scrollIndicators(.hidden)
            .background(Mini.codeFill, in: .rect(cornerRadius: 12, style: .continuous))
            .markdownMargin(top: .zero, bottom: .em(0.8))
        }
}

/// "Thinking…" while streaming, then "Thought ›"; tap shows the reasoning.
private struct ThinkingBlock: View, Equatable {
    let text: String
    let redacted: Bool
    let live: Bool

    @State private var expanded = false

    init(text: String, redacted: Bool, live: Bool) {
        self.text = text
        self.redacted = redacted
        self.live = live
    }

    static func == (lhs: ThinkingBlock, rhs: ThinkingBlock) -> Bool {
        lhs.live == rhs.live && lhs.redacted == rhs.redacted && lhs.text == rhs.text
    }

    private var canExpand: Bool { !redacted && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var title: String {
        if live { return "Thinking\u{2026}" }
        if redacted { return "Thought (hidden)" }
        return "Thought"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 3) {
                    if live {
                        Text(title)
                            .phaseAnimator([1.0, 0.45]) { view, alpha in
                                view.opacity(alpha)
                            } animation: { _ in .easeInOut(duration: 0.9) }
                    } else {
                        Text(title)
                    }
                    if canExpand {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .font(Mini.font(13))
                .foregroundStyle(Mini.ink(0.45))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .accessibilityHint(canExpand ? (expanded ? "Hide reasoning" : "Show reasoning") : "")

            if expanded && canExpand {
                Text(text)
                    .font(Mini.font(13.5))
                    .lineSpacing(3)
                    .foregroundStyle(Mini.ink(0.55))
                    .textSelection(.enabled)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

private struct StopReasonNote: View {
    let reason: String
    let message: String?

    var body: some View {
        if reason == "aborted" {
            SystemNote(text: "run stopped")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                Text(message.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "The turn ended with an error.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Mini.font(13))
            .foregroundStyle(Mini.diffDel)
        }
    }
}

/// Blinking 8×15 caret while the assistant writes.
private struct StreamingCaret: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.primary)
            .frame(width: 8, height: 15)
            .phaseAnimator([1.0, 0.0]) { view, alpha in
                view.opacity(alpha)
            } animation: { _ in
                .easeInOut(duration: 0.5)
            }
            .accessibilityLabel("Agent is writing")
    }
}

private struct CustomRow: View {
    let customType: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(customType)
                .font(Mini.font(11, .semibold))
                .foregroundStyle(Mini.ink(0.5))
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(text)
                    .font(Mini.font(13.5))
                    .foregroundStyle(Mini.ink(0.62))
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Mini.ink(0.04), in: .rect(cornerRadius: 16, style: .continuous))
    }
}

private struct WorkingRow: View {
    let aborting: Bool

    var body: some View {
        HStack(spacing: 8) {
            PulseDot(color: Mini.ink(0.5), size: 6)
            Text(aborting ? "Stopping\u{2026}" : "Working\u{2026}")
                .font(Mini.font(13))
        }
        .foregroundStyle(Mini.ink(0.45))
        .accessibilityElement(children: .combine)
    }
}

private struct LoadOlderRow: View {
    let loading: Bool
    let onLoadOlder: () -> Void

    var body: some View {
        Group {
            if loading {
                ProgressView()
                    .padding(8)
                    .accessibilityLabel("Loading older messages")
            } else {
                Button(action: onLoadOlder) {
                    Text("Load older")
                        .font(Mini.font(13, .medium))
                        .foregroundStyle(Mini.ink(0.7))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Mini.ink(0.07), in: .capsule)
                }
                .buttonStyle(.press)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct EmptyTranscript: View {
    let phase: Phase

    var body: some View {
        VStack(spacing: 10) {
            switch phase {
            case .connecting, .reconnecting:
                ProgressView()
                Text(phase == .connecting ? "Joining session\u{2026}" : "Reconnecting\u{2026}")
            case .live:
                Text("Nothing here yet")
                    .font(Mini.font(17, .semibold))
                    .foregroundStyle(.primary)
                Text("Send a prompt to get oms started.")
            case .ended, .failed:
                Text("This session is no longer available.")
            }
        }
        .font(Mini.font(14))
        .foregroundStyle(Mini.ink(0.5))
        .multilineTextAlignment(.center)
    }
}
