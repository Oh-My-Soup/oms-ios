import Foundation

/*
 * UI-facing contract between the protocol module and the iOS app.
 *
 * The protocol module reduces collab v5 frames (see docs/collab-v5-spec.md in oms-android) into
 * `SessionUiState`. The app only renders this state and calls `RemoteActions`; it never sees wire
 * frames. Treat every type here as a stable contract: add fields only with defaults.
 *
 * Times are epoch milliseconds (`Int64`), as on the wire.
 */

/// Connection lifecycle of one collab room.
public enum Phase: String, Sendable, Hashable {
    /// Socket opening or waiting for `welcome` / snapshot.
    case connecting
    /// Welcome and snapshot received; frames are live. Mutating actions are allowed (unless read-only).
    case live
    /// Socket dropped (or relay said room-closed); retrying with backoff.
    case reconnecting
    /// Host ended the room (`bye`) or the user disconnected. Terminal: needs a new link.
    case ended
    /// Fatal error (bad link, decrypt failure, protocol mismatch, stream desync). Terminal.
    case failed

    public var isTerminal: Bool { self == .ended || self == .failed }
}

public struct ConnectionStatus: Sendable, Hashable {
    public var phase: Phase
    /// Reconnect attempt number while `.reconnecting`, else 0.
    public var attempt: Int
    /// Epoch millis of the next retry while `.reconnecting`.
    public var nextRetryAtMs: Int64?
    /// Human-readable reason for `.ended` / `.failed` (e.g. the `bye` reason).
    public var message: String?

    public init(phase: Phase, attempt: Int = 0, nextRetryAtMs: Int64? = nil, message: String? = nil) {
        self.phase = phase
        self.attempt = attempt
        self.nextRetryAtMs = nextRetryAtMs
        self.message = message
    }
}

public struct Participant: Sendable, Hashable {
    public var name: String
    public var role: String
    public var readOnly: Bool

    public init(name: String, role: String, readOnly: Bool) {
        self.name = name
        self.role = role
        self.readOnly = readOnly
    }
}

/// Header/footer facts: from `welcome.header` plus the latest `state` frame.
public struct SessionHeaderInfo: Sendable, Hashable {
    /// `header.title ?? state.sessionName ?? "session"`.
    public var title: String
    public var cwd: String?
    /// `state.model.name`.
    public var modelName: String?
    /// `"<provider>/<id>"` of `state.model`.
    public var modelId: String?
    /// off|minimal|low|medium|high|xhigh|max, or nil.
    public var thinkingLevel: String?
    /// 0...100, or nil when unknown.
    public var contextPercent: Double?
    public var contextTokens: Int64?
    public var contextWindow: Int64?
    /// Authoritative "agent is working" flag.
    public var isStreaming: Bool
    public var isAborting: Bool
    public var queuedCount: Int
    public var participants: [Participant]

    public init(
        title: String,
        cwd: String? = nil,
        modelName: String? = nil,
        modelId: String? = nil,
        thinkingLevel: String? = nil,
        contextPercent: Double? = nil,
        contextTokens: Int64? = nil,
        contextWindow: Int64? = nil,
        isStreaming: Bool = false,
        isAborting: Bool = false,
        queuedCount: Int = 0,
        participants: [Participant] = []
    ) {
        self.title = title
        self.cwd = cwd
        self.modelName = modelName
        self.modelId = modelId
        self.thinkingLevel = thinkingLevel
        self.contextPercent = contextPercent
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.isStreaming = isStreaming
        self.isAborting = isAborting
        self.queuedCount = queuedCount
        self.participants = participants
    }
}

public enum ToolStatus: String, Sendable, Hashable {
    case running, done, error, unknown
}

