import OmsProtocol
import SwiftUI

/*
 * Port of PendingPanel.kt: the host dialog that replaces the composer while a request is pending.
 * Floats over the bottom of the transcript as Liquid Glass.
 */

private let sentinels: Set<String> = [PendingRequest.other, PendingRequest.chat, PendingRequest.next]

extension PendingRequest {
    /// A question mirrored from the `ask` tool (cancelling it aborts the agent's turn).
    var isAskQuestion: Bool {
        !isApproval && kind == .select &&
            (selectionMarker != nil || options.contains { sentinels.contains($0.label) })
    }
}

/// Replaces the composer while a host dialog is pending. Shows the first request of the queue.
/// `waiting` renders a just-answered request disabled while the host sends its follow-up step.
struct PendingPanel: View {
    let request: PendingRequest
    let total: Int
    let enabled: Bool
    let waiting: Bool
    let isStreaming: Bool
    let onRespond: (PendingRequest, String?) -> Void
    let onStop: () -> Void
    let onWriteInstead: () -> Void

    @State private var confirmCancel = false
    @State private var contentHeight: CGFloat = 0
    @State private var approveTick = 0
    @State private var denyTick = 0

    init(
        request: PendingRequest,
        total: Int,
        enabled: Bool,
        waiting: Bool,
        isStreaming: Bool,
        onRespond: @escaping (PendingRequest, String?) -> Void,
        onStop: @escaping () -> Void,
        onWriteInstead: @escaping () -> Void
    ) {
        self.request = request
        self.total = total
        self.enabled = enabled
        self.waiting = waiting
        self.isStreaming = isStreaming
        self.onRespond = onRespond
        self.onStop = onStop
        self.onWriteInstead = onWriteInstead
    }

    private var active: Bool { enabled && !waiting }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                PanelHeader(request: request, total: total, waiting: waiting)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        requestBody
                        if !enabled && !waiting {
                            Text("Reconnect to answer.")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: contentHeight)
                footer
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
        .padding(.horizontal, 10)
        .animation(.smooth, value: request)
        .animation(.smooth, value: waiting)
        .appHaptic(.success, trigger: approveTick)
        .appHaptic(.warning, trigger: denyTick)
        .onChange(of: request.reqId) { confirmCancel = false }
        .alert("Cancel this question?", isPresented: $confirmCancel) {
            Button("Cancel and abort", role: .destructive) {
                onRespond(request, nil)
            }
            if hasChat {
                Button("Chat about this") {
                    onRespond(request, PendingRequest.chat)
                }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(
                hasChat
                    ? "Cancelling aborts the agent's current turn. To skip the question and keep the agent running, choose \u{201C}Chat about this\u{201D} instead."
                    : "Cancelling aborts the agent's current turn."
            )
        }
    }

    private var hasChat: Bool { request.options.contains { $0.label == PendingRequest.chat } }

