import OmsProtocol
import SwiftUI

/*
 * Subagents sheet (Minimal glass): large title, "N running · tap a row for actions", one inset
 * group of subagents. Tapping a row (or swiping it left) slides it over to reveal Message and
 * Kill / Revive. Message closes the sheet and targets the composer at that subagent.
 */

private let statusOrder: [String: Int] = ["running": 0, "idle": 1, "parked": 2, "aborted": 3]
private let revealWidth: CGFloat = 150

struct AgentsSheet: View {
    let agents: [AgentInfo]
    let controlsEnabled: Bool
    let onCommand: (_ agentId: String, AgentCommand, _ text: String?) -> Void
    let onMessage: (AgentInfo) -> Void
    let onOpen: (AgentInfo) -> Void
    let onToast: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var swiped: String?

    init(
        agents: [AgentInfo],
        controlsEnabled: Bool,
        onCommand: @escaping (_ agentId: String, AgentCommand, _ text: String?) -> Void,
        onMessage: @escaping (AgentInfo) -> Void = { _ in },
        onOpen: @escaping (AgentInfo) -> Void = { _ in },
        onToast: @escaping (String) -> Void = { _ in }
    ) {
        self.agents = agents
        self.controlsEnabled = controlsEnabled
        self.onCommand = onCommand
        self.onMessage = onMessage
        self.onOpen = onOpen
        self.onToast = onToast
    }

    private var subs: [AgentInfo] {
        agents.enumerated()
            .filter { $0.element.kind != "main" }
            .sorted { lhs, rhs in
                let l = (statusOrder[lhs.element.status] ?? 9, lhs.offset)
                let r = (statusOrder[rhs.element.status] ?? 9, rhs.offset)
                return l < r
            }
            .map(\.element)
    }

    private var running: Int { subs.filter { $0.status == "running" }.count }

