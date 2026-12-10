import Foundation

/// The in-flight assistant message (spec 6). `key` stays constant for one streamed message.
struct StreamGhost {
    let key: String
    let message: JSONObject
    let done: Bool
}

/// An insertion-ordered map (Kotlin `LinkedHashMap`): replacing a value keeps its position.
struct LinkedMap<Key: Hashable, Value> {
    private(set) var keys: [Key] = []
    private var storage: [Key: Value] = [:]

    var isEmpty: Bool { keys.isEmpty }

    var count: Int { keys.count }

    var values: [Value] { keys.map { storage[$0]! } }

    subscript(key: Key) -> Value? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else {
                _ = removeValue(forKey: key)
            }
        }
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        guard let old = storage.removeValue(forKey: key) else { return nil }
        keys.removeAll { $0 == key }
        return old
    }

    mutating func removeAll() {
        keys.removeAll()
        storage.removeAll()
    }

    mutating func removeAll(where shouldRemove: (Key, Value) -> Bool) {
        keys.removeAll { key in
            if shouldRemove(key, storage[key]!) {
                storage.removeValue(forKey: key)
                return true
            }
            return false
        }
    }
}

/// Turns session entries plus live state into `TranscriptItem`s following collab-web's
/// `Transcript.tsx` (spec 8). Committed rows and the live tail are built separately so a stream
/// delta only rebuilds the tail.
final class TranscriptBuilder {
    struct Committed {
        let items: [TranscriptItem]
        /// toolCallId → toolResult message, for results in the window.
        let results: [String: JSONObject]
        /// Ids of tool calls in committed assistant messages.
        let callIds: Set<String>
    }

    private static let collabPrompt = "collab-prompt"
    private static let paragraph = "\n\n"

    private let tools = ToolViews()

