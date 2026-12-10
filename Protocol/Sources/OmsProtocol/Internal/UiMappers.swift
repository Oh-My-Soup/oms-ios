import Foundation

/// Pure mappings from wire JSON to the UI contract types.
enum UiMappers {
    /// `header.title ?: state.sessionName ?: "session"` (spec 8, blank treated as absent).
    static func title(_ header: JSONObject?, _ state: JSONObject?) -> String {
        if let title = header?.str("title"), title.isNotBlank { return title }
        if let name = state?.str("sessionName"), name.isNotBlank { return name }
        return "session"
    }

    /// Header facts from `welcome.header` and the latest `state` (spec 5.6); nil before any welcome.
    static func header(_ header: JSONObject?, _ state: JSONObject?, working: Bool) -> SessionHeaderInfo? {
        if header == nil && state == nil { return nil }
        let model = state?.obj("model")
        let usage = state?.obj("contextUsage")
        let provider = model?.str("provider")
        let modelId = model?.str("id")
        let tokens = usage?.long("tokens")
        let window = usage?.long("contextWindow") ?? model?.long("contextWindow")
        var percent = usage?.double("percent")
        if percent == nil, let tokens, let window, window > 0 { percent = Double(tokens) * 100.0 / Double(window) }
        var fullId = modelId
        if let provider, let modelId { fullId = "\(provider)/\(modelId)" }
        return SessionHeaderInfo(
            title: title(header, state),
            cwd: state?.str("cwd") ?? header?.str("cwd"),
            modelName: model?.str("name") ?? modelId,
            modelId: fullId,
            thinkingLevel: state?.str("thinkingLevel"),
            contextPercent: percent,
            contextTokens: tokens,
            contextWindow: window,
            isStreaming: working,
            isAborting: state?.bool("isAborting") == true,
            queuedCount: state?.int("queuedMessageCount") ?? 0,
            participants: (state?.arr("participants") ?? []).compactMap(participant)
        )
    }

    private static func participant(_ element: JSONValue) -> Participant? {
        guard let json = element.asObject, let name = json.str("name") else { return nil }
        return Participant(name: name, role: json.str("role") ?? "guest", readOnly: json.bool("readOnly") == true)
    }

    /// An `AgentSnapshot` (spec 5.7) merged with its latest bus progress (spec 5.8).
    static func agent(_ agent: JSONObject, progress: (String) -> JSONObject?) -> AgentInfo? {
        guard let id = agent.str("id") else { return nil }
        return AgentInfo(
            id: id,
            displayName: agent.str("displayName") ?? id,
            kind: agent.str("kind") ?? "sub",
            parentId: agent.str("parentId"),
            status: agent.str("status") ?? "idle",
            hasSessionFile: agent.bool("hasSessionFile") == true,
            lastActivityMs: agent.long("lastActivity"),
            progress: progress(id).map(progressInfo)
        )
    }

    private static func progressInfo(_ p: JSONObject) -> AgentProgressInfo {
        AgentProgressInfo(
            task: p.str("task"),
            status: p.str("status") ?? "running",
            currentTool: p.str("currentTool"),
            lastIntent: p.str("lastIntent"),
            toolCount: p.int("toolCount") ?? 0,
            tokens: p.long("tokens") ?? 0,
            cost: p.double("cost") ?? 0.0,
            durationMs: p.long("durationMs") ?? 0,
            recentOutput: (p.arr("recentOutput") ?? []).compactMap(\.stringValue)
        )
    }

    /// A `CollabUiRequest` (spec 7.1); nil for unknown kinds or a missing reqId.
    static func request(_ json: JSONObject) -> PendingRequest? {
        guard let reqId = json.long("reqId") else { return nil }
        let kind: RequestKind
        switch json.str("kind") {
        case "select": kind = .select
        case "editor": kind = .editor
        default: return nil
        }
        let options = (json.arr("options") ?? []).compactMap { option -> RequestOption? in
            switch option {
            case .string(let label): return RequestOption(label: label)
            case .object(let object): return object.str("label").map { RequestOption(label: $0, description: object.str("description")) }
            default: return nil
            }
        }
        return PendingRequest(
            reqId: reqId,
            kind: kind,
            title: json.str("title") ?? "",
            options: options,
            initialIndex: json.int("initialIndex"),
            selectionMarker: json.str("selectionMarker"),
            checkedIndices: Set((json.arr("checkedIndices") ?? []).compactMap(JSONNumbers.int)),
            markableCount: json.int("markableCount") ?? 0,
            prefill: json.str("prefill")
        )
    }
}