/// One tool call merged with its live execution events and its result message.
public struct ToolCallView: Sendable, Hashable {
    public var toolCallId: String
    public var name: String
    /// The model-supplied intent (`"i"` key or `intent`), shown as a caption.
    public var intent: String?
    /// One-line summary for the collapsed card: command for bash, path for read/edit/write, pattern for grep, else first arg.
    public var summary: String
    /// Pretty-printed arguments JSON with the `"i"` key removed.
    public var argsJson: String
    public var status: ToolStatus
    /// Joined text content of the result (or of `partialResult` while running), or nil when none yet.
    public var output: String?
    /// Number of image blocks in the result.
    public var imageCount: Int
    /// True when the call is committed but its result is not in the loaded window ("Result not on this page").
    public var resultMissing: Bool

    public init(
        toolCallId: String,
        name: String,
        intent: String? = nil,
        summary: String,
        argsJson: String,
        status: ToolStatus,
        output: String? = nil,
        imageCount: Int = 0,
        resultMissing: Bool = false
    ) {
        self.toolCallId = toolCallId
        self.name = name
        self.intent = intent
        self.summary = summary
        self.argsJson = argsJson
        self.status = status
        self.output = output
        self.imageCount = imageCount
        self.resultMissing = resultMissing
    }
}

public enum AssistantBlock: Sendable, Hashable {
    case text(markdown: String)
    case thinking(text: String, redacted: Bool = false)
    case tool(ToolCallView)
}

public enum MarkerKind: String, Sendable, Hashable {
    case compaction, branchSummary, modelChange, thinkingChange
}

public struct UserItem: Sendable, Hashable {
    public var key: String
    public var text: String
    public var imageCount: Int
    /// nil for the host's own prompts, else the guest display name.
    public var from: String?

    public init(key: String, text: String, imageCount: Int = 0, from: String? = nil) {
        self.key = key
        self.text = text
        self.imageCount = imageCount
        self.from = from
    }
}

public struct AssistantItem: Sendable, Hashable {
    public var key: String
    public var blocks: [AssistantBlock]
    /// True for the live stream ghost (not yet committed).
    public var streaming: Bool
    /// `error` or `aborted` adds an error chip; otherwise nil/ignored.
    public var stopReason: String?
    public var errorMessage: String?

    public init(key: String, blocks: [AssistantBlock], streaming: Bool = false, stopReason: String? = nil, errorMessage: String? = nil) {
        self.key = key
        self.blocks = blocks
        self.streaming = streaming
        self.stopReason = stopReason
        self.errorMessage = errorMessage
    }
}

/// Rows of the transcript, oldest first. `key` (== `id`) is unique and stable across updates.
public enum TranscriptItem: Sendable, Hashable, Identifiable {
    /// A prompt.
    case user(UserItem)
    case assistant(AssistantItem)
    /// A tool card not attached to an assistant message (orphan result or active tool).
    case tool(key: String, call: ToolCallView)
    /// A `custom_message` with `display:true` (other than collab-prompt).
    case custom(key: String, customType: String, text: String)
    /// Divider/marker rows: compaction, branch summary, model change, thinking change.
    case marker(key: String, kind: MarkerKind, text: String)

    public var key: String {
        switch self {
        case .user(let item): return item.key
        case .assistant(let item): return item.key
        case .tool(let key, _): return key
        case .custom(let key, _, _): return key
        case .marker(let key, _, _): return key
        }
    }

    public var id: String { key }
}

public struct RequestOption: Sendable, Hashable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
        self.label = label
        self.description = description
    }
}

public enum RequestKind: String, Sendable, Hashable {
    case select, editor
}

/// A mirrored host dialog (`ui-request`). Answer with `RemoteActions.respond`.
public struct PendingRequest: Sendable, Hashable, Identifiable {
    public static let other = "Other (type your own)"
    public static let chat = "Chat about this"
    public static let next = "Next →"

    public var reqId: Int64
    public var kind: RequestKind
    public var title: String
    public var options: [RequestOption]
    public var initialIndex: Int?
    /// "radio" or "checkbox"; markers only on options with index < `markableCount`.
    public var selectionMarker: String?
    public var checkedIndices: Set<Int>
    public var markableCount: Int
    /// Editor prefill.
    public var prefill: String?

