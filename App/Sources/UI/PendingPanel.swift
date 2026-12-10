import OmsProtocol
import SwiftUI

/*
 * Host requests in the Minimal glass design:
 * - Tool approvals float up as a glass capsule above the composer ("Allow oms to run", the command,
 *   Deny / Always / Allow).
 * - Questions (select requests) open a bottom sheet over a scrim: caption, title, an inset group of
 *   options with check circles, "+ Other…", a solid Continue, and Chat about this / Stop.
 * - Free-text answers (editor requests) use the composer's answer mode (see SessionScreenImpl).
 */

private let sentinels: Set<String> = [PendingRequest.other, PendingRequest.chat, PendingRequest.next]

extension PendingRequest {
    /// A question mirrored from the `ask` tool (cancelling it aborts the agent's turn).
    var isAskQuestion: Bool {
        !isApproval && kind == .select &&
            (selectionMarker != nil || options.contains { sentinels.contains($0.label) })
    }

    /// Shown in the question sheet (approvals use the capsule, editors the composer).
    var isQuestion: Bool { kind == .select && !isApproval }

    var hasChatOption: Bool { options.contains { $0.label == PendingRequest.chat } }
}

// MARK: - Approval capsule

struct ApprovalCapsule: View {
    let request: PendingRequest
    let total: Int
    let enabled: Bool
    let onPick: (String) -> Void

    @State private var approveTick = 0
    @State private var denyTick = 0

    init(request: PendingRequest, total: Int, enabled: Bool, onPick: @escaping (String) -> Void) {
        self.request = request
        self.total = total
        self.enabled = enabled
        self.onPick = onPick
    }

    private var tool: String {
        let raw = request.approvalTool ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "a tool" : raw
    }

