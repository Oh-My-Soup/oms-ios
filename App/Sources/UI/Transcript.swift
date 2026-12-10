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
        // Hidden tool rows are left out of the stack (not rendered empty) so they add no spacing.
        let shown = display.hideTools ? items.filter { !$0.isToolRow } : items
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if hasOlder {
                    LoadOlderRow(loading: loadingOlder, onLoadOlder: onLoadOlder)
                        .id("__older__")
                }
                ForEach(shown) { item in
                    TranscriptRow(item: item, display: display, onRewind: onRewind)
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
            .padding(.top, 8)
            .padding(.bottom, 16)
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
        .overlay(alignment: .bottomTrailing) {
            if !follow && !atBottom {
                Button {
                    follow = true
                    withAnimation(.smooth) { position.scrollTo(edge: .bottom) }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Jump to latest")
                .padding(16)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: !follow && !atBottom)
    }
}

// MARK: - Rows

private extension TranscriptItem {
    var isToolRow: Bool {
        if case .tool = self { return true }
        return false
    }
}

private struct TranscriptRow: View, Equatable {
    let item: TranscriptItem
    let display: TranscriptDisplay
    let onRewind: ((UserItem) -> Void)?

    static func == (lhs: TranscriptRow, rhs: TranscriptRow) -> Bool {
        lhs.item == rhs.item && lhs.display == rhs.display && (lhs.onRewind == nil) == (rhs.onRewind == nil)
    }

    var body: some View {
        switch item {
        case .user(let user):
            UserBubble(item: user, onRewind: onRewind.map { rewind in { rewind(user) } })
        case .assistant(let assistant):
            AssistantMessage(item: assistant, display: display)
        case .tool(_, let call):
            ToolCard(call: call, initiallyExpanded: display.expandTools).equatable()
        case .custom(_, let customType, let text):
            CustomRow(customType: customType, text: text)
        case .marker(_, let kind, let text):
            MarkerRow(kind: kind, text: text)
        }
    }
}

private struct UserBubble: View {
    let item: UserItem
    let onRewind: (() -> Void)?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if item.from != nil || onRewind != nil {
                HStack(spacing: 6) {
                    if let onRewind {
                        Button(action: onRewind) {
                            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Rewind to here")
                    }
                    if let from = item.from { GuestBadge(from: from) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.text)
                        .font(Oms.body)
                        .lineSpacing(Oms.bodyLineSpacing)
                }
                if item.imageCount > 0 { ImagesLabel(count: item.imageCount) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Color.accentColor,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20,
                    style: .continuous
                )
            )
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
        .padding(.leading, 40)
    }
}

private struct GuestBadge: View {
    let from: String

    var body: some View {
        Label {
            Text(from).lineLimit(1).truncationMode(.tail)
        } icon: {
            Image(systemName: "person")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.teal)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.teal.opacity(0.15), in: .capsule)
        .frame(maxWidth: 200, alignment: .trailing)
    }
}

private struct AssistantMessage: View {
    let item: AssistantItem
    let display: TranscriptDisplay

    var body: some View {
        let blocks = item.blocks
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .text(let markdown):
                    if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MarkdownText(markdown)
                    }
                case .thinking(let text, let redacted):
                    if !display.hideThinking {
                        ThinkingBlock(text: text, redacted: redacted, live: item.streaming && index == blocks.count - 1)
                            .equatable()
                    }
                case .tool(let call):
                    if !display.hideTools {
                        ToolCard(call: call, initiallyExpanded: display.expandTools).equatable()
                            .id(call.toolCallId)
                    }
                }
            }
            if display.hideTools {
                HiddenToolsLine(calls: toolCalls(blocks))
            }
            if let stop = item.stopReason, stop == "error" || stop == "aborted" {
                StopReasonChip(reason: stop, message: item.errorMessage)
            }
            if item.streaming, !isTool(blocks.last) {
                StreamingCursor()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isTool(_ block: AssistantBlock?) -> Bool {
        if case .tool = block { return true }
        return false
    }

    private func toolCalls(_ blocks: [AssistantBlock]) -> [ToolCallView] {
        blocks.compactMap { block in
            if case .tool(let call) = block { return call }
            return nil
        }
    }
}

/// With Hide Tool Activity on: one quiet line per assistant message instead of its tool cards.
private struct HiddenToolsLine: View {
    let calls: [ToolCallView]

