import Foundation

/// Paging facts of a `welcome.history` / `history.page` object (spec 4.5).
struct HistoryPage: Equatable {
    let beforeId: String?
    let afterId: String?
    let total: Int64
}

/// Host → guest frames (spec 5.2). Variable payloads (entries, events, messages, state) stay as
/// JSON and are interpreted by the reducer; unknown or malformed frames decode to `.unknown`.
enum HostFrame: Equatable {
    struct Welcome: Equatable {
        var proto: Int64?
        var header: JSONObject?
        var state: JSONObject?
        var agents: [JSONObject]
        var entryCount: Int64
        var readOnly: Bool
        var history: HistoryPage?
        var features: Set<String> = []
    }

    case welcome(Welcome)
    case snapshotChunk(entries: [JSONObject], final: Bool)
    case entry(JSONObject)
    case event(JSONObject)
    case stream(id: Int64, revision: Int64, message: JSONObject)
    case streamDelta(id: Int64, previousRevision: Int64, revision: Int64, patch: JSONObject)
    case history(reqId: Int64, entries: [JSONObject], page: HistoryPage, error: String?)
    case state(JSONObject)
    case bus(channel: String, data: JSONObject)
    case agents([JSONObject])
    case uiRequest(JSONObject)
    case uiRequestEnd(reqId: Int64)
    case transcript(reqId: Int64, text: String, newSize: Int64, error: String?)
    /// The host commands this guest may run; sent after `welcome` and whenever the list changes (v5).
    case commands([CommandInfo])
    /// Markdown output of a command this guest ran; `delta` appends to the previous output without a break.
    case commandOutput(reqId: Int64, text: String, delta: Bool)
    /// The one terminal reply to `command`, `set-model` and `set-thinking`: `done|prompt|cancelled|error`.
    case commandEnd(reqId: Int64, status: String, message: String?)
    case completions(reqId: Int64, items: [CompletionItem])
    /// Reply to `fetch-models`; `error` marks a refusal (the catalog is then empty).
    case models(reqId: Int64, catalog: ModelCatalog, error: String?)
    case bye(reason: String)
    case error(message: String)
    case unknown(type: String?)
}

enum HostFrames {
    static func decode(_ json: String) -> HostFrame {
        guard let object = JSON.parseObject(json) else { return .unknown(type: nil) }
        return decode(object)
    }

    static func decode(_ frame: JSONObject) -> HostFrame {
        let type = frame.str("t")
        return decodeKnown(type, frame) ?? .unknown(type: type)
    }

    private static func decodeKnown(_ type: String?, _ frame: JSONObject) -> HostFrame? {
        switch type {
        case "welcome":
            return .welcome(HostFrame.Welcome(
                proto: frame.long("proto"),
                header: frame.obj("header"),
                state: frame.obj("state"),
                agents: objects(frame.arr("agents")),
                entryCount: frame.long("entryCount") ?? 0,
                readOnly: frame.bool("readOnly") == true,
                history: frame.obj("history").map(page),
                features: Set(strings(frame.arr("features")))
            ))
        case "snapshot-chunk":
            return .snapshotChunk(entries: entries(frame.arr("entries")), final: frame.bool("final") == true)
        case "entry":
            guard let entry = frame.obj("entry"), isEntry(entry) else { return nil }
            return .entry(entry)
        case "event":
            return frame.obj("event").map(HostFrame.event)
        case "stream":
            guard let id = frame.long("id"), let revision = frame.long("revision"), let message = frame.obj("message") else { return nil }
            return .stream(id: id, revision: revision, message: message)
        case "stream-delta":
            guard let id = frame.long("id"), let previous = frame.long("previousRevision"),
                  let revision = frame.long("revision"), let patch = frame.obj("patch") else { return nil }
            return .streamDelta(id: id, previousRevision: previous, revision: revision, patch: patch)
        case "history":
            guard let reqId = frame.long("reqId") else { return nil }
            return .history(
                reqId: reqId,
                entries: entries(frame.arr("entries")),
                page: frame.obj("page").map(page) ?? HistoryPage(beforeId: nil, afterId: nil, total: 0),
                error: frame.str("error")
            )
        case "state":
            return frame.obj("state").map(HostFrame.state)
        case "bus":
            guard let channel = frame.str("channel"), let data = frame.obj("data") else { return nil }
            return .bus(channel: channel, data: data)
        case "agents":
            return .agents(objects(frame.arr("agents")))
        case "ui-request":
            return frame.obj("request").map(HostFrame.uiRequest)
        case "ui-request-end":
            return frame.long("reqId").map { HostFrame.uiRequestEnd(reqId: $0) }
        case "transcript":
            guard let reqId = frame.long("reqId") else { return nil }
            return .transcript(reqId: reqId, text: frame.str("text") ?? "", newSize: frame.long("newSize") ?? 0, error: frame.str("error"))
        case "commands":
            return .commands(objects(frame.arr("commands")).compactMap(command))
        case "command-output":
            guard let reqId = frame.long("reqId") else { return nil }
            return .commandOutput(reqId: reqId, text: frame.str("text") ?? "", delta: frame.bool("delta") == true)
        case "command-end":
            guard let reqId = frame.long("reqId") else { return nil }
            return .commandEnd(reqId: reqId, status: frame.str("status") ?? "error", message: frame.str("message"))
        case "completions":
            guard let reqId = frame.long("reqId") else { return nil }
            let items = objects(frame.arr("items")).compactMap { item -> CompletionItem? in
                guard let value = item.str("value") else { return nil }
                return CompletionItem(value: value, label: item.str("label") ?? value, description: item.str("description"))
            }
            return .completions(reqId: reqId, items: items)
        case "models":
            guard let reqId = frame.long("reqId") else { return nil }
            return .models(reqId: reqId, catalog: catalog(frame), error: frame.str("error"))
        case "bye":
            return .bye(reason: frame.str("reason") ?? "host ended the session")
        case "error":
            return .error(message: frame.str("message") ?? "host error")
        default:
            return nil
        }
    }