    func committed(_ entries: [JSONObject], active: LinkedMap<String, ActiveTool>, working: Bool) -> Committed {
        var results: [String: JSONObject] = [:]
        var callIds = Set<String>()
        var lastAssistant = -1
        for (index, entry) in entries.enumerated() {
            guard let message = entry.entryMessage() else { continue }
            switch message.str("role") {
            case "toolResult":
                if let id = message.str("toolCallId") { results[id] = message }
            case "assistant":
                lastAssistant = index
                callIds.formUnion(message.toolCallIds())
            default:
                break
            }
        }
        var items: [TranscriptItem] = []
        items.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            // Calls of the newest assistant message may still be about to run while the agent works.
            let expectRun = working && index == lastAssistant
            if let item = entryItem(entry, results, callIds, active, expectRun) { items.append(item) }
        }
        return Committed(items: items, results: results, callIds: callIds)
    }

    /// The stream ghost followed by active tools no loaded call refers to.
    func live(_ committed: Committed, ghost: StreamGhost?, active: LinkedMap<String, ActiveTool>, working: Bool) -> [TranscriptItem] {
        var items: [TranscriptItem] = []
        let ghostCalls = Set(ghost?.message.toolCallIds() ?? [])
        if let ghost {
            let message = ghost.message
            items.append(.assistant(AssistantItem(
                key: ghost.key,
                blocks: blocks(message, committed.results, active, expectRun: !ghost.done || working, committed: false),
                streaming: true,
                stopReason: ghost.done ? message.str("stopReason") : nil,
                errorMessage: ghost.done ? message.str("errorMessage") : nil
            )))
        }
        for tool in active.values {
            if committed.callIds.contains(tool.toolCallId) || ghostCalls.contains(tool.toolCallId) { continue }
            items.append(.tool(
                key: "tool:\(tool.toolCallId)",
                call: tools.view(
                    toolCallId: tool.toolCallId,
                    name: tool.toolName,
                    args: tool.args,
                    blockIntent: tool.intent,
                    result: nil,
                    active: tool,
                    expectRun: true,
                    committed: false
                )
            ))
        }
        return items
    }

    private func entryItem(
        _ entry: JSONObject,
        _ results: [String: JSONObject],
        _ callIds: Set<String>,
        _ active: LinkedMap<String, ActiveTool>,
        _ expectRun: Bool
    ) -> TranscriptItem? {
        let key = entry.entryId()
        switch entry.str("type") {
        case "message":
            guard let message = entry.obj("message") else { return nil }
            return messageItem(key, message, results, callIds, active, expectRun)
        case "custom_message":
            return customItem(key, entry)
        case "compaction":
            return .marker(key: key, kind: .compaction, text: "context compacted · \(formatTokens(entry.long("tokensBefore"))) tokens")
        case "branch_summary":
            return .marker(key: key, kind: .branchSummary, text: "branch summary")
        case "model_change":
            return .marker(key: key, kind: .modelChange, text: "model → \(entry.str("model") ?? "")")
        case "thinking_level_change":
            return .marker(key: key, kind: .thinkingChange, text: "thinking → \(entry.str("thinkingLevel") ?? "off")")
        default:
            return nil
        }
    }

    private func messageItem(
        _ key: String,
        _ message: JSONObject,
        _ results: [String: JSONObject],
        _ callIds: Set<String>,
        _ active: LinkedMap<String, ActiveTool>,
        _ expectRun: Bool
    ) -> TranscriptItem? {
        switch message.str("role") {
        case "user":
            return .user(UserItem(
                key: key,
                text: Content.text(message["content"], separator: Self.paragraph),
                imageCount: Content.imageCount(message["content"])
            ))
        case "assistant":
            let stopReason = message.str("stopReason")
            let failed = stopReason == "error" || stopReason == "aborted"
            let blocks = blocks(message, results, active, expectRun: expectRun && !failed, committed: true)
            if blocks.isEmpty && !failed { return nil }
            return .assistant(AssistantItem(key: key, blocks: blocks, stopReason: stopReason, errorMessage: message.str("errorMessage")))
        case "toolResult":
            if let id = message.str("toolCallId"), callIds.contains(id) { return nil }
            return .tool(key: key, call: tools.orphanResult(message))
        default:
            return nil
        }
    }

    private func customItem(_ key: String, _ entry: JSONObject) -> TranscriptItem? {
        let content = entry["content"]
        let customType = entry.str("customType") ?? ""
        if customType == Self.collabPrompt {
            return .user(UserItem(
                key: key,
                text: Content.text(content, separator: Self.paragraph),
                imageCount: Content.imageCount(content),
                from: entry.obj("details")?.str("from") ?? "guest"
            ))
        }
        if entry.bool("display") != true { return nil }
        return .custom(key: key, customType: customType, text: Content.text(content, separator: Self.paragraph))
    }

    private func blocks(
        _ message: JSONObject,
        _ results: [String: JSONObject],
        _ active: LinkedMap<String, ActiveTool>,
        expectRun: Bool,
        committed: Bool
    ) -> [AssistantBlock] {
        guard let content = message.arr("content") else { return [] }
        var blocks: [AssistantBlock] = []
        blocks.reserveCapacity(content.count)
        for element in content {
            if element.isPrimitive {
                // Elision marker left by host-side shrinking (spec 9.2).
                if let text = element.stringValue { blocks.append(.text(markdown: text)) }
                continue
            }
            guard let block = element.asObject else { continue }
            switch block.str("type") {
            case "text":
                if let text = block.str("text"), text.isNotBlank { blocks.append(.text(markdown: text)) }
            case "thinking":
                if let text = block.str("thinking"), text.isNotBlank { blocks.append(.thinking(text: text)) }
            case "redactedThinking":
                blocks.append(.thinking(text: "", redacted: true))
            case "toolCall":
                guard let id = block.str("id") else { continue }
                blocks.append(.tool(tools.view(
                    toolCallId: id,
                    name: block.str("name") ?? "tool",
                    args: block["arguments"],
                    blockIntent: block.str("intent"),
                    result: results[id],
                    active: active[id],
                    expectRun: expectRun,
                    committed: committed
                )))
            default:
                break
            }
        }
        return blocks
    }
}
