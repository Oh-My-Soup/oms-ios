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
                                    .font(Mini.mono(14, .semibold))
                                    .foregroundStyle(.primary)
                                if let hint = suggestion.hint, !isBlank(hint) {
                                    Text(hint)
                                        .font(Mini.mono(12))
                                        .foregroundStyle(Mini.ink(0.5))
                                }
                            }
                            if let description = suggestion.description, !isBlank(description) {
                                Text(description)
                                    .font(Mini.font(13))
                                    .foregroundStyle(Mini.ink(0.55))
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
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
    }
}

/// Shown under a `/` draft when the host cannot run commands from guests.
struct CommandsUnsupportedHint: View {
    init() {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Mini.ink(0.6))
            Text(
                "This oms can't run commands from the phone, so this is sent to the model as a message. " +
                    "Update oms on the computer to use commands."
            )
            .font(Mini.font(13))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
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
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MiniSheetHeader(title: "Commands", onDone: { dismiss() })
                    .padding(.horizontal, -4)
                MiniSearchField(prompt: "Search commands", text: $query)
                    .padding(.horizontal, 16)
                if commands == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if filtered.isEmpty {
                    Text("No command matches \u{201C}\(query)\u{201D}.")
                        .font(Mini.font(14))
                        .foregroundStyle(Mini.ink(0.5))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                } else {
                    MiniGroup {
                        ForEach(filtered) { command in
                            Button { onPick(command) } label: {
                                CommandRow(command: command)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct CommandRow: View {
    let command: CommandInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("/\(command.name)")
                    .font(Mini.mono(14, .semibold))
                    .foregroundStyle(.primary)
                if let hint = command.hint {
                    Text(hint)
                        .font(Mini.mono(12))
                        .foregroundStyle(Mini.ink(0.45))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if command.source != "builtin" { SourceTag(text: command.source) }
            }
            if let description = command.description, !isBlank(description) {
                Text(description)
                    .font(Mini.font(13))
                    .foregroundStyle(Mini.ink(0.55))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(.rect)
    }
}

/// Mono tag: a command's source, or a model role (`smol`, `default`, `slow`).
private struct SourceTag: View {
    let text: String
    var inverted = false

    var body: some View {
        Text(text)
            .font(Mini.mono(10, .semibold))
            .foregroundStyle(inverted ? Mini.onSolid : Mini.ink(0.75))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(inverted ? AnyShapeStyle(Mini.solid) : AnyShapeStyle(Mini.ink(0.12)), in: .rect(cornerRadius: 6))
    }
}

/// Search field of the sheets (height 40, radius 14).
struct MiniSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Mini.ink(0.45))
            TextField(prompt, text: $text)
                .font(Mini.font(15))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Mini.ink(0.35))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Mini.ink(0.08), in: .rect(cornerRadius: 14, style: .continuous))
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
                        .foregroundStyle(Mini.live)
                        .symbolEffect(.bounce, value: run.status)
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Mini.diffDel)
                }
                Text(run.label)
                    .font(Mini.mono(13.5, .semibold))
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
                        .font(Mini.mono(12))
                        .foregroundStyle(failed ? Mini.diffDel : Mini.ink(0.85))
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
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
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

/// Sheet content: thinking level, then the host's models (roles, enabled, the rest per provider).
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MiniSheetHeader(title: "Model", onDone: { dismiss() })
                    .padding(.horizontal, -4)
                content
                    .padding(.horizontal, 16)
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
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
            Text(
                commandsAvailable
                    ? "This oms doesn't let the phone switch models or thinking. Update oms on the computer to use this."
                    : "This oms can't switch models from the phone. Update oms on the computer to use this."
            )
            .font(Mini.font(14.5))
            .foregroundStyle(Mini.ink(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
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
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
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
        let rest = catalog.searchOnHost ? [] : matches.filter { !$0.scoped }
        let byProvider: [ProviderGroup] = Dictionary(grouping: rest, by: \.provider)
            .sorted { $0.key < $1.key }
            .map { ProviderGroup(provider: $0.key, models: $0.value) }

        VStack(alignment: .leading, spacing: 10) {
            if !catalog.thinkingLevels.isEmpty {
                MiniSectionLabel("Thinking")
                ThinkingSegments(levels: catalog.thinkingLevels, selected: thinking) { level in
                    if level != thinking { onPickThinking(level) }
                }
                .padding(.bottom, 4)
            }
            MiniSearchField(prompt: "Search", text: $query)
                .padding(.bottom, 4)
            if !roles.isEmpty {
                MiniSectionLabel("Roles")
                MiniGroup {
                    ForEach(roles, id: \.role) { role in
                        let model = byKey[role.key] ?? ModelInfo(provider: role.provider, id: role.id, name: role.id, reasoning: false)
                        modelButton(model, role: role.role)
                    }
                }
            }
            if catalog.searchOnHost && !matches.isEmpty {
                MiniSectionLabel(q.isEmpty ? "Models" : "Matches")
                MiniGroup {
                    ForEach(matches, id: \.key) { model in modelButton(model) }
                }
            }
            if !scoped.isEmpty {
                MiniSectionLabel("Enabled")
                MiniGroup {
                    ForEach(scoped, id: \.key) { model in modelButton(model) }
                }
            }
            ForEach(byProvider) { group in
                MiniSectionLabel(group.provider)
                MiniGroup {
                    ForEach(group.models, id: \.key) { model in modelButton(model) }
                }
            }
            if matches.isEmpty && roles.isEmpty {
                Text(catalog.models.isEmpty ? "The computer reported no available models." : "No models match")
                    .font(Mini.font(14))
                    .foregroundStyle(Mini.ink(0.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
            }
        }
    }

    private func modelButton(_ model: ModelInfo, role: String? = nil) -> some View {
        Button { onPickModel(model) } label: {
            ModelRow(model: model, current: model.key == catalog.currentKey, role: role)
        }
        .buttonStyle(.plain)
    }
}

/// The thinking segmented control: track r17 (black 30%), segments h34 r14, selected solid.
private struct ThinkingSegments: View {
    let levels: [String]
    let selected: String?
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(levels, id: \.self) { level in
                let isOn = level == selected
                Button { onPick(level) } label: {
                    Text(label(level))
                        .font(Mini.font(13.5, isOn ? .bold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isOn ? Mini.onSolid : Mini.ink(0.7))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Mini.solid)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityLabel("Thinking \(level)")
            }
        }
        .padding(3)
        .background(Color(light: 0x000000, lightAlpha: 0.06, dark: 0x000000, darkAlpha: 0.3), in: .rect(cornerRadius: 17, style: .continuous))
        .animation(.snappy(duration: 0.2), value: selected)
    }

    private func label(_ level: String) -> String {
        levels.count > 5 && level == "medium" ? "med" : level
    }
}

private struct ModelRow: View {
    let model: ModelInfo
    let current: Bool
    let role: String?

    var body: some View {
        HStack(spacing: 10) {
            if let role {
                SourceTag(text: role, inverted: current)
                Text(model.name)
                    .font(Mini.font(15, current ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                        .font(Mini.font(15, current ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    let facts = [
                        model.key,
                        model.contextWindow.map { "\(formatTokens($0)) ctx" },
                    ].compactMap { $0 }.joined(separator: " \u{00B7} ")
                    Text(facts)
                        .font(Mini.mono(10.5))
                        .foregroundStyle(Mini.ink(0.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if current {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Current model")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, role == nil ? 10 : 13)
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