    var body: some View {
        if !calls.isEmpty {
            let running = calls.contains { $0.status == .running }
            let failed = calls.filter { $0.status == .error }.count
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver")
                    .symbolEffect(.pulse, options: .repeating, isActive: running)
                Text(calls.count == 1 ? "1 tool" : "\(calls.count) tools")
                if failed > 0 {
                    Text("· \(failed) failed").foregroundStyle(.red)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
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
    /// `.basic` tuned to the transcript: body text size, system colors, soft code backgrounds.
    static let oms = MarkdownUI.Theme.basic
        .text {
            ForegroundColor(.primary)
            FontSize(16)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Color(.tertiarySystemFill))
        }
        .strong {
            FontWeight(.semibold)
        }
        .link {
            ForegroundColor(.accentColor)
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(.em(1.35))
                }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.2))
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.8), bottom: .em(0.4))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.08))
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: .zero, bottom: .em(0.7))
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle {
                    FontStyle(.italic)
                    ForegroundColor(.secondary)
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color(.separator)).frame(width: 3)
                }
        }
        .codeBlock { configuration in
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.2))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.82))
                    }
                    .padding(12)
            }
            .scrollIndicators(.hidden)
            .background(Color(.secondarySystemFill), in: .rect(cornerRadius: 12))
            .markdownMargin(top: .zero, bottom: .em(0.8))
        }
}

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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .symbolEffect(.pulse, options: .repeating, isActive: live)
                    Text(redacted ? "thinking · redacted" : (live ? "Thinking…" : "Thinking"))
                    if canExpand {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .padding(.trailing, canExpand ? 8 : 12)
                .padding(.vertical, 6)
                .background(.fill.tertiary, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .accessibilityHint(canExpand ? (expanded ? "Collapse thinking" : "Expand thinking") : "")

            if expanded && canExpand {
                Text(text)
                    .font(.subheadline)
                    .italic()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color(.separator)).frame(width: 2)
                    }
                    .padding(.top, 8)
                    .padding(.leading, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

private struct StopReasonChip: View {
    let reason: String
    let message: String?

    var body: some View {
        let aborted = reason == "aborted"
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(aborted ? "Aborted" : "Error", systemImage: aborted ? "xmark.circle" : "exclamationmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.14), in: .capsule)
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct StreamingCursor: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.accentColor)
            .frame(width: 8, height: 18)
            .phaseAnimator([0.15, 0.9]) { view, alpha in
                view.opacity(alpha)
            } animation: { _ in
                .easeInOut(duration: 0.65)
            }
            .accessibilityLabel("Agent is writing")
    }
}

private struct CustomRow: View {
    let customType: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(customType)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: .rect(cornerRadius: 6))
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

private func markerIcon(_ kind: MarkerKind) -> String {
    switch kind {
    case .compaction: return "arrow.down.right.and.arrow.up.left"
    case .branchSummary: return "arrow.triangle.branch"
    case .modelChange: return "arrow.left.arrow.right"
    case .thinkingChange: return "brain"
    }
}

private struct MarkerRow: View {
    let kind: MarkerKind
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            line
            HStack(spacing: 5) {
                Image(systemName: markerIcon(kind))
                    .font(.caption)
                Text(text)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: 280)
            .fixedSize(horizontal: false, vertical: true)
            line
        }
        .padding(.vertical, 2)
    }

    private var line: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(height: 0.5)
            .frame(maxWidth: .infinity)
    }
}

private struct WorkingRow: View {
    let aborting: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis")
                .font(.body.weight(.bold))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
            Text(aborting ? "Stopping…" : "Working…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .phaseAnimator([1.0, 0.45]) { view, alpha in
                    view.opacity(alpha)
                } animation: { _ in
                    .easeInOut(duration: 0.8)
                }
        }
        .padding(.vertical, 4)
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
                    Label("Load older", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct EmptyTranscript: View {
    let phase: Phase

    var body: some View {
        switch phase {
        case .connecting, .reconnecting:
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(phase == .connecting ? "Joining session…" : "Reconnecting…")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        case .live:
            ContentUnavailableView(
                "No messages yet",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Send a prompt to get the agent started.")
            )
        case .ended, .failed:
            ContentUnavailableView {
                Label("This session is no longer available.", systemImage: "bolt.horizontal.circle")
            }
        }
    }
}