    public init(
        reqId: Int64,
        kind: RequestKind,
        title: String,
        options: [RequestOption] = [],
        initialIndex: Int? = nil,
        selectionMarker: String? = nil,
        checkedIndices: Set<Int> = [],
        markableCount: Int = 0,
        prefill: String? = nil
    ) {
        self.reqId = reqId
        self.kind = kind
        self.title = title
        self.options = options
        self.initialIndex = initialIndex
        self.selectionMarker = selectionMarker
        self.checkedIndices = checkedIndices
        self.markableCount = markableCount
        self.prefill = prefill
    }

    public var id: Int64 { reqId }

    /// Tool approval prompts start with "Allow tool: ".
    public var isApproval: Bool { kind == .select && title.hasPrefix("Allow tool: ") }

    /// The tool name of an approval, or nil.
    public var approvalTool: String? {
        guard isApproval else { return nil }
        let firstLine = title.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? title
        return String(firstLine.dropFirst("Allow tool: ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The one-shot approve label ("Approve Once" or "Approve"), if present.
    public var approveOnceLabel: String? {
        options.first { $0.label == "Approve Once" }?.label ?? options.first { $0.label == "Approve" }?.label
    }

    public var denyLabel: String? { options.first { $0.label == "Deny" }?.label }
}

public struct AgentProgressInfo: Sendable, Hashable {
    public var task: String?
    public var status: String
    public var currentTool: String?
    public var lastIntent: String?
    public var toolCount: Int
    public var tokens: Int64
    public var cost: Double
    public var durationMs: Int64
    public var recentOutput: [String]

    public init(
        task: String?,
        status: String,
        currentTool: String?,
        lastIntent: String?,
        toolCount: Int,
        tokens: Int64,
        cost: Double,
        durationMs: Int64,
        recentOutput: [String] = []
    ) {
        self.task = task
        self.status = status
        self.currentTool = currentTool
        self.lastIntent = lastIntent
        self.toolCount = toolCount
        self.tokens = tokens
        self.cost = cost
        self.durationMs = durationMs
        self.recentOutput = recentOutput
    }
}

public struct AgentInfo: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    /// "main" or "sub".
    public var kind: String
    public var parentId: String?
    /// running|idle|parked|aborted.
    public var status: String
    public var hasSessionFile: Bool
    public var lastActivityMs: Int64?
    public var progress: AgentProgressInfo?

    public init(
        id: String,
        displayName: String,
        kind: String,
        parentId: String?,
        status: String,
        hasSessionFile: Bool,
        lastActivityMs: Int64?,
        progress: AgentProgressInfo? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.parentId = parentId
        self.status = status
        self.hasSessionFile = hasSessionFile
        self.lastActivityMs = lastActivityMs
        self.progress = progress
    }
}

public enum ToastLevel: String, Sendable, Hashable {
    case info, warning, error
}

public struct Toast: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var level: ToastLevel
    public var text: String
    public var atMs: Int64

    public init(id: Int64, level: ToastLevel, text: String, atMs: Int64) {
        self.id = id
        self.level = level
        self.text = text
        self.atMs = atMs
    }
}

/// What the host lets this guest drive beyond prompts.
public struct HostControls: Sendable, Hashable {
    /// The host runs slash commands sent by guests with a full link (collab v5, oms 18.20.3 and newer).
    public var commands: Bool
    /// The host lists its models and switches model/thinking for this guest (`welcome.features` has `models`).
    public var models: Bool
    /// The model & thinking sheet works: natively (`models`) or, on a v5 host without that feature,
    /// through the `/switch` and `/effort` commands the host lets this guest run.
    public var modelPicker: Bool
    /// The host lets this guest rewind its session (`RemoteActions.rewind`).
    public var rewind: Bool

