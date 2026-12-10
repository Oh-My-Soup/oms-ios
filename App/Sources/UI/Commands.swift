import OmsProtocol
import SwiftUI

/*
 * Port of Commands.kt: slash completion, the command palette, command run results and the
 * model & thinking sheet.
 */

// MARK: - Slash completion

/// A completion row: tapping it replaces the draft with `insert`.
struct SlashSuggestion: Hashable {
    let insert: String
    let label: String
    let hint: String?
    let description: String?
}

private let maxSuggestions = 8

/// Completions for a draft that starts with `/`: command names (and aliases) while the first word
/// is typed, then that command's subcommands. Empty when nothing matches or the draft is not a command.
func slashSuggestions(draft: String, commands: [CommandInfo]) -> [SlashSuggestion] {
    guard draft.hasPrefix("/") else { return [] }
    let body = String(draft.dropFirst())
    guard let space = body.firstIndex(of: " ") else {
        let prefix = body.lowercased()
        let matches = commands.filter { command in
            command.name.lowercased().hasPrefix(prefix) || command.aliases.contains { $0.lowercased().hasPrefix(prefix) }
        }
        // An exact, argument-free command needs no completion: the user can just send it.
        if matches.count == 1 && matches[0].name == body && !matches[0].takesArgs { return [] }
        let ranked = matches.enumerated().sorted { lhs, rhs in
            let l = lhs.element.name.lowercased().hasPrefix(prefix) ? 0 : 1
            let r = rhs.element.name.lowercased().hasPrefix(prefix) ? 0 : 1
            return l != r ? l < r : lhs.offset < rhs.offset
        }.map(\.element)
        return ranked.prefix(maxSuggestions).map {
            SlashSuggestion(insert: "/\($0.name)\($0.takesArgs ? " " : "")", label: "/\($0.name)", hint: $0.hint, description: $0.description)
        }
    }
    let name = String(body[..<space])
    guard let command = commands.first(where: { $0.name == name || $0.aliases.contains(name) }) else { return [] }
    let rest = String(body[body.index(after: space)...])
    if rest.contains(" ") { return [] }
    let subs = command.subcommands.filter { $0.name.lowercased().hasPrefix(rest.lowercased()) }
    if subs.count == 1 && subs[0].name == rest { return [] }
    return subs.prefix(maxSuggestions).map { sub in
        SlashSuggestion(insert: "/\(command.name) \(sub.name) ", label: sub.name, hint: sub.usage, description: sub.description)
    }
}

/// Rows for the host's argument completions of `draft`: each replaces everything after the command name and its space.
func argumentSuggestions(draft: String, items: [CompletionItem]) -> [SlashSuggestion] {
    let head: String = draft.firstIndex(of: " ").map { String(draft[...$0]) } ?? ""
    // The draft already is the only completion: nothing left to offer.
    if items.count == 1 && head + items[0].value == draft { return [] }
    // Rows are keyed by what they insert, so two completions with the same value show once.
    var seen = Set<String>()
    var out: [SlashSuggestion] = []
    for item in items {
        let suggestion = SlashSuggestion(insert: head + item.value, label: item.label, hint: nil, description: item.description)
        if seen.insert(suggestion.insert).inserted { out.append(suggestion) }
        if out.count == maxSuggestions { break }
    }
    return out
}

/// The completion list shown above the composer's text field (floats over the transcript).
struct SlashSuggestionList: View {
    let suggestions: [SlashSuggestion]
    let onPick: (SlashSuggestion) -> Void

    @State private var contentHeight: CGFloat = 0

