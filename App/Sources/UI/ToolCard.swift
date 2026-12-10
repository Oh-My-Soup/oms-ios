import OmsProtocol
import SwiftUI

/*
 * Tool call card (port of ToolCard.kt) plus small shared pieces other screens use:
 * ToolStatusIndicator, SectionLabel, ImagesLabel, MonoBlock, ScrollableMonoBox.
 *
 * Content, not chrome: compact rows on a subtle filled rounded rect (grouped per assistant message
 * by `ToolGroup`), no borders except a red hairline on errors.
 */

private let collapsedLines = 12
private let expandedLines = 400
private let collapsedLineChars = 400
private let expandedLineChars = 4_000
private let expandedMaxChars = 80_000

/// Corner radius of tool rows and tool groups.
private let toolRadius: CGFloat = 12

/// Collapsible compact row for one tool call (inside assistant messages and as standalone tool rows).
/// Standalone it draws its own rounded fill; inside a `ToolGroup` the group draws it.
struct ToolCard: View, Equatable {
    let call: ToolCallView
    let standalone: Bool

    @State private var expanded: Bool

    /// `initiallyExpanded` comes from Settings › Expand Tool Output; the user can still toggle each card.
    init(call: ToolCallView, initiallyExpanded: Bool = false, standalone: Bool = true) {
        self.call = call
        self.standalone = standalone
        _expanded = State(initialValue: initiallyExpanded)
    }

    static func == (lhs: ToolCard, rhs: ToolCard) -> Bool {
        lhs.standalone == rhs.standalone && lhs.call == rhs.call
    }

    var body: some View {
        if standalone {
            content
                .background(.fill.quaternary, in: .rect(cornerRadius: toolRadius, style: .continuous))
                .overlay {
                    if call.status == .error {
                        RoundedRectangle(cornerRadius: toolRadius, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.45), lineWidth: 0.5)
                    }
                }
                .clipShape(.rect(cornerRadius: toolRadius, style: .continuous))
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                ToolDetails(call: call)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var header: some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: toolIcon(call.name))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(call.status == .error ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                    .symbolEffect(.pulse, options: .repeating, isActive: call.status == .running)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(call.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        let summary = firstLine(call.summary).trimmingCharacters(in: .whitespaces)
                        if !summary.isEmpty {
                            Text(summary)
                                .font(Oms.monoSmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(looksLikePath(summary) ? .middle : .tail)
                        }
                    }
                    if let intent = call.intent, !intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(intent)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ToolStatusIndicator(status: call.status, size: 12)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "Collapse tool call" : "Expand tool call")
    }

    private func firstLine(_ text: String) -> String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    /// Paths keep their file name visible (middle truncation); commands keep their start.
    private func looksLikePath(_ text: String) -> Bool {
        text.contains("/") && !text.contains(" ")
    }
}

/// Consecutive tool calls of one assistant message in one rounded container with hairline
/// dividers between rows (like an inset grouped list section).
struct ToolGroup: View, Equatable {
    let calls: [ToolCallView]
    let initiallyExpanded: Bool

    init(calls: [ToolCallView], initiallyExpanded: Bool = false) {
        self.calls = calls
        self.initiallyExpanded = initiallyExpanded
    }

    static func == (lhs: ToolGroup, rhs: ToolGroup) -> Bool {
        lhs.initiallyExpanded == rhs.initiallyExpanded && lhs.calls == rhs.calls
    }

    var body: some View {
        let failed = calls.contains { $0.status == .error }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(calls.enumerated()), id: \.element.toolCallId) { index, call in
                if index > 0 {
                    Divider().padding(.leading, 36)
                }
                ToolCard(call: call, initiallyExpanded: initiallyExpanded, standalone: false)
                    .equatable()
                    .id(call.toolCallId)
            }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: toolRadius, style: .continuous))
        .overlay {
            if failed {
                RoundedRectangle(cornerRadius: toolRadius, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.5)
            }
        }
        .clipShape(.rect(cornerRadius: toolRadius, style: .continuous))
    }
}

struct ToolStatusIndicator: View {
    let status: ToolStatus
    var size: CGFloat = 18

    init(status: ToolStatus, size: CGFloat = 18) {
        self.status = status
        self.size = size
    }