    public init(commands: Bool = false, models: Bool = false, modelPicker: Bool = false, rewind: Bool = false) {
        self.commands = commands
        self.models = models
        self.modelPicker = modelPicker
        self.rewind = rewind
    }
}

/// The prompt a finished `RemoteActions.rewind` went back past, to put in the composer once.
public struct RewoundPrompt: Sendable, Hashable {
    public var id: Int64
    public var text: String

    public init(id: Int64, text: String) {
        self.id = id
        self.text = text
    }
}

public struct SubcommandInfo: Sendable, Hashable {
    public var name: String
    public var description: String?
    public var usage: String?

    public init(name: String, description: String? = nil, usage: String? = nil) {
        self.name = name
        self.description = description
        self.usage = usage
    }
}

/// One slash command the host accepts from guests.
public struct CommandInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var aliases: [String]
    public var description: String?
    /// Argument hint such as `[level]`.
    public var hint: String?
    public var subcommands: [SubcommandInfo]
    /// builtin|skill|custom|mcp_prompt|file|template.
    public var source: String

    public init(
        name: String,
        aliases: [String] = [],
        description: String? = nil,
        hint: String? = nil,
        subcommands: [SubcommandInfo] = [],
        source: String = "builtin"
    ) {
        self.name = name
        self.aliases = aliases
        self.description = description
        self.hint = hint
        self.subcommands = subcommands
        self.source = source
    }

    public var id: String { name }

    /// True when the command is usually followed by arguments.
    public var takesArgs: Bool { hint != nil || !subcommands.isEmpty }
}

/// One argument completion from the host; `value` replaces everything after the command name and its space.
public struct CompletionItem: Sendable, Hashable {
    public var value: String
    public var label: String
    public var description: String?

    public init(value: String, label: String, description: String? = nil) {
        self.value = value
        self.label = label
        self.description = description
    }
}

/// The host's argument completions for the draft `text`.
public struct CommandCompletions: Sendable, Hashable {
    public var text: String
    public var items: [CompletionItem]

    public init(text: String, items: [CompletionItem]) {
        self.text = text
        self.items = items
    }
}

public struct ModelInfo: Sendable, Hashable, Identifiable {
    public var provider: String
    public var id: String
    public var name: String
    public var reasoning: Bool
    public var contextWindow: Int64?
    /// In the host user's enabled-model scope.
    public var scoped: Bool
    /// The host's `/switch` selector for this model; set when the catalog comes from command completions.
    public var selector: String?

    public init(
        provider: String,
        id: String,
        name: String,
        reasoning: Bool,
        contextWindow: Int64? = nil,
        scoped: Bool = false,
        selector: String? = nil
    ) {
        self.provider = provider
        self.id = id
        self.name = name
        self.reasoning = reasoning
        self.contextWindow = contextWindow
        self.scoped = scoped
        self.selector = selector
    }

    /// `provider/id`. (Note: `id` is the model id within its provider, not unique across providers.)
    public var key: String { "\(provider)/\(id)" }
}

/// A configured quick role (`default`, `smol`, …) resolved to a model.
public struct RoleModel: Sendable, Hashable {
    public var role: String
    public var provider: String
    public var id: String
    public var thinkingLevel: String?

    public init(role: String, provider: String, id: String, thinkingLevel: String? = nil) {
        self.role = role
        self.provider = provider
        self.id = id
        self.thinkingLevel = thinkingLevel
    }

    public var key: String { "\(provider)/\(id)" }
}

public struct ModelCatalog: Sendable, Hashable {
    public var models: [ModelInfo]
    public var roles: [RoleModel]
    /// `provider/id` of the session model.
    public var currentKey: String?
    public var thinkingLevel: String?
    /// Thinking selectors the current model accepts (e.g. off, auto, low, high).
    public var thinkingLevels: [String]
    /// `models` are the host's own matches for the last `RemoteActions.searchModels` query, best first;
    /// the UI sends its search to the host instead of filtering locally.
    public var searchOnHost: Bool