/// A running tool from `tool_execution_*` events (spec 5.5).
struct ActiveTool: Equatable {
    var toolCallId: String
    var toolName: String
    var args: JSONValue?
    var intent: String?
    var partialResult: JSONValue?
}

/// Builds `ToolCallView`s: merges a call's arguments with its result message and live execution
/// state (spec 8, "Tool grouping"). Argument rendering is cached per call because it is the
/// expensive part and is recomputed on every transcript rebuild.
final class ToolViews {
    private struct Args {
        let source: JSONValue?
        let intent: String?
        let summary: String
        let json: String
    }

    private static let intentKey = "i"
    private static let maxSummary = 300
    private static let maxCache = 2048
    private static let pathKeys = ["path", "file_path"]
    private static let patternKeys = ["pattern"]
    private static let summaryKeys: [String: [String]] = [
        "bash": ["command"],
        "read": pathKeys,
        "edit": pathKeys,
        "write": pathKeys,
        "grep": patternKeys,
        "glob": patternKeys,
        "find": patternKeys,
    ]

    private var argsCache: [String: Args] = [:]

    func view(
        toolCallId: String,
        name: String,
        args: JSONValue?,
        blockIntent: String?,
        result: JSONObject?,
        active: ActiveTool?,
        expectRun: Bool,
        committed: Bool
    ) -> ToolCallView {
        let rendered = renderArgs(toolCallId, name, active?.args ?? args)
        let running = result == nil && (active != nil || expectRun)
        let status: ToolStatus
        if let result {
            status = result.bool("isError") == true ? .error : .done
        } else {
            status = running ? .running : .unknown
        }
        let partial = result == nil ? active?.partialResult : nil
        var output: String?
        if let result {
            output = Content.text(result["content"])
        } else if let partial {
            let text = Content.text(partial)
            output = text.isEmpty ? nil : text
        }
        let imageSource = result ?? partial?.asObject
        return ToolCallView(
            toolCallId: toolCallId,
            name: name,
            intent: clean(blockIntent) ?? clean(active?.intent) ?? rendered.intent,
            summary: rendered.summary,
            argsJson: rendered.json,
            status: status,
            output: output,
            imageCount: Content.imageCount(imageSource?["content"]),
            resultMissing: committed && result == nil && !running
        )
    }

    /// A standalone result whose call is outside the loaded window.
    func orphanResult(_ result: JSONObject) -> ToolCallView {
        view(
            toolCallId: result.str("toolCallId") ?? "",
            name: result.str("toolName") ?? "tool",
            args: nil,
            blockIntent: nil,
            result: result,
            active: nil,
            expectRun: false,
            committed: false
        )
    }

    private func renderArgs(_ toolCallId: String, _ name: String, _ source: JSONValue?) -> Args {
        // Kotlin compares by identity; equal values render identically, so equality is a valid key.
        if let cached = argsCache[toolCallId], cached.source == source { return cached }
        if argsCache.count >= Self.maxCache { argsCache.removeAll() }
        let obj = source?.asObject
        let stripped = obj.map { JSONValue.object($0.removing(Self.intentKey)) }
        let shown: JSONValue = stripped ?? source ?? .object(JSONObject())
        let args = Args(
            source: source,
            intent: clean(obj?.str(Self.intentKey)),
            summary: summary(name, shown),
            json: source == nil ? "{}" : JSON.pretty(shown)
        )
        argsCache[toolCallId] = args
        return args
    }

    private func summary(_ name: String, _ args: JSONValue) -> String {
        var value: String?
        switch args {
        case .object(let object):
            value = Self.summaryKeys[name]?.lazy.compactMap { object.str($0) }.first ?? firstString(object)
        case .string(let text):
            value = text
        default:
            value = nil
        }
        guard let value, let line = value.ktLines.first(where: { $0.isNotBlank }) else { return "" }
        return line.ktTrimmed.takeUtf16(Self.maxSummary)
    }

    private func firstString(_ args: JSONObject) -> String? {
        args.values.lazy.compactMap { $0.stringValue }.first { $0.isNotBlank }
    }

    private func clean(_ text: String?) -> String? {
        guard let trimmed = text?.ktTrimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