    private var detail: String {
        guard let newline = request.title.firstIndex(of: "\n") else { return "" }
        return cleanTerminalText(
            String(request.title[request.title.index(after: newline)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    var body: some View {
        let approve = request.approveOnceLabel
        let deny = request.denyLabel
        let others = request.options.map(\.label).filter { $0 != approve && $0 != deny }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Allow oms to run \(Text(tool).font(Mini.mono(12, .semibold)))")
                    .font(Mini.font(12.5))
                    .foregroundStyle(Mini.ink(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if total > 1 {
                    Text("1 of \(total)")
                        .font(Mini.font(11.5, .medium))
                        .monospacedDigit()
                        .foregroundStyle(Mini.ink(0.5))
                }
            }
            if !detail.isEmpty {
                ScrollView {
                    Text(detail)
                        .font(Mini.mono(13.5))
                        .lineSpacing(3)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 132)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let deny {
                    Button {
                        denyTick += 1
                        onPick(deny)
                    } label: { QuietCapsule(title: deny) }
                        .buttonStyle(.press(0.96))
                }
                if others.count == 1, let other = others.first {
                    Button { onPick(other) } label: { QuietCapsule(title: shortLabel(other)) }
                        .buttonStyle(.press(0.96))
                        .accessibilityLabel(other)
                } else if others.count > 1 {
                    Menu {
                        ForEach(others, id: \.self) { label in
                            Button(label) { onPick(label) }
                        }
                    } label: { QuietCapsule(title: "More") }
                }
                if let approve {
                    Button {
                        approveTick += 1
                        onPick(approve)
                    } label: { SolidCapsule(title: "Allow") }
                        .buttonStyle(.press(0.96))
                        .accessibilityLabel(approve)
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
            if !enabled {
                Text("Reconnect to answer.")
                    .font(Mini.font(12.5, .medium))
                    .foregroundStyle(Mini.diffDel)
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 30, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
        .padding(.horizontal, 12)
        .appHaptic(.success, trigger: approveTick)
        .appHaptic(.warning, trigger: denyTick)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Approval needed")
    }

    /// "Approve bash for this session" → "Always"; other labels as they are.
    private func shortLabel(_ label: String) -> String {
        let lower = label.lowercased()
        if lower.contains("session") || lower.contains("always") { return "Always" }
        return label
    }
}

// MARK: - Question sheet

/// Full-screen overlay: scrim plus the question card at the bottom.
struct QuestionOverlay: View {
    let request: PendingRequest
    let total: Int
    let enabled: Bool
    let waiting: Bool
    let onRespond: (PendingRequest, String?) -> Void
    let onWriteInstead: () -> Void
    let onToast: (String) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture { if !waiting { onWriteInstead() } }
                .accessibilityHidden(true)
            QuestionCard(
                request: request,
                total: total,
                enabled: enabled,
                waiting: waiting,
                onRespond: onRespond,
                onWriteInstead: onWriteInstead,
                onToast: onToast
            )
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }
}

private struct QuestionCard: View {
    let request: PendingRequest
    let total: Int
    let enabled: Bool
    let waiting: Bool
    let onRespond: (PendingRequest, String?) -> Void
    let onWriteInstead: () -> Void
    let onToast: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var confirmStop = false
    @State private var pickTick = 0
    @State private var optionsHeight: CGFloat = 0

    private var active: Bool { enabled && !waiting }

    private var marker: String? { request.selectionMarker }
    private var markable: Int { marker == nil ? 0 : min(max(request.markableCount, 0), request.options.count) }

    private func isAction(_ index: Int, _ label: String) -> Bool {
        sentinels.contains(label) || (marker != nil && index >= markable)
    }

    private var caption: String {
        if !request.isAskQuestion { return "Choose an option" }
        return marker == "checkbox" ? "oms is asking \u{00B7} choose any" : "oms is asking"
    }

    var body: some View {
        let indexed = Array(request.options.enumerated())
        let rows = indexed.filter { !isAction($0.offset, $0.element.label) }
        let hasOther = request.options.contains { $0.label == PendingRequest.other }
        let hasNext = request.options.contains { $0.label == PendingRequest.next }
        let extraActions = indexed.filter { isAction($0.offset, $0.element.label) && !sentinels.contains($0.element.label) }
        let checked = request.checkedIndices.count

        VStack(alignment: .leading, spacing: 14) {
            Capsule()
                .fill(Mini.ink(0.3))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(caption)
                        .font(Mini.font(12.5))
                        .foregroundStyle(Mini.ink(0.55))
                    Spacer()
                    if waiting {
                        ProgressView().controlSize(.mini)
                    } else if total > 1 {
                        Text("1 of \(total)")
                            .font(Mini.font(11.5, .medium))
                            .monospacedDigit()
                            .foregroundStyle(Mini.ink(0.5))
                    }
                }
                Text(request.title)
                    .font(Mini.font(21, .bold))
                    .tracking(-0.4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6)

            // Hugs short option lists; scrolls once they are taller than 380.
            ScrollView {
                optionsGroup(rows: rows, hasOther: hasOther)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { optionsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: optionsHeight > 0 ? min(optionsHeight, 380) : nil)

            if !extraActions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(extraActions, id: \.offset) { _, option in
                        Button { pick(option.label) } label: { QuietCapsule(title: option.label) }
                            .buttonStyle(.press(0.96))
                    }
                }
                .disabled(!active)
            }

            if hasNext {
                Button {
                    if marker == "checkbox" && checked == 0 {
                        onToast("Pick at least one")
                    } else {
                        pick(PendingRequest.next)
                    }
                } label: {
                    SolidCapsule(title: checked > 0 && marker == "checkbox" ? "Continue with \(checked)" : "Continue", height: 52)
                        .contentTransition(.numericText(value: Double(checked)))
                }
                .buttonStyle(.press(0.97))
                .disabled(!active)
                .opacity(active ? 1 : 0.5)
            }

            HStack {
                if request.hasChatOption {
                    Button("Chat about this") { pick(PendingRequest.chat) }
                        .disabled(!active)
                } else {
                    Button("Write a message", action: onWriteInstead)
                        .disabled(waiting)
                }
                Spacer()
                Button(request.isAskQuestion ? "Stop" : "Cancel") {
                    if request.isAskQuestion { confirmStop = true } else { onRespond(request, nil) }
                }
                .disabled(!active)
            }
            .font(Mini.font(14.5))
            .foregroundStyle(Mini.ink(0.7))
            .buttonStyle(.press(0.96))
            .padding(.horizontal, 8)

            if !enabled && !waiting {
                Text("Reconnect to answer.")
                    .font(Mini.font(12.5, .medium))
                    .foregroundStyle(Mini.diffDel)
                    .padding(.horizontal, 8)
            }
        }
        .padding(.top, 10)
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
        .background(sheetFill, in: .rect(cornerRadius: 46, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: 46, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 30, y: -6)
        .animation(.smooth(duration: 0.25), value: request)
        .appHaptic(.selection, trigger: pickTick)
        .onChange(of: request.reqId) { confirmStop = false }
        .alert("Stop the agent?", isPresented: $confirmStop) {
            Button("Stop", role: .destructive) { onRespond(request, nil) }
            if request.hasChatOption {
                Button("Chat about this") { pick(PendingRequest.chat) }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(
                request.hasChatOption
                    ? "Stopping ends the agent's current turn. To skip the question and keep it running, choose \u{201C}Chat about this\u{201D}."
                    : "Stopping ends the agent's current turn."
            )
        }
    }

    private var sheetFill: LinearGradient {
        let dark = scheme == .dark
        return LinearGradient(
            colors: dark
                ? [Color(rgb: 0x505056).opacity(0.55), Color(rgb: 0x141416).opacity(0.84)]
                : [Color.white.opacity(0.7), Color.white.opacity(0.92)],
            startPoint: UnitPoint(x: 0.2, y: 0),
            endPoint: UnitPoint(x: 0.8, y: 1)
        )
    }

    private func optionsGroup(rows: [(offset: Int, element: RequestOption)], hasOther: Bool) -> some View {
        MiniGroup {
            ForEach(rows, id: \.offset) { index, option in
                OptionRow(
                    option: option,
                    marker: index < markable ? marker : nil,
                    checked: request.checkedIndices.contains(index),
                    enabled: active
                ) { pick(option.label) }
            }
            if hasOther {
                Button { pick(PendingRequest.other) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .regular))
                            .frame(width: 24)
                        Text("Other\u{2026}")
                            .font(Mini.font(15))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(Mini.ink(0.7))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 15)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!active)
            }
        }
    }

    private func pick(_ label: String) {
        pickTick += 1
        onRespond(request, label)
    }
}

private struct OptionRow: View {
    let option: RequestOption
    let marker: String?
    let checked: Bool
    let enabled: Bool
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 12) {
                if marker != nil {
                    ZStack {
                        if checked {
                            Circle().fill(Mini.solid)
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundStyle(Mini.onSolid)
                        } else {
                            Circle().strokeBorder(Mini.ink(0.35), lineWidth: 1.5)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .animation(.snappy(duration: 0.18), value: checked)
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(Mini.font(15, .medium))
                        .foregroundStyle(.primary)
                    if let description = option.description,
                       !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(description)
                            .font(Mini.font(12.5))
                            .foregroundStyle(Mini.ink(0.5))
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if marker == nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Mini.ink(0.3))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityAddTraits(marker != nil && checked ? .isSelected : [])
        .accessibilityValue(marker == "checkbox" ? (checked ? "Checked" : "Unchecked") : "")
    }
}