    private static func command(_ json: JSONObject) -> CommandInfo? {
        guard let name = json.str("name"), name.isNotBlank else { return nil }
        return CommandInfo(
            name: name,
            aliases: strings(json.arr("aliases")),
            description: json.str("description"),
            hint: json.str("hint").flatMap { $0.isNotBlank ? $0 : nil },
            subcommands: objects(json.arr("subcommands")).compactMap { sub in
                sub.str("name").map { SubcommandInfo(name: $0, description: sub.str("description"), usage: sub.str("usage")) }
            },
            source: json.str("source") ?? "builtin"
        )
    }

    private static func catalog(_ frame: JSONObject) -> ModelCatalog {
        let current = frame.obj("current")
        var currentKey: String?
        if let current, let provider = current.str("provider"), let id = current.str("id") { currentKey = "\(provider)/\(id)" }
        return ModelCatalog(
            models: objects(frame.arr("models")).compactMap { model in
                guard let provider = model.str("provider"), let id = model.str("id") else { return nil }
                return ModelInfo(
                    provider: provider,
                    id: id,
                    name: model.str("name").flatMap { $0.isNotBlank ? $0 : nil } ?? id,
                    reasoning: model.bool("reasoning") == true,
                    contextWindow: model.long("contextWindow"),
                    scoped: model.bool("scoped") == true
                )
            },
            roles: objects(frame.arr("roles")).compactMap { role in
                guard let name = role.str("role"), let provider = role.str("provider"), let id = role.str("id") else { return nil }
                return RoleModel(role: name, provider: provider, id: id, thinkingLevel: role.str("thinkingLevel"))
            },
            currentKey: currentKey,
            thinkingLevel: frame.str("thinkingLevel"),
            thinkingLevels: strings(frame.arr("thinkingLevels"))
        )
    }

    static func strings(_ array: [JSONValue]?) -> [String] { (array ?? []).compactMap(\.stringValue) }

    private static func page(_ json: JSONObject) -> HistoryPage {
        HistoryPage(beforeId: json.str("beforeId"), afterId: json.str("afterId"), total: json.long("total") ?? 0)
    }

    private static func objects(_ array: [JSONValue]?) -> [JSONObject] { (array ?? []).compactMap(\.asObject) }

    /// Session entries must be objects with a string id; anything else is skipped.
    private static func entries(_ array: [JSONValue]?) -> [JSONObject] { objects(array).filter(isEntry) }

    private static func isEntry(_ entry: JSONObject) -> Bool { entry.str("id") != nil }
}

/// Guest → host frames (spec 5.1). Optional fields are omitted, never `null`; field order matches
/// the TypeScript guests so plaintexts are byte-identical to the vectors.
enum GuestFrames {
    /// Latest collab protocol (oms 18.20.3 and newer); sessions start with it.
    static let protocolVersion = 5

    /// v3 (oms ≤ 18.13.1): no paged history and no `stream`/`stream-delta` frames.
    static let protocolV3 = 3

    static let supportedVersions = protocolV3...protocolVersion

    /// `welcome.features` entry for structured model control (`fetch-models`, `set-model`,
    /// `set-thinking`). An oh-my-soup addition, additive to the protocol version: send these frames
    /// only to a host whose welcome listed it.
    static let featureModels = "models"

    /// Paged history (`hello.history`, `fetch-history`) exists from v4.
    static func hasPagedHistory(_ proto: Int) -> Bool { proto >= 4 }

