import OmsProtocol
import SwiftUI

/*
 * A subagent opened like a normal agent: its own transcript (read from its session file on the
 * host and polled while open), a top bar with its status, and a composer that messages it.
 * Kill / Revive sit in the ··· menu. Pending approvals still float up here, since a subagent's
 * tool approvals reach the phone like the main agent's.
 */
struct AgentScreen: View {
    let agent: AgentInfo?
    let agentId: String
    let view: AgentTranscriptView?
    let approval: PendingRequest?
    let pendingCount: Int
    let writable: Bool
    let live: Bool
    let phase: Phase
    let onBack: () -> Void
    let onCommand: (AgentCommand, String?) -> Void
    let onRespond: (PendingRequest, String) -> Void
    let onToast: (String) -> Void

    @State private var draft = ""

    private var name: String { agent?.displayName ?? agentId }
    private var running: Bool { agent?.status == "running" }

    private var items: [TranscriptItem] { view?.items ?? [] }

    var body: some View {
        ZStack {
            MiniBackground()
            content
                .safeAreaBar(edge: .top) { topBar }
                .safeAreaBar(edge: .bottom) { bottom }
        }
        .tint(Color.primary)
    }

    @ViewBuilder
    private var content: some View {
        if let error = view?.error, items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Mini.ink(0.4))
                Text(error)
                    .font(Mini.font(14))
                    .foregroundStyle(Mini.ink(0.55))
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if view == nil || (view?.loading == true && items.isEmpty) {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading \(name)\u{2019}s transcript\u{2026}")
                    .font(Mini.font(14))
                    .foregroundStyle(Mini.ink(0.5))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Transcript(
                items: items,
                hasOlder: false,
                loadingOlder: false,
                showWorking: running && !lastIsStreaming,
                aborting: false,
                phase: phase,
                onLoadOlder: {}
            )
            .id(agentId)
        }
    }

    private var lastIsStreaming: Bool {
        if case .assistant(let last) = items.last { return last.streaming }
        return false
    }

    // MARK: Top bar

    private var statusLine: String {
        guard let agent else { return "subagent" }
        var parts: [String] = []
        switch agent.status {
        case "running": parts.append("running")
        case "aborted": parts.append("killed")
        default: parts.append(agent.status)
        }
        if let progress = agent.progress {
            if progress.durationMs > 0 { parts.append(formatDuration(progress.durationMs)) }
            if progress.toolCount > 0 { parts.append(pluralize(progress.toolCount, "step")) }
            if running, let tool = progress.currentTool { parts.append(tool) }
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var topBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.press(0.92))
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back to the main agent")

                VStack(spacing: 1) {
                    Text("@\(name)")
                        .font(Mini.font(14, .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if running {
                            PulseDot(color: Mini.live, size: 6)
                        } else {
                            Circle()
                                .fill(agent?.status == "aborted" ? Mini.diffDel : Mini.ink(0.4))
                                .frame(width: 6, height: 6)
                        }
                        Text(statusLine)
                            .font(Mini.font(11))
                            .foregroundStyle(Mini.ink(0.55))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)

                Menu {
                    if let task = agent?.progress?.task, !task.isEmpty {
                        Text(task)
                    }
                    if canKill {
                        Button("Kill \(name)", systemImage: "xmark.octagon", role: .destructive) {
                            onCommand(.kill, nil)
                            onToast("Killed \(name)")
                        }
                    }
                    if canRevive {
                        Button("Revive \(name)", systemImage: "arrow.counterclockwise") {
                            onCommand(.revive, nil)
                            onToast("Revived \(name)")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .disabled(!writable)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Agent actions")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var canKill: Bool { agent?.status == "running" || agent?.status == "idle" }
    private var canRevive: Bool { agent?.status == "parked" || agent?.status == "aborted" }

    // MARK: Bottom

    @ViewBuilder
    private var bottom: some View {
        VStack(spacing: 10) {
            if let approval {
                ApprovalCapsule(request: approval, total: pendingCount, enabled: live) { label in
                    onRespond(approval, label)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if writable {
                Composer(
                    text: $draft,
                    phase: phase,
                    canSend: writable,
                    isStreaming: false,
                    isAborting: false,
                    placeholder: "Message @\(name)\u{2026}",
                    chips: [],
                    onChip: { _ in },
                    onClearChip: { _ in },
                    onSend: send,
                    onStop: {}
                )
            } else {
                ReadOnlyFooter()
            }
        }
        .padding(.bottom, 4)
        .animation(.smooth(duration: 0.3), value: approval?.reqId)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onCommand(.chat, text)
        draft = ""
        onToast("Sent to @\(name)")
    }
}