    var body: some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .frame(width: max(size, 14), height: max(size, 14))
                .accessibilityLabel("Running")
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: size * 0.9, weight: .bold))
                .foregroundStyle(Oms.Status.live)
                .frame(width: size, height: size)
                .accessibilityLabel("Done")
        case .error:
            Image(systemName: "xmark.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.red)
                .accessibilityLabel("Failed")
        case .unknown:
            EmptyView()
        }
    }
}

private struct ToolDetails: View {
    let call: ToolCallView

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            let args = call.argsJson.trimmingCharacters(in: .whitespacesAndNewlines)
            if !args.isEmpty && args != "{}" {
                SectionLabel("Arguments")
                MonoBlock(text: args)
            }
            if call.resultMissing {
                Text("Result not on this page")
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
            } else if let output = call.output {
                SectionLabel(outputLabel)
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("(no output)")
                        .font(Oms.monoSmall)
                        .foregroundStyle(.secondary)
                } else {
                    MonoBlock(text: output, isError: call.status == .error)
                }
            } else if call.status == .running {
                Text("Waiting for output…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if call.imageCount > 0 {
                ImagesLabel(count: call.imageCount)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private var outputLabel: String {
        switch call.status {
        case .error: return "Error"
        case .running: return "Output (live)"
        default: return "Output"
        }
    }
}

struct SectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
    }
}

struct ImagesLabel: View {
    let count: Int

    init(count: Int) {
        self.count = count
    }

    var body: some View {
        Label(pluralize(count, "image"), systemImage: "photo")
            .font(.caption.weight(.medium))
            .labelStyle(.titleAndIcon)
    }
}

/// Monospace block that scrolls horizontally (no soft wrap). Shows the first lines with a
/// "Show more" toggle; very large text is clipped.
struct MonoBlock: View, Equatable {
    let text: String
    var isError: Bool = false

    @State private var showAll = false

    init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    static func == (lhs: MonoBlock, rhs: MonoBlock) -> Bool {
        lhs.isError == rhs.isError && lhs.text == rhs.text
    }

    var body: some View {
        let cleaned = cleanTerminalText(trimEnd(text))
        let collapsed = clipText(cleaned, maxLines: collapsedLines, maxLineChars: collapsedLineChars, maxChars: Int.max)
        let shown = showAll
            ? clipText(cleaned, maxLines: expandedLines, maxLineChars: expandedLineChars, maxChars: expandedMaxChars)
            : collapsed
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                Text(shown.text)
                    .font(Oms.monoSmall)
                    .lineSpacing(Oms.monoLineSpacing)
                    .foregroundStyle(isError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if showAll && shown.hiddenLines > 0 {
                Text("… \(pluralize(shown.hiddenLines, "more line")) not shown")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
            if collapsed.truncated {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { showAll.toggle() }
                } label: {
                    Text(toggleLabel(collapsed))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 8))
    }

    private func toggleLabel(_ collapsed: ClippedText) -> String {
        if showAll { return "Show less" }
        if collapsed.hiddenLines > 0 { return "Show more (\(pluralize(collapsed.hiddenLines, "line")))" }
        return "Show more"
    }
}

/// Monospace box with its own vertical and horizontal scroll, capped at `maxHeight` (approval bodies).
struct ScrollableMonoBox: View, Equatable {
    let text: String
    let maxHeight: CGFloat

    init(text: String, maxHeight: CGFloat) {
        self.text = text
        self.maxHeight = maxHeight
    }

    var body: some View {
        let cleaned = clipText(
            cleanTerminalText(text), maxLines: expandedLines, maxLineChars: expandedLineChars, maxChars: expandedMaxChars
        ).text
        let label = Text(cleaned)
            .font(Oms.mono)
            .lineSpacing(Oms.monoLineSpacing)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: true)
            .textSelection(.enabled)
            .padding(12)
        // Hug short text; scroll both ways once it is taller than maxHeight.
        ViewThatFits(in: .vertical) {
            ScrollView(.horizontal) { label }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            ScrollView([.vertical, .horizontal]) { label }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .topLeading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
    }
}

private func trimEnd(_ s: String) -> String {
    var end = s.endIndex
    while end > s.startIndex {
        let prev = s.index(before: end)
        if s[prev].isWhitespace { end = prev } else { break }
    }
    return String(s[..<end])
}
