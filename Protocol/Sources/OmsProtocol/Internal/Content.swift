import Foundation

/// Port of `applyCollabStream` (spec 6, `packages/wire/src/collab-stream.ts`).
/// Offsets are UTF-16 code units, as in JavaScript.
enum CollabStream {
    /// The patched message, or nil when the patch does not apply to [previous].
    static func apply(_ previous: JSONObject, _ patch: JSONObject) -> JSONObject? {
        guard let metadata = patch.obj("metadata") else { return nil }
        guard let contentLength = patch.int("contentLength"), contentLength >= 0 else { return nil }
        guard let changes = patch.arr("changes") else { return nil }
        guard let previousContent = previous.arr("content") else { return nil }
        var content: [JSONValue?] = previousContent.prefix(contentLength).map { $0 }
        for element in changes {
            guard let change = element.asObject else { return nil }
            guard let index = change.int("index") else { return nil }
            if index < 0 || index >= contentLength { return nil }
            switch change.str("kind") {
            case "replace":
                guard let value = change["value"] else { return nil }
                setPadded(&content, index, value)
            case "append":
                let before = index < content.count ? content[index] : nil
                guard let value = appended(before, change) else { return nil }
                setPadded(&content, index, .object(value))
            default:
                return nil
            }
        }
        if content.count != contentLength || content.contains(where: { $0 == nil }) { return nil }
        return metadata.setting("content", .array(content.map { $0! }))
    }

    private static func appended(_ before: JSONValue?, _ change: JSONObject) -> JSONObject? {
        guard let block = before?.asObject else { return nil }
        guard let field = change.str("field") else { return nil }
        guard let old = block.str(field) else { return nil }
        guard let offset = change.long("offset") else { return nil }
        if Int64(old.utf16.count) != offset { return nil }
        guard let text = change.str("text") else { return nil }
        let properties = change.obj("properties") ?? JSONObject()
        return properties.setting(field, .string(old + text))
    }

    private static func setPadded(_ list: inout [JSONValue?], _ index: Int, _ value: JSONValue) {
        while list.count <= index { list.append(nil) }
        list[index] = value
    }
}

/// Tolerant readers for message content (spec 5.3, 9.2): content is a string or an array whose
/// elements are blocks, or bare strings left behind by host-side shrinking.
enum Content {
    /// Joined text of [content]; [separator] goes between text blocks. Images and unknown blocks are skipped.
    static func text(_ content: JSONValue?, separator: String = "\n") -> String {
        switch content {
        case .string(let text)?: return text
        case .array(let items)?: return items.compactMap(blockText).joined(separator: separator)
        case .object(let object)?: return object.str("text") ?? text(object["content"], separator: separator)
        default: return ""
        }
    }

    static func imageCount(_ content: JSONValue?) -> Int {
        guard case .array(let items)? = content else { return 0 }
        return items.filter { $0.asObject?.str("type") == "image" }.count
    }

    private static func blockText(_ block: JSONValue) -> String? {
        switch block {
        case .string(let text): return text
        case .object(let object): return object.str("type") == "image" ? nil : object.str("text")
        default: return nil
        }
    }
}

extension JSONObject {
    /// `{type:"message", message:{…}}` entry → its message.
    func entryMessage() -> JSONObject? { str("type") == "message" ? obj("message") : nil }

    func entryId() -> String { str("id") ?? "" }

    func isAssistantMessageEntry() -> Bool { entryMessage()?.str("role") == "assistant" }

    /// Ids of the `toolCall` blocks of an assistant message.
    func toolCallIds() -> [String] {
        (arr("content") ?? []).compactMap { block in
            guard let object = block.asObject, object.str("type") == "toolCall" else { return nil }
            return object.str("id")
        }
    }
}

/// "950", "12.3k", "1.2M": collab-web's `fmtTokens`.
func formatTokens(_ n: Int64?) -> String {
    guard let n, n > 0 else { return "0" }
    if n < 1000 { return String(n) }
    if n < 1_000_000 {
        let k = Double(n) / 1000.0
        return k >= 100 ? "\(javaRound(k))k" : "\(oneDecimal(k))k"
    }
    let m = Double(n) / 1_000_000.0
    return m >= 100 ? "\(javaRound(m))M" : "\(oneDecimal(m))M"
}

/// `Math.round(double)`: floor(x + 0.5).
private func javaRound(_ value: Double) -> Int64 { Int64((value + 0.5).rounded(.down)) }

private func oneDecimal(_ value: Double) -> String { String(format: "%.1f", value) }

/// The loaded transcript window: entries oldest first, unique by id, bounded.
///
/// Live appends keep the window at `liveCap` entries (or at the size reached by explicit
/// `loadOlder` pages, so reading history is not undone by every new live entry), dropping the
/// oldest. Nothing ever grows past `hardCap`.
final class EntryWindow {
    static let liveCapDefault = 600
    static let hardCapDefault = 3000

    private let liveCap: Int
    private let hardCap: Int
    private(set) var entries: [JSONObject] = []
    private var ids = Set<String>()
    private var cap: Int

    init(liveCap: Int = EntryWindow.liveCapDefault, hardCap: Int = EntryWindow.hardCapDefault) {
        self.liveCap = liveCap
        self.hardCap = hardCap
        self.cap = liveCap
    }

    var size: Int { entries.count }

    func firstId() -> String? { entries.first?.entryId() }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Replaces everything (snapshot). Returns true when old entries had to be dropped.
    @discardableResult
    func replace(_ newEntries: [JSONObject]) -> Bool {
        entries.removeAll()
        ids.removeAll()
        cap = liveCap
        for entry in newEntries where ids.insert(entry.entryId()).inserted {
            entries.append(entry)
        }
        return trimOldest()
    }

    /// Appends a live entry. Nil for a duplicate, else whether old entries were dropped.
    func append(_ entry: JSONObject) -> Bool? {
        guard ids.insert(entry.entryId()).inserted else { return nil }
        entries.append(entry)
        return trimOldest()
    }

    /// Prepends an older page (oldest first). Returns whether entries had to be dropped.
    func prepend(_ page: [JSONObject]) -> Bool {
        var head: [JSONObject] = []
        for entry in page.reversed() where ids.insert(entry.entryId()).inserted {
            head.append(entry)
        }
        entries.insert(contentsOf: head.reversed(), at: 0)
        cap = min(max(entries.count, liveCap), hardCap)
        return trimOldest()
    }

    private func trimOldest() -> Bool {
        guard entries.count > cap else { return false }
        let drop = entries.count - cap
        for entry in entries.prefix(drop) { ids.remove(entry.entryId()) }
        entries.removeFirst(drop)
        return true
    }
}