    /// Host commands (`commands`, `command`, `command-cancel`, `complete`) exist from v5.
    static func hasCommands(_ proto: Int) -> Bool { proto >= 5 }

    /// v5 hosts pace `snapshot-chunk` frames on the guest's `snapshot-ack`s; without them the join stalls.
    static func hasSnapshotAck(_ proto: Int) -> Bool { proto >= 5 }

    struct Image {
        let data: String
        let mimeType: String
    }

    enum HistoryCursor {
        case latest
        case before(String)
        case after(String)
    }

    static func hello(name: String, writeToken: Data?, proto: Int = protocolVersion) -> JSONObject {
        var frame = JSONObject([("t", .string("hello")), ("proto", .int(proto)), ("name", .string(name))])
        if hasPagedHistory(proto) { frame["history"] = .string("paged") }
        if let writeToken { frame["writeToken"] = .string(Base64Url.encode(writeToken)) }
        return frame
    }

    static func prompt(_ text: String, images: [Image] = []) -> JSONObject {
        var frame = JSONObject([("t", .string("prompt")), ("text", .string(text))])
        if !images.isEmpty {
            frame["images"] = .array(images.map { image in
                .object(JSONObject([("type", .string("image")), ("data", .string(image.data)), ("mimeType", .string(image.mimeType))]))
            })
        }
        return frame
    }

    static func abort() -> JSONObject { JSONObject([("t", .string("abort"))]) }

    /// A nil `value` cancels: the key is omitted (spec 7.2).
    static func uiResponse(reqId: Int64, value: String?) -> JSONObject {
        var frame = JSONObject([("t", .string("ui-response")), ("reqId", .int(reqId))])
        if let value { frame["value"] = .string(value) }
        return frame
    }

    /// `cmd` is `chat`, `kill` or `revive`.
    static func agentCmd(_ cmd: String, agentId: String, text: String?) -> JSONObject {
        var frame = JSONObject([("t", .string("agent-cmd")), ("cmd", .string(cmd)), ("agentId", .string(agentId))])
        if let text { frame["text"] = .string(text) }
        return frame
    }

    static func fetchHistory(reqId: Int64, cursor: HistoryCursor) -> JSONObject {
        let cursorJson: JSONObject
        switch cursor {
        case .latest: cursorJson = JSONObject([("kind", .string("latest"))])
        case .before(let id): cursorJson = JSONObject([("kind", .string("before")), ("id", .string(id))])
        case .after(let id): cursorJson = JSONObject([("kind", .string("after")), ("id", .string(id))])
        }
        return JSONObject([("t", .string("fetch-history")), ("reqId", .int(reqId)), ("cursor", .object(cursorJson))])
    }

    static func fetchTranscript(reqId: Int64, agentId: String, fromByte: Int64) -> JSONObject {
        JSONObject([("t", .string("fetch-transcript")), ("reqId", .int(reqId)), ("agentId", .string(agentId)), ("fromByte", .int(fromByte))])
    }

    /// `chunks` counts every `snapshot-chunk` received since the last `welcome`, cumulatively.
    static func snapshotAck(chunks: Int64) -> JSONObject {
        JSONObject([("t", .string("snapshot-ack")), ("chunks", .int(chunks))])
    }

    /// Run a host command; `text` starts with `/`. Answered by `command-output`* and one `command-end`.
    static func command(reqId: Int64, text: String) -> JSONObject {
        JSONObject([("t", .string("command")), ("reqId", .int(reqId)), ("text", .string(text))])
    }

    static func commandCancel(reqId: Int64) -> JSONObject {
        JSONObject([("t", .string("command-cancel")), ("reqId", .int(reqId))])
    }

    /// Argument completions for the draft `text` (`/name argument-prefix`); answered by `completions`.
    static func complete(reqId: Int64, text: String) -> JSONObject {
        JSONObject([("t", .string("complete")), ("reqId", .int(reqId)), ("text", .string(text))])
    }

    static func fetchModels(reqId: Int64) -> JSONObject {
        JSONObject([("t", .string("fetch-models")), ("reqId", .int(reqId))])
    }

    static func setModel(reqId: Int64, provider: String, id: String) -> JSONObject {
        JSONObject([("t", .string("set-model")), ("reqId", .int(reqId)), ("provider", .string(provider)), ("id", .string(id))])
    }

    static func setThinking(reqId: Int64, level: String) -> JSONObject {
        JSONObject([("t", .string("set-thinking")), ("reqId", .int(reqId)), ("level", .string(level))])
    }

    /// Compact UTF-8 JSON, the plaintext that gets sealed.
    static func encode(_ frame: JSONObject) -> Data { Data(JSON.encode(frame).utf8) }
}