    @ViewBuilder
    private var requestBody: some View {
        if request.isApproval {
            ApprovalBody(request: request, enabled: active) { label in
                if label == request.approveOnceLabel { approveTick += 1 }
                if label == request.denyLabel { denyTick += 1 }
                onRespond(request, label)
            }
        } else if request.kind == .editor {
            EditorBody(request: request, enabled: active, onRespond: onRespond)
                .id(request.reqId)
        } else {
            SelectBody(request: request, enabled: active, onRespond: onRespond)
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button(action: onWriteInstead) {
                Label("Write a message", systemImage: "keyboard")
            }
            .disabled(waiting)
            Spacer(minLength: 8)
            if isStreaming {
                Button("Stop", role: .destructive, action: onStop)
                    .tint(.red)
                    .disabled(!enabled)
            }
            if request.kind == .select && !request.isApproval {
                Button("Cancel") {
                    if request.isAskQuestion { confirmCancel = true } else { onRespond(request, nil) }
                }
                .disabled(!active)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
        .padding(.vertical, 6)
    }
}

// MARK: - Header

private struct PanelHeader: View {
    let request: PendingRequest
    let total: Int
    let waiting: Bool

    var body: some View {
        let tint: Color = request.isApproval ? Oms.Status.warn : Color.accentColor
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity, alignment: .leading)
            if waiting {
                ProgressView().controlSize(.small)
            } else if total > 1 {
                Text("1 of \(total)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var symbol: String {
        if request.isApproval { return "exclamationmark.shield" }
        if request.kind == .editor { return "square.and.pencil" }
        return "questionmark.circle"
    }

    private var title: String {
        if request.isApproval { return "Approval needed" }
        if request.kind == .editor { return "Your answer" }
        if request.isAskQuestion { return "Question" }
        return "Choose an option"
    }
}

// MARK: - Approval

private struct ApprovalBody: View {
    let request: PendingRequest
    let enabled: Bool
    let onPick: (String) -> Void

    var body: some View {
        let rawTool = request.approvalTool ?? ""
        let tool = rawTool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "tool" : rawTool
        let detail: String = {
            guard let newline = request.title.firstIndex(of: "\n") else { return "" }
            return String(request.title[request.title.index(after: newline)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        }()
        Text("Allow \(Text(tool).monospaced().fontWeight(.semibold))?")
            .font(.title3)
        if !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Wrapped, not side-scrolling: commands must be readable before approving them.
            ScrollView {
                Text(cleanTerminalText(detail))
                    .font(Oms.monoSmall)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            .background(.fill.tertiary, in: .rect(cornerRadius: 12))
        }
        let approve = request.approveOnceLabel
        let deny = request.denyLabel
        let others = request.options.map(\.label).filter { $0 != approve && $0 != deny }
        HStack(spacing: 8) {
            if let deny {
                Button(role: .destructive) { onPick(deny) } label: {
                    Label(deny, systemImage: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(.red)
            }
            if let approve {
                Button { onPick(approve) } label: {
                    Label(approve, systemImage: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .disabled(!enabled)
        if !others.isEmpty {
            HStack(spacing: 16) {
                ForEach(others, id: \.self) { label in
                    Button(label) { onPick(label) }
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .buttonStyle(.borderless)
                }
            }
            .frame(maxWidth: .infinity)
            .disabled(!enabled)
        }
    }
}

// MARK: - Select

private struct SelectBody: View {
    let request: PendingRequest
    let enabled: Bool
    let onRespond: (PendingRequest, String?) -> Void

    var body: some View {
        let marker = request.selectionMarker
        let markable = marker == nil ? 0 : min(max(request.markableCount, 0), request.options.count)
        let indexed = Array(request.options.enumerated())
        let isAction = { (index: Int, label: String) -> Bool in
            sentinels.contains(label) || (marker != nil && index >= markable)
        }
        let rows = indexed.filter { !isAction($0.offset, $0.element.label) }
        let actions = indexed.filter { isAction($0.offset, $0.element.label) }

        Text(request.title)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
        if marker == "checkbox" {
            Text("Tap options to toggle them, then continue.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if !rows.isEmpty {
            VStack(spacing: 2) {
                ForEach(rows, id: \.offset) { index, option in
                    OptionRow(
                        option: option,
                        marker: index < markable ? marker : nil,
                        checked: request.checkedIndices.contains(index),
                        highlighted: marker != "checkbox" && index == request.initialIndex && request.checkedIndices.isEmpty,
                        enabled: enabled
                    ) {
                        onRespond(request, option.label)
                    }
                }
            }
        }
        if !actions.isEmpty {
            SentinelFlowLayout(spacing: 8) {
                ForEach(actions, id: \.offset) { _, option in
                    SentinelButton(label: option.label, enabled: enabled) {
                        onRespond(request, option.label)
                    }
                }
            }
        }
    }
}

private struct OptionRow: View {
    let option: RequestOption
    let marker: String?
    let checked: Bool
    let highlighted: Bool
    let enabled: Bool
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 12) {
                if let symbol = markerSymbol {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.body)
                        .foregroundStyle(.primary)
                    if let description = option.description,
                       !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(
                highlighted ? Color.accentColor.opacity(0.14) : Color.clear,
                in: .rect(cornerRadius: 14)
            )
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(marker != nil && checked ? .isSelected : [])
        .accessibilityValue(marker == "checkbox" ? (checked ? "Checked" : "Unchecked") : "")
    }

    private var markerSymbol: String? {
        switch marker {
        case "radio": return checked ? "inset.filled.circle" : "circle"
        case "checkbox": return checked ? "checkmark.circle.fill" : "circle"
        default: return nil
        }
    }
}

private struct SentinelButton: View {
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Group {
            switch label {
            case PendingRequest.next:
                Button(label, action: action).buttonStyle(.glassProminent)
            case PendingRequest.other:
                Button(action: action) { Label(label, systemImage: "square.and.pencil") }
                    .buttonStyle(.glass)
            case PendingRequest.chat:
                Button(action: action) { Label(label, systemImage: "bubble.left.and.bubble.right") }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 6)
            default:
                Button(action: action) { Text(label).lineLimit(2) }
                    .buttonStyle(.glass)
            }
        }
        .controlSize(.regular)
        .disabled(!enabled)
    }
}

/// Wraps its children onto new rows, like Compose's `FlowRow`.
private struct SentinelFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                let fitted = CGSize(width: min(size.width, bounds.width), height: size.height)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - fitted.height) / 2),
                    proposal: ProposedViewSize(fitted)
                )
                x += fitted.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let width = min(size.width, maxWidth)
            let needed = current.indices.isEmpty ? width : current.width + spacing + width
            if !current.indices.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? width : current.width + spacing + width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Editor

private struct EditorBody: View {
    let request: PendingRequest
    let enabled: Bool
    let onRespond: (PendingRequest, String?) -> Void

    @State private var text: String
    @FocusState private var focused: Bool

    init(request: PendingRequest, enabled: Bool, onRespond: @escaping (PendingRequest, String?) -> Void) {
        self.request = request
        self.enabled = enabled
        self.onRespond = onRespond
        _text = State(initialValue: request.prefill ?? "")
    }

    var body: some View {
        Text(request.title)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
        TextField("Type your answer", text: $text, axis: .vertical)
            .lineLimit(3...8)
            .font(Oms.body)
            .textInputAutocapitalization(.sentences)
            .focused($focused)
            .disabled(!enabled)
            .padding(12)
            .background(.fill.tertiary, in: .rect(cornerRadius: 16))
        HStack(spacing: 8) {
            Spacer()
            Button("Cancel") { onRespond(request, nil) }
                .buttonStyle(.glass)
            Button("Submit") {
                focused = false
                onRespond(request, text)
            }
            .buttonStyle(.glassProminent)
        }
        .controlSize(.regular)
        .disabled(!enabled)
    }
}

// MARK: - Previews

private struct PanelPreviewFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        OmsTheme {
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [.blue.opacity(0.25), .teal.opacity(0.2)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                content
            }
        }
    }
}

#Preview("Panel · approval") {
    PanelPreviewFrame {
        PendingPanel(
            request: sampleApprovalRequest(), total: 2, enabled: true, waiting: false, isStreaming: true,
            onRespond: { _, _ in }, onStop: {}, onWriteInstead: {}
        )
    }
}

#Preview("Panel · ask multi-select") {
    PanelPreviewFrame {
        PendingPanel(
            request: sampleAskMultiSelect(), total: 1, enabled: true, waiting: false, isStreaming: true,
            onRespond: { _, _ in }, onStop: {}, onWriteInstead: {}
        )
    }
}

#Preview("Panel · ask single-select · dark") {
    PanelPreviewFrame {
        PendingPanel(
            request: sampleAskSingleSelect(), total: 1, enabled: true, waiting: false, isStreaming: false,
            onRespond: { _, _ in }, onStop: {}, onWriteInstead: {}
        )
    }
    .preferredColorScheme(.dark)
}

#Preview("Panel · editor") {
    PanelPreviewFrame {
        PendingPanel(
            request: sampleEditorRequest(), total: 1, enabled: true, waiting: false, isStreaming: false,
            onRespond: { _, _ in }, onStop: {}, onWriteInstead: {}
        )
    }
}