    public init(
        models: [ModelInfo],
        roles: [RoleModel],
        currentKey: String?,
        thinkingLevel: String?,
        thinkingLevels: [String],
        searchOnHost: Bool = false
    ) {
        self.models = models
        self.roles = roles
        self.currentKey = currentKey
        self.thinkingLevel = thinkingLevel
        self.thinkingLevels = thinkingLevels
        self.searchOnHost = searchOnHost
    }
}

public enum CommandRunStatus: String, Sendable, Hashable {
    case running, done, failed
}

/// A command, model switch or thinking change this guest sent, and the host's answer.
public struct CommandRun: Sendable, Hashable, Identifiable {
    public var id: Int64
    /// What was run, e.g. `/compact` or `Model → Kimi K3.1 Pro`.
    public var label: String
    public var status: CommandRunStatus
    /// Markdown output the host sent for it so far.
    public var output: String?
    public var error: String?

    public init(id: Int64, label: String, status: CommandRunStatus, output: String? = nil, error: String? = nil) {
        self.id = id
        self.label = label
        self.status = status
        self.output = output
        self.error = error
    }
}

public struct SessionUiState: Sendable, Hashable {
    public var connection: ConnectionStatus
    /// Short label for the relay/room, e.g. "laptop.tail1234.ts.net · AbC123…".
    public var hostLabel: String
    public var readOnly: Bool
    public var header: SessionHeaderInfo?
    public var items: [TranscriptItem]
    /// True when older entries exist before the first loaded one.
    public var hasOlder: Bool
    public var loadingOlder: Bool
    /// FIFO queue of host dialogs; the UI shows the first. Empty for read-only links.
    public var pending: [PendingRequest]
    public var agents: [AgentInfo]
    /// At most 50, newest last.
    public var toasts: [Toast]
    public var controls: HostControls
    /// The host's slash commands; nil until the host sent them (or when `controls.commands` is false).
    public var commands: [CommandInfo]?
    /// The host's completions for the latest draft passed to `RemoteActions.complete`; match `CommandCompletions.text`.
    public var completions: CommandCompletions?
    /// The host's model catalog; nil until `RemoteActions.loadModels` answered.
    public var models: ModelCatalog?
    public var loadingModels: Bool
    /// Recent command/model/thinking requests, newest last (at most 20).
    public var commandRuns: [CommandRun]
    /// Set when a rewind finished; hand it to `RemoteActions.consumeRewoundPrompt` once it is in the composer.
    public var rewoundPrompt: RewoundPrompt?
    /// The subagent transcript `RemoteActions.watchAgent` follows.
    public var agentView: AgentTranscriptView?

    public init(
        connection: ConnectionStatus,
        hostLabel: String,
        readOnly: Bool = false,
        header: SessionHeaderInfo? = nil,
        items: [TranscriptItem] = [],
        hasOlder: Bool = false,
        loadingOlder: Bool = false,
        pending: [PendingRequest] = [],
        agents: [AgentInfo] = [],
        toasts: [Toast] = [],
        controls: HostControls = HostControls(),
        commands: [CommandInfo]? = nil,
        completions: CommandCompletions? = nil,
        models: ModelCatalog? = nil,
        loadingModels: Bool = false,
        commandRuns: [CommandRun] = [],
        rewoundPrompt: RewoundPrompt? = nil,
        agentView: AgentTranscriptView? = nil
    ) {
        self.connection = connection
        self.hostLabel = hostLabel
        self.readOnly = readOnly
        self.header = header
        self.items = items
        self.hasOlder = hasOlder
        self.loadingOlder = loadingOlder
        self.pending = pending
        self.agents = agents
        self.toasts = toasts
        self.controls = controls
        self.commands = commands
        self.completions = completions
        self.models = models
        self.loadingModels = loadingModels
        self.commandRuns = commandRuns
        self.rewoundPrompt = rewoundPrompt
        self.agentView = agentView
    }
}