    /// The running subagent with the freshest output, for the "Latest from" box.
    private var latest: (AgentInfo, [String])? {
        for agent in subs where agent.status == "running" {
            let lines = (agent.progress?.recentOutput ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !lines.isEmpty { return (agent, Array(lines.suffix(3))) }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MiniSheetHeader(
                    title: "Subagents",
                    size: 26,
                    subtitle: subs.isEmpty ? "None yet" : "\(running) running \u{00B7} tap to open, swipe for actions",
                    onDone: { dismiss() }
                )
                .padding(.horizontal, -4)
                if subs.isEmpty {
                    Text("Subagents the agent starts show up here.")
                        .font(Mini.font(14))
                        .foregroundStyle(Mini.ink(0.5))
                        .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(subs.enumerated()), id: \.element.id) { index, agent in
                            if index > 0 {
                                Rectangle().fill(Mini.separator).frame(height: 1)
                            }
                            SubagentRow(
                                agent: agent,
                                revealed: swiped == agent.id,
                                controlsEnabled: controlsEnabled,
                                onOpen: {
                                    if swiped != nil {
                                        withAnimation(.smooth) { swiped = nil }
                                    } else {
                                        onOpen(agent)
                                    }
                                },
                                onReveal: { reveal in
                                    withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28)) {
                                        swiped = reveal ? agent.id : (swiped == agent.id ? nil : swiped)
                                    }
                                },
                                onMessage: {
                                    swiped = nil
                                    onMessage(agent)
                                    dismiss()
                                },
                                onKill: {
                                    onCommand(agent.id, .kill, nil)
                                    onToast("Killed \(agent.displayName)")
                                    withAnimation(.smooth) { swiped = nil }
                                },
                                onRevive: {
                                    onCommand(agent.id, .revive, nil)
                                    onToast("Revived \(agent.displayName)")
                                    withAnimation(.smooth) { swiped = nil }
                                }
                            )
                        }
                    }
                    .background(rowFill, in: .rect(cornerRadius: 22, style: .continuous))
                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    .padding(.horizontal, 16)
                }
                if let latest {
                    Text("Latest from \(latest.0.displayName)")
                        .font(Mini.font(12.5))
                        .foregroundStyle(Mini.ink(0.5))
                        .padding(.horizontal, 22)
                        .padding(.top, 6)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(latest.1.enumerated()), id: \.offset) { _, line in
                            Text(cleanTerminalText(line))
                                .font(Mini.mono(11.5))
                                .foregroundStyle(Mini.ink(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Mini.codeFill, in: .rect(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Mini.ink(0.08), lineWidth: 1)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(.smooth, value: agents)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var rowFill: Color { Color(light: 0xFFFFFF, dark: 0x232326) }
}

private struct SubagentRow: View {
    let agent: AgentInfo
    let revealed: Bool
    let controlsEnabled: Bool
    let onOpen: () -> Void
    let onReveal: (Bool) -> Void
    let onMessage: () -> Void
    let onKill: () -> Void
    let onRevive: () -> Void

    @GestureState private var drag: CGFloat = 0

    private var killed: Bool { agent.status == "aborted" }
    private var canKill: Bool { agent.status == "running" || agent.status == "idle" }
    private var canRevive: Bool { agent.status == "parked" || agent.status == "aborted" }

    private var dotColor: Color {
        switch agent.status {
        case "running": return Mini.live
        case "aborted": return Mini.diffDel
        default: return Mini.ink(0.4)
        }
    }

    private var trailing: String {
        switch agent.status {
        case "running":
            if let ms = agent.progress?.durationMs, ms > 0 { return clock(ms) }
            return "running"
        case "aborted": return "killed"
        default: return agent.status
        }
    }

    var body: some View {
        let base: CGFloat = revealed ? -revealWidth : 0
        let offset = min(0, max(-revealWidth - 20, base + drag))
        ZStack(alignment: .trailing) {
            HStack(spacing: 0) {
                Button(action: onMessage) {
                    Text("Message")
                        .font(Mini.font(14, .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 80)
                        .frame(maxHeight: .infinity)
                        .background(Color(light: 0xD9D9DE, dark: 0x3A3A3F))
                }
                .buttonStyle(.plain)
                if canKill || canRevive {
                    Button(action: canKill ? onKill : onRevive) {
                        Text(canKill ? "Kill" : "Revive")
                            .font(Mini.font(14, .bold))
                            .foregroundStyle(Mini.onSolid)
                            .frame(width: 70)
                            .frame(maxHeight: .infinity)
                            .background(Mini.solid)
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 70)
                }
            }
            .disabled(!controlsEnabled)
            .opacity(offset < -4 ? 1 : 0)

            content
                .background(Color(light: 0xFFFFFF, dark: 0x232326))
                .offset(x: offset)
                .onTapGesture(perform: onOpen)
                .gesture(
                    DragGesture(minimumDistance: 14)
                        .updating($drag) { value, state, _ in
                            if abs(value.translation.width) > abs(value.translation.height) {
                                state = value.translation.width
                            }
                        }
                        .onEnded { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            let end = base + value.predictedEndTranslation.width
                            onReveal(end < -revealWidth / 2)
                        }
                )
        }
        .clipped()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open") { onOpen() }
        .accessibilityAction(named: "Message") { onMessage() }
        .accessibilityAction(named: canKill ? "Kill" : "Revive") { canKill ? onKill() : onRevive() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                if agent.status == "running" {
                    PulseDot(color: dotColor, size: 8)
                } else if agent.status == "idle" || agent.status == "parked" {
                    Circle().strokeBorder(dotColor, lineWidth: 1.5).frame(width: 8, height: 8)
                } else {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                }
                Text(agent.displayName)
                    .font(Mini.font(15.5, .semibold))
                    .foregroundStyle(killed ? Mini.ink(0.45) : Color.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(trailing)
                    .font(Mini.mono(12))
                    .monospacedDigit()
                    .foregroundStyle(Mini.ink(0.55))
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Mini.ink(0.3))
            }
            VStack(alignment: .leading, spacing: 3) {
                if let task = agent.progress?.task, !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(task)
                        .font(Mini.font(13.5))
                        .foregroundStyle(Mini.ink(0.62))
                        .lineLimit(2)
                }
                if let last = lastLine {
                    Text(last)
                        .font(Mini.mono(11))
                        .foregroundStyle(Mini.ink(0.4))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.leading, 18)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var lastLine: String? {
        if let line = agent.progress?.recentOutput.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return cleanTerminalText(line)
        }
        if let tool = agent.progress?.currentTool, agent.status == "running" {
            return [tool, agent.progress?.lastIntent].compactMap { $0 }.joined(separator: " ")
        }
        return agent.progress?.lastIntent
    }

    private func clock(_ ms: Int64) -> String {
        let total = Int(ms / 1000)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

#Preview("Agents sheet") {
    OmsTheme {
        Color.clear
            .sheet(isPresented: .constant(true)) {
                AgentsSheet(agents: demoUiState().agents, controlsEnabled: true, onCommand: { _, _, _ in })
            }
    }
}
