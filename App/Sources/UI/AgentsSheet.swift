import OmsProtocol
import SwiftUI

/*
 * Port of AgentsSheet.kt: the main agent and its subagents, with progress, recent output and
 * chat / kill / revive controls. Content of a `.sheet`.
 */

private let statusOrder: [String: Int] = ["running": 0, "idle": 1, "parked": 2, "aborted": 3]

func agentStatusColor(_ status: String) -> Color {
    switch status {
    case "running": return Oms.Status.live
    case "idle": return Oms.accent
    case "aborted": return Color(.systemRed)
    default: return Oms.Status.parked
    }
}

struct AgentsSheet: View {
    let agents: [AgentInfo]
    let controlsEnabled: Bool
    let onCommand: (_ agentId: String, AgentCommand, _ text: String?) -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        agents: [AgentInfo],
        controlsEnabled: Bool,
        onCommand: @escaping (_ agentId: String, AgentCommand, _ text: String?) -> Void
    ) {
        self.agents = agents
        self.controlsEnabled = controlsEnabled
        self.onCommand = onCommand
    }

    private var sorted: [AgentInfo] {
        agents.enumerated().sorted { lhs, rhs in
            let l = (lhs.element.kind == "main" ? 0 : 1, statusOrder[lhs.element.status] ?? 9, lhs.offset)
            let r = (rhs.element.kind == "main" ? 0 : 1, statusOrder[rhs.element.status] ?? 9, rhs.offset)
            return l < r
        }.map(\.element)
    }

    private var running: Int { agents.filter { $0.status == "running" }.count }

    var body: some View {
        NavigationStack {
            List {
                if agents.isEmpty {
                    Text("No agents reported yet.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                }
                ForEach(sorted) { agent in
                    Section {
                        AgentCard(agent: agent, controlsEnabled: controlsEnabled, onCommand: onCommand)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(12)
            .navigationTitle("Agents")
            .navigationSubtitle("\(running) running \u{00B7} \(agents.count) total")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .animation(.smooth, value: agents)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct AgentCard: View {
    let agent: AgentInfo
    let controlsEnabled: Bool
    let onCommand: (_ agentId: String, AgentCommand, _ text: String?) -> Void

    var body: some View {
        let statusColor = agentStatusColor(agent.status)
        let progress = agent.progress
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(statusColor)
                    .symbolEffect(.pulse, isActive: agent.status == "running")
                    .accessibilityLabel("Status \(agent.status)")
                Text(agent.displayName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KindChip(kind: agent.kind)
                Text(agent.status)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(statusColor)
                    .contentTransition(.interpolate)
            }
            if let task = progress?.task, !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(task)
                    .font(.subheadline)
                    .lineLimit(3)
            }
            activityLine(progress)
            if let stats = statsText(progress) {
                Text(stats)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            let recent = Array((progress?.recentOutput ?? []).suffix(2))
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(recent.enumerated()), id: \.offset) { _, line in
                        Text(cleanTerminalText(line))
                            .font(Oms.monoSmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            }
            if agent.kind == "sub" {
                AgentChatField(enabled: controlsEnabled) { text in
                    onCommand(agent.id, .chat, text)
                }
                .id(agent.id)
                controlButtons
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func activityLine(_ progress: AgentProgressInfo?) -> some View {
        let currentTool = progress?.currentTool
        let lastIntent = progress?.lastIntent
        if agent.status == "running", let currentTool, !currentTool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: 6) {
                Image(systemName: toolIcon(currentTool))
                    .font(.caption)
                    .symbolEffect(.pulse)
                Text(currentTool)
                    .font(Oms.monoSmall)
                    .lineLimit(1)
                if let lastIntent, !lastIntent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(lastIntent)
                        .font(.footnote)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .foregroundStyle(.secondary)
        } else if let lastIntent, !lastIntent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(lastIntent)
                .font(.footnote)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func statsText(_ progress: AgentProgressInfo?) -> String? {
        if let progress {
            return [
                pluralize(progress.toolCount, "tool"),
                "\(formatTokens(progress.tokens)) tokens",
                formatCost(progress.cost),
                formatDuration(progress.durationMs),
            ].joined(separator: " \u{00B7} ")
        }
        return agent.lastActivityMs.map { "active \(relativeTime($0))" }
    }

    @ViewBuilder
    private var controlButtons: some View {
        let canKill = agent.status == "running" || agent.status == "idle"
        let canRevive = agent.status == "parked" || agent.status == "aborted"
        if canKill || canRevive {
            HStack(spacing: 8) {
                Spacer()
                if canKill {
                    Button(role: .destructive) {
                        onCommand(agent.id, .kill, nil)
                    } label: {
                        Label("Kill", systemImage: "xmark")
                    }
                    .buttonStyle(.glass)
                    .tint(.red)
                }
                if canRevive {
                    Button {
                        onCommand(agent.id, .revive, nil)
                    } label: {
                        Label("Revive", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.glass)
                }
            }
            .disabled(!controlsEnabled)
        }
    }
}

private struct KindChip: View {
    let kind: String

    var body: some View {
        let main = kind == "main"
        Label(kind, systemImage: "cpu")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.medium))
            .foregroundStyle(main ? Oms.accent : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(main ? AnyShapeStyle(Oms.accent.opacity(0.15)) : AnyShapeStyle(.fill.tertiary), in: .capsule)
    }
}

private struct AgentChatField: View {
    let enabled: Bool
    let onSend: (String) -> Void

    @State private var text = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField("Message this agent", text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.send)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(!enabled || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send to agent")
        }
        .disabled(!enabled)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(.fill.tertiary, in: .capsule)
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSend(trimmed)
        text = ""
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
