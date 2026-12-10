import OmsProtocol
import SwiftUI

/*
 * Tool call card (port of ToolCard.kt) plus small shared pieces other screens use:
 * ToolStatusIndicator, SectionLabel, ImagesLabel, MonoBlock, ScrollableMonoBox.
 *
 * Content, not chrome: subtle filled rounded rect, no borders except a red hairline on errors.
 */

private let collapsedLines = 12
private let expandedLines = 400
private let collapsedLineChars = 400
private let expandedLineChars = 4_000
private let expandedMaxChars = 80_000

/// Collapsible card for one tool call (inside assistant messages and as standalone tool rows).
struct ToolCard: View, Equatable {
    let call: ToolCallView

    @State private var expanded: Bool

    /// `initiallyExpanded` comes from Settings › Expand Tool Output; the user can still toggle each card.
    init(call: ToolCallView, initiallyExpanded: Bool = false) {
        self.call = call
        _expanded = State(initialValue: initiallyExpanded)
    }

    static func == (lhs: ToolCard, rhs: ToolCard) -> Bool { lhs.call == rhs.call }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                ToolDetails(call: call)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: Oms.cardRadius))
        .overlay {
            if call.status == .error {
                RoundedRectangle(cornerRadius: Oms.cardRadius)
                    .strokeBorder(Color.red.opacity(0.45), lineWidth: 1)
            }
        }
        .clipShape(.rect(cornerRadius: Oms.cardRadius))
    }

    private var header: some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                ToolIconBadge(name: call.name, running: call.status == .running)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(call.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        let summary = firstLine(call.summary)
                        if !summary.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(summary)
                                .font(Oms.monoSmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    if let intent = call.intent, !intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(intent)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ToolStatusIndicator(status: call.status)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "Collapse tool call" : "Expand tool call")
    }

    private func firstLine(_ text: String) -> String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }
}

private struct ToolIconBadge: View {
    let name: String
    let running: Bool

    var body: some View {
        Image(systemName: toolIcon(name))
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.tint)
            .symbolEffect(.pulse, options: .repeating, isActive: running)
            .frame(width: 30, height: 30)
            .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 8))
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
                .controlSize(.small)
                .frame(width: size, height: size)
                .accessibilityLabel("Running")
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(Oms.Status.live)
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
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            let args = call.argsJson.trimmingCharacters(in: .whitespacesAndNewlines)
            if !args.isEmpty && args != "{}" {
                SectionLabel("Arguments")
                MonoBlock(text: args)
            }
            if call.resultMissing {
                Text("Result not on this page")
                    .font(.footnote)
                    .italic()
                    .foregroundStyle(.secondary)
            } else if let output = call.output {
                SectionLabel(outputLabel)
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("(no output)")
                        .font(Oms.mono)
                        .foregroundStyle(.secondary)
                } else {
                    MonoBlock(text: output, isError: call.status == .error)
                }
            } else if call.status == .running {
                Text("Waiting for output…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if call.imageCount > 0 {
                ImagesLabel(count: call.imageCount)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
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
                    .font(Oms.mono)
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
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 10))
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
