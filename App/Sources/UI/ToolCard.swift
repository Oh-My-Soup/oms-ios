import OmsProtocol
import SwiftUI

/*
 * Tool activity in the Minimal glass design: consecutive tool calls collapse into one quiet
 * "steps" card. The header shows the running step (with a pulsing dot) or "N steps"; expanded,
 * one mono row per tool (status glyph, tool name, argument, meta). Tapping a row opens its output
 * (diff lines colored). write / edit / bash rows open by default.
 */

private let collapsedLines = 12
private let expandedLines = 400
private let collapsedLineChars = 400
private let expandedLineChars = 4_000
private let expandedMaxChars = 80_000

/// One card for a run of consecutive tool calls.
struct StepsGroup: View, Equatable {
    let calls: [ToolCallView]
    let expandAll: Bool

    @State private var expanded: Bool

    init(calls: [ToolCallView], expandAll: Bool = false) {
        self.calls = calls
        self.expandAll = expandAll
        _expanded = State(initialValue: expandAll)
    }

    static func == (lhs: StepsGroup, rhs: StepsGroup) -> Bool {
        lhs.expandAll == rhs.expandAll && lhs.calls == rhs.calls
    }

    private var running: ToolCallView? { calls.last { $0.status == .running } }
    private var failed: Int { calls.filter { $0.status == .error }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(calls, id: \.toolCallId) { call in
                        StepRow(call: call, initiallyOpen: expandAll || opensByDefault(call))
                            .equatable()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(Mini.ink(0.05), in: .rect(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Mini.ink(0.08), lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
    }

    private var header: some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                if let running {
                    PulseDot(size: 7)
                    Text(stepTitle(running))
                        .font(Mini.font(14, .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(calls.count == 1 ? stepTitle(calls[0]) : "\(calls.count) steps")
                        .font(Mini.font(14, .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if failed > 0 {
                    Text("\u{00B7} \(failed) failed")
                        .font(Mini.font(13, .medium))
                        .foregroundStyle(Mini.diffDel)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Mini.ink(0.45))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "Collapse steps" : "Expand steps")
    }

    private func opensByDefault(_ call: ToolCallView) -> Bool {
        let n = call.name.lowercased()
        return n.contains("write") || n.contains("edit") || n.contains("patch") || n == "bash"
    }
}

/// "Read src/routes/bookings.ts": the tool name capitalized plus its argument summary.
func stepTitle(_ call: ToolCallView) -> String {
    let name = call.name.replacingOccurrences(of: "_", with: " ")
    let cap = name.prefix(1).uppercased() + name.dropFirst()
    let arg = firstLine(call.summary).trimmingCharacters(in: .whitespaces)
    return arg.isEmpty ? cap : "\(cap) \(arg)"
}

private func firstLine(_ text: String) -> String {
    text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
}

private func isDiffTool(_ name: String) -> Bool {
    let n = name.lowercased()
    return n.contains("edit") || n.contains("write") || n.contains("patch") || n.contains("diff")
}

/// Short trailing fact for a step: `+24 -3`, `0 hits`, `11 pass`, `failed`.
func stepMeta(_ call: ToolCallView) -> String? {
    if call.status == .error { return "failed" }
    guard let output = call.output, call.status == .done else { return nil }
    let lines = output.split(separator: "\n", omittingEmptySubsequences: true)
    let n = call.name.lowercased()
    if isDiffTool(n) {
        let adds = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
        let dels = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
        if adds == 0 && dels == 0 { return nil }
        return [adds > 0 ? "+\(adds)" : nil, dels > 0 ? "-\(dels)" : nil].compactMap { $0 }.joined(separator: " ")
    }
    if n.contains("grep") || n.contains("search") || n.contains("find") || n.contains("glob") {
        let hits = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return hits == 1 ? "1 hit" : "\(hits) hits"
    }
    if let match = output.range(of: #"(\d+) pass"#, options: .regularExpression) {
        return String(output[match])
    }
    return nil
}

private struct StepRow: View, Equatable {
    let call: ToolCallView
    @State private var open: Bool

    init(call: ToolCallView, initiallyOpen: Bool) {
        self.call = call
        _open = State(initialValue: initiallyOpen)
    }

    static func == (lhs: StepRow, rhs: StepRow) -> Bool { lhs.call == rhs.call }

    private var hasDetail: Bool {
        call.resultMissing || call.output != nil || call.imageCount > 0 || !trivialArgs
    }

    private var trivialArgs: Bool {
        let args = call.argsJson.trimmingCharacters(in: .whitespacesAndNewlines)
        return args.isEmpty || args == "{}"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard hasDetail else { return }
                withAnimation(.snappy(duration: 0.22)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    glyph.frame(width: 12)
                    Text(call.name)
                        .font(Mini.mono(12))
                        .foregroundStyle(Mini.ink(0.6))
                        .lineLimit(1)
                        .frame(minWidth: 40, alignment: .leading)
                        .fixedSize()
                    let arg = firstLine(call.summary).trimmingCharacters(in: .whitespaces)
                    Text(arg)
                        .font(Mini.mono(12))
                        .foregroundStyle(Mini.ink(0.85))
                        .lineLimit(1)
                        .truncationMode(arg.contains("/") && !arg.contains(" ") ? .middle : .tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let meta = stepMeta(call) {
                        Text(meta)
                            .font(Mini.mono(12, .medium))
                            .foregroundStyle(call.status == .error ? Mini.diffDel : Color.primary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(hasDetail ? (open ? "Hide output" : "Show output") : "")

            if open && hasDetail {
                detail
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch call.status {
        case .running:
            PulseDot(size: 7)
                .accessibilityLabel("Running")
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Mini.ink(0.6))
                .accessibilityLabel("Done")
        case .error:
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Mini.diffDel)
                .accessibilityLabel("Failed")
        case .unknown:
            Image(systemName: "minus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Mini.ink(0.35))
        }
    }

    @ViewBuilder
    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if call.resultMissing {
                Text("Result not on this page")
                    .font(Mini.font(12))
                    .italic()
                    .foregroundStyle(Mini.ink(0.5))
            } else if let output = call.output {
                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("(no output)")
                        .font(Mini.mono(11))
                        .foregroundStyle(Mini.ink(0.5))
                } else {
                    StepOutput(text: output, diff: isDiffTool(call.name), isError: call.status == .error)
                        .equatable()
                }
            } else if call.status == .running {
                Text("Waiting for output\u{2026}")
                    .font(Mini.font(12))
                    .foregroundStyle(Mini.ink(0.5))
            } else if !trivialArgs {
                StepOutput(text: call.argsJson, diff: false, isError: false)
                    .equatable()
            }
            if call.imageCount > 0 {
                ImagesLabel(count: call.imageCount)
                    .foregroundStyle(Mini.ink(0.5))
            }
        }
        .padding(.leading, 20)
    }
}

/// Mono output block (black 35%, radius 12). Diff `+`/`-` lines are colored; long output shows
/// its first lines with a "Show more" toggle and scrolls sideways (no soft wrap).
struct StepOutput: View, Equatable {
    let text: String
    let diff: Bool
    let isError: Bool

    @State private var showAll = false

    init(text: String, diff: Bool, isError: Bool) {
        self.text = text
        self.diff = diff
        self.isError = isError
    }

    static func == (lhs: StepOutput, rhs: StepOutput) -> Bool {
        lhs.text == rhs.text && lhs.diff == rhs.diff && lhs.isError == rhs.isError
    }

    var body: some View {
        let cleaned = cleanTerminalText(trimEnd(text))
        let collapsed = clipText(cleaned, maxLines: collapsedLines, maxLineChars: collapsedLineChars, maxChars: Int.max)
        let shown = showAll
            ? clipText(cleaned, maxLines: expandedLines, maxLineChars: expandedLineChars, maxChars: expandedMaxChars)
            : collapsed
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                Text(styled(shown.text))
                    .font(Mini.mono(11))
                    .lineSpacing(4)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if collapsed.truncated {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { showAll.toggle() }
                } label: {
                    Text(showAll ? "Show less" : (collapsed.hiddenLines > 0 ? "Show \(pluralize(collapsed.hiddenLines, "more line"))" : "Show more"))
                        .font(Mini.font(12, .semibold))
                        .foregroundStyle(Mini.ink(0.7))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Mini.codeFill, in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func styled(_ text: String) -> AttributedString {
        var out = AttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            var piece = AttributedString(String(line) + (index < lines.count - 1 ? "\n" : ""))
            piece.foregroundColor = color(for: line)
            out.append(piece)
        }
        return out
    }

    private func color(for line: Substring) -> Color {
        if isError { return Mini.diffDel }
        if diff {
            if line.hasPrefix("+") && !line.hasPrefix("+++") { return Mini.diffAdd }
            if line.hasPrefix("-") && !line.hasPrefix("---") { return Mini.diffDel }
        }
        return Mini.ink(0.85)
    }
}

struct ImagesLabel: View {
    let count: Int

    init(count: Int) {
        self.count = count
    }

    var body: some View {
        Label(pluralize(count, "image"), systemImage: "photo")
            .font(Mini.font(12, .medium))
            .labelStyle(.titleAndIcon)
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