    init(suggestions: [SlashSuggestion], onPick: @escaping (SlashSuggestion) -> Void) {
        self.suggestions = suggestions
        self.onPick = onPick
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions, id: \.insert) { suggestion in
                    Button { onPick(suggestion) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(suggestion.label)
                                    .font(Oms.mono.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                if let hint = suggestion.hint, !isBlank(hint) {
                                    Text(hint)
                                        .font(Oms.monoSmall)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let description = suggestion.description, !isBlank(description) {
                                Text(description)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: min(contentHeight, 260))
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

/// Shown under a `/` draft when the host cannot run commands from guests.
struct CommandsUnsupportedHint: View {
    init() {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Color.accentColor)
            Text(
                "This oms can't run commands from the phone, so this is sent to the model as a message. " +
                    "Update oms on the computer to use commands."
            )
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

private func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

// MARK: - Command palette

/// Sheet content: the host's commands with search. The caller closes the sheet in `onPick`.
struct CommandPaletteSheet: View {
    let commands: [CommandInfo]?
    let onPick: (CommandInfo) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    init(commands: [CommandInfo]?, onPick: @escaping (CommandInfo) -> Void) {
        self.commands = commands
        self.onPick = onPick
    }

    private var filtered: [CommandInfo] {
        var q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.hasPrefix("/") { q.removeFirst() }
        q = q.lowercased()
        return (commands ?? []).filter { command in
            q.isEmpty || command.name.lowercased().contains(q) || command.aliases.contains { $0.lowercased().contains(q) } ||
                (command.description?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if commands == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(filtered) { command in
                            Button { onPick(command) } label: {
                                CommandRow(command: command)
                            }
                            .buttonStyle(.plain)
                        }
                        if filtered.isEmpty {
                            Text("No command matches \"\(query)\".")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .searchable(
                        text: $query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search commands"
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            }
            .navigationTitle("Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}

private struct CommandRow: View {
    let command: CommandInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("/\(command.name)")
                    .font(Oms.mono.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                if let hint = command.hint {
                    Text(hint)
                        .font(Oms.monoSmall)
                        .foregroundStyle(.secondary)
                }
                if command.source != "builtin" { SourceTag(text: command.source) }
            }
            if let description = command.description, !isBlank(description) {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .contentShape(.rect)
    }
}

private struct SourceTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(Oms.onTertiaryContainer)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Oms.tertiaryContainer, in: .capsule)
    }
}

// MARK: - Command results

/// How long a successful run without output stays visible.
private let quietRunDelay: Duration = .milliseconds(2_500)

/// The latest command/model/thinking request and the host's answer, above the composer.
struct CommandRunCard: View {
    let run: CommandRun
    let onDismiss: () -> Void
    let onCancel: () -> Void

    @State private var expanded = false
    @State private var bodyHeight: CGFloat = 0

    init(run: CommandRun, onDismiss: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.run = run
        self.onDismiss = onDismiss
        self.onCancel = onCancel
    }

    private var quiet: Bool { run.status == .done && run.output == nil && run.error == nil }

    private struct QuietKey: Equatable {
        let id: Int64
        let quiet: Bool
    }

    var body: some View {
        let failed = run.status == .failed
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                switch run.status {
                case .running:
                    ProgressView().controlSize(.small)
                case .done:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Oms.Status.live)
                        .symbolEffect(.bounce, value: run.status)
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
                Text(run.label)
                    .font(Oms.mono.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if run.status != .running {
                    Button("Dismiss", systemImage: "xmark", action: onDismiss)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .frame(width: 36, height: 36)
                } else {
                    // Stops a command still producing output (a streaming /btw answer); others finish anyway.
                    Button("Stop", systemImage: "stop.fill", action: onCancel)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .frame(width: 36, height: 36)
                }
            }
            let text = [run.error, run.output].compactMap { $0 }.joined(separator: "\n\n")
            if !isBlank(text) {
                // A one-line message wraps; a multi-line report keeps its columns and scrolls sideways.
                let report = text.contains("\n")
                ScrollView(report ? [.vertical, .horizontal] : .vertical) {
                    Text(text)
                        .font(Oms.monoSmall)
                        .foregroundStyle(failed ? Color.red : Color.primary)
                        .fixedSize(horizontal: report, vertical: true)
                        .frame(maxWidth: report ? nil : CGFloat.infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize, axes: [.vertical, .horizontal])
                .frame(maxHeight: min(bodyHeight, expanded ? 360 : 120))
                .padding(.trailing, 8)
                .contentShape(.rect)
                .onTapGesture { withAnimation(.smooth) { expanded.toggle() } }
            } else if run.status == .running {
                Text("Running on the computer\u{2026}")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .glassEffect(failed ? Glass.regular.tint(Color.red.opacity(0.25)) : Glass.regular, in: .rect(cornerRadius: 20))
        .onChange(of: run.id) { expanded = false }
        .task(id: QuietKey(id: run.id, quiet: quiet)) {
            guard quiet else { return }
            try? await Task.sleep(for: quietRunDelay)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }
}

// MARK: - Model & thinking

/// Pause after the last keystroke before sending a model search to the host.
private let modelSearchDebounce: Duration = .milliseconds(200)

/// Sheet content: the host's models (roles, enabled, per provider) and the thinking level.
/// Without the picker (`supported` false), the host may still take `/switch` and `/effort` typed as commands.
struct ModelSheet: View {
    let supported: Bool
    let commandsAvailable: Bool
    let catalog: ModelCatalog?
    let loading: Bool
    let currentModelName: String?
    let currentThinking: String?
    let onLoad: () -> Void
    let onPickModel: (ModelInfo) -> Void
    let onPickThinking: (String) -> Void
    /// Sends the search to the host for a `ModelCatalog.searchOnHost` catalog.
    let onSearch: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    init(
        supported: Bool,
        commandsAvailable: Bool,
        catalog: ModelCatalog?,
        loading: Bool,
        currentModelName: String?,
        currentThinking: String?,
        onLoad: @escaping () -> Void,
        onPickModel: @escaping (ModelInfo) -> Void,
        onPickThinking: @escaping (String) -> Void,
        onSearch: @escaping (String) -> Void
    ) {
        self.supported = supported
        self.commandsAvailable = commandsAvailable
        self.catalog = catalog
        self.loading = loading
        self.currentModelName = currentModelName
        self.currentThinking = currentThinking
        self.onLoad = onLoad
        self.onPickModel = onPickModel
        self.onPickThinking = onPickThinking
        self.onSearch = onSearch
    }

    private struct SearchKey: Equatable {
        let query: String
        let searchOnHost: Bool
    }

    private var subtitle: String {
        guard let currentModelName else { return "" }
        return "Now: \(currentModelName)" + (currentThinking.map { " \u{00B7} thinking \($0)" } ?? "")
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Model & thinking")
                .navigationSubtitle(subtitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
        }
        .presentationDetents([.large])
        .task { if supported { onLoad() } }
        .task(id: SearchKey(query: query, searchOnHost: catalog?.searchOnHost == true)) {
            guard catalog?.searchOnHost == true else { return }
            try? await Task.sleep(for: modelSearchDebounce)
            guard !Task.isCancelled else { return }
            onSearch(query)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !supported {
            ScrollView {
                Text(
                    commandsAvailable
                        ? "This oms doesn't let the phone switch models or thinking. Update oms on the computer to use this."
                        : "This oms can't switch models from the phone. Update oms on the computer to use this."
                )
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        } else if let catalog {
            ModelList(
                catalog: catalog,
                query: $query,
                currentThinking: currentThinking,
                onPickModel: onPickModel,
                onPickThinking: onPickThinking
            )
        } else {
            Group {
                if loading {
                    ProgressView()
                } else {
                    Button("Load models", action: onLoad)
                        .buttonStyle(.glass)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ProviderGroup: Identifiable {
    let provider: String
    let models: [ModelInfo]
    var id: String { provider }
}

private struct ModelList: View {
    let catalog: ModelCatalog
    @Binding var query: String
    let currentThinking: String?
    let onPickModel: (ModelInfo) -> Void
    let onPickThinking: (String) -> Void

    var body: some View {
        let thinking = catalog.thinkingLevel ?? currentThinking
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A host-searched catalog already holds the host's matches for the query, best first.
        let matches = catalog.searchOnHost
            ? catalog.models
            : catalog.models.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.key.lowercased().contains(q) }
        let byKey = Dictionary(catalog.models.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let roles = catalog.roles.filter { role in
            q.isEmpty || role.role.contains(q) || role.key.lowercased().contains(q) ||
                (byKey[role.key]?.name.lowercased().contains(q) ?? false)
        }
        let scoped = catalog.searchOnHost ? [] : matches.filter(\.scoped)
        let byProvider: [ProviderGroup] = catalog.searchOnHost
            ? []
            : Dictionary(grouping: matches, by: \.provider)
                .sorted { $0.key < $1.key }
                .map { ProviderGroup(provider: $0.key, models: $0.value) }

        List {
            if !catalog.thinkingLevels.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(catalog.thinkingLevels, id: \.self) { level in
                                    ThinkingChip(level: level, selected: level == thinking) {
                                        if level != thinking { onPickThinking(level) }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                } header: {
                    Label("Thinking", systemImage: "brain")
                }
            }
            if !roles.isEmpty {
                Section("Roles") {
                    ForEach(roles, id: \.role) { role in
                        let model = byKey[role.key] ?? ModelInfo(provider: role.provider, id: role.id, name: role.id, reasoning: false)
                        modelButton(model, role: role.role)
                    }
                }
            }
            if catalog.searchOnHost && !matches.isEmpty {
                Section(q.isEmpty ? "Models" : "Matches") {
                    ForEach(matches, id: \.key) { model in modelButton(model) }
                }
            }
            if !scoped.isEmpty {
                Section("Enabled models") {
                    ForEach(scoped, id: \.key) { model in modelButton(model) }
                }
            }
            ForEach(byProvider) { group in
                Section(group.provider) {
                    ForEach(group.models, id: \.key) { model in modelButton(model) }
                }
            }
            if matches.isEmpty && roles.isEmpty {
                Text(catalog.models.isEmpty ? "The computer reported no available models." : "No model matches \"\(query)\".")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private func modelButton(_ model: ModelInfo, role: String? = nil) -> some View {
        Button { onPickModel(model) } label: {
            ModelRow(model: model, current: model.key == catalog.currentKey, role: role)
        }
        .buttonStyle(.plain)
    }
}

private struct ThinkingChip: View {
    let level: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        if selected {
            Button(level, action: action)
                .buttonStyle(.glassProminent)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(level, action: action)
                .buttonStyle(.glass)
        }
    }
}

private struct ModelRow: View {
    let model: ModelInfo
    let current: Bool
    let role: String?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let role { SourceTag(text: role) }
                    Text(model.name)
                        .fontWeight(current ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if model.scoped && role == nil {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Oms.tertiary)
                            .accessibilityLabel("Enabled")
                    }
                }
                let facts = [
                    model.key,
                    model.contextWindow.map { "\(formatTokens($0)) ctx" },
                    model.reasoning ? "thinking" : nil,
                ].compactMap { $0 }.joined(separator: " \u{00B7} ")
                Text(facts)
                    .font(Oms.monoSmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if current {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Current model")
            }
        }
        .contentShape(.rect)
    }
}

// MARK: - Previews

private let previewCommands: [CommandInfo] = [
    CommandInfo(name: "compact", description: "Summarize the conversation to free context", hint: "[instructions]"),
    CommandInfo(name: "effort", aliases: ["thinking"], description: "Set the thinking level", hint: "[level]",
                subcommands: [SubcommandInfo(name: "low"), SubcommandInfo(name: "high")]),
    CommandInfo(name: "review", description: "Review the working tree", source: "skill"),
]

private let previewCatalog = ModelCatalog(
    models: [
        ModelInfo(provider: "anthropic", id: "claude-opus-4-5", name: "Claude Opus 4.5", reasoning: true, contextWindow: 200_000, scoped: true),
        ModelInfo(provider: "anthropic", id: "claude-haiku-4-5", name: "Claude Haiku 4.5", reasoning: true, contextWindow: 200_000),
        ModelInfo(provider: "openai", id: "gpt-5", name: "GPT-5", reasoning: true, contextWindow: 400_000, scoped: true),
    ],
    roles: [RoleModel(role: "default", provider: "anthropic", id: "claude-opus-4-5"), RoleModel(role: "smol", provider: "anthropic", id: "claude-haiku-4-5")],
    currentKey: "anthropic/claude-opus-4-5",
    thinkingLevel: "high",
    thinkingLevels: ["off", "low", "medium", "high", "xhigh"]
)

#Preview("Slash suggestions") {
    OmsTheme {
        VStack(spacing: 12) {
            Spacer()
            SlashSuggestionList(suggestions: slashSuggestions(draft: "/", commands: previewCommands), onPick: { _ in })
            CommandsUnsupportedHint()
            CommandRunCard(
                run: CommandRun(id: 1, label: "/compact", status: .running, output: nil),
                onDismiss: {}, onCancel: {}
            )
            CommandRunCard(
                run: CommandRun(id: 2, label: "/review", status: .failed, error: "Unknown command: /review"),
                onDismiss: {}, onCancel: {}
            )
        }
        .padding()
    }
}

#Preview("Command palette") {
    Color.clear.sheet(isPresented: .constant(true)) {
        CommandPaletteSheet(commands: previewCommands, onPick: { _ in })
    }
}

#Preview("Model sheet") {
    Color.clear.sheet(isPresented: .constant(true)) {
        ModelSheet(
            supported: true, commandsAvailable: true, catalog: previewCatalog, loading: false,
            currentModelName: "Claude Opus 4.5", currentThinking: "high",
            onLoad: {}, onPickModel: { _ in }, onPickThinking: { _ in }, onSearch: { _ in }
        )
    }
}