/// A subagent's own transcript, read from its session file on the host.
public struct AgentTranscriptView: Sendable, Hashable {
    public var agentId: String
    public var items: [TranscriptItem]
    /// Nothing read yet.
    public var loading: Bool
    /// Why the transcript can't be shown (terminal; no retry until watched again).
    public var error: String?

    public init(agentId: String, items: [TranscriptItem] = [], loading: Bool = false, error: String? = nil) {
        self.agentId = agentId
        self.items = items
        self.loading = loading
        self.error = error
    }
}

public enum AgentCommand: String, Sendable, Hashable {
    case chat, kill, revive
}

/// Everything the UI can ask the session to do. All calls are non-blocking and safe from the main thread.
public protocol RemoteActions: AnyObject, Sendable {
    /// Send a prompt (steers when the host is busy). Ignored unless live and writable; blank text is ignored.
    func sendPrompt(_ text: String)
    /// Interrupt the current turn.
    func abort()
    /// Answer `PendingRequest` `reqId` with an option label or editor text; nil cancels. Removes it locally at once.
    func respond(reqId: Int64, value: String?)
    /// Subagent control; `text` is required for `.chat`.
    func agentCommand(agentId: String, command: AgentCommand, text: String?)
    /// Fetch the page before the first loaded entry (no-op unless `SessionUiState.hasOlder`).
    func loadOlder()
    func dismissToast(id: Int64)
    /// Retry now (skips the backoff wait) while reconnecting.
    func reconnectNow()
    /// Run a slash command (`/name args`) on the host. Needs `HostControls.commands` and a writable link.
    func runCommand(_ text: String)
    /// Stop a running `CommandRun` (a streaming `/btw` answer); the host ends it as cancelled.
    func cancelCommandRun(id: Int64)
    /// Ask the host for argument completions of a `/name argument-prefix` draft; see `SessionUiState.completions`.
    func complete(_ text: String)
    /// (Re)load `SessionUiState.models`. Needs `HostControls.modelPicker`.
    func loadModels()
    /// Ask the host for models matching `query`; only for a `ModelCatalog.searchOnHost` catalog.
    func searchModels(_ query: String)
    /// Switch the session model (session-only, like `/switch` on the host).
    func setModel(provider: String, id: String)
    /// Set the thinking level to one of `ModelCatalog.thinkingLevels`.
    func setThinking(_ level: String)
    /// Hide a finished `CommandRun`.
    func dismissCommandRun(id: Int64)
    /// Rewind the host session past the prompt `entryId` (a `.user` item key) with `/rewind`; the later
    /// turns stay on the host as a branch. Needs `HostControls.rewind`. Its text comes back as
    /// `SessionUiState.rewoundPrompt`.
    func rewind(entryId: String)
    /// The composer took `RewoundPrompt` `id`.
    func consumeRewoundPrompt(id: Int64)
    /// Follow a subagent's transcript in `SessionUiState.agentView` (nil stops following).
    func watchAgent(_ agentId: String?)
}

/// No-op defaults for the optional (newer-host) actions, like the Kotlin interface defaults.
public extension RemoteActions {
    func runCommand(_ text: String) {}
    func cancelCommandRun(id: Int64) {}
    func complete(_ text: String) {}
    func loadModels() {}
    func searchModels(_ query: String) {}
    func setModel(provider: String, id: String) {}
    func setThinking(_ level: String) {}
    func dismissCommandRun(id: Int64) {}
    func rewind(entryId: String) {}
    func consumeRewoundPrompt(id: Int64) {}
    func watchAgent(_ agentId: String?) {}
}

/// One-shot events for notifications.
public enum SessionSignal: Sendable, Hashable {
    /// A new host dialog arrived (not replays of ones already signalled).
    case needsInput(PendingRequest)
    /// A dialog was answered/withdrawn (from any participant).
    case requestResolved(reqId: Int64)
    /// The agent went from working to idle (`state.isStreaming` true -> false).
    case turnFinished(title: String?)
    case ended(reason: String)
    case failed(message: String)
}
