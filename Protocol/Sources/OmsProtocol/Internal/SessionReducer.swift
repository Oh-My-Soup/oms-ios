import Foundation

enum SessionTimer: CaseIterable, Hashable {
    case welcome, snapshot, history
    /// The watched subagent's transcript: the reply timeout while a read is out, the poll delay otherwise.
    case agentTranscript
}

/// Side effects the reducer asks its owner to perform. All calls happen on the session's queue.
protocol SessionEffects: AnyObject {
    func send(_ frame: JSONObject)

    func signal(_ signal: SessionSignal)

    /// Arm `timer`; when it fires, call `SessionReducer.onTimer` with the same `token`.
    func schedule(_ timer: SessionTimer, token: Int64, delayMs: Int64)

    func cancel(_ timer: SessionTimer)

    /// Close the socket for good: the session reached `.ended` or `.failed`.
    func shutdown()

    /// Drop the current socket and open a new one right away (no backoff): a protocol downgrade.
    func reconnect()
}

/// Collab v5 guest state machine (spec 4-8). A session starts on v5 and switches for good to an older
/// supported version (v4, v3) when the host answers `hello` with `protocol mismatch: host speaks vN`.
/// Single-threaded: the owner feeds socket lifecycle, decoded host frames, timers and user actions in
/// order, then reads `uiState()`.
final class SessionReducer {
    private final class PendingSnapshot {
        let total: Int64
        let page: HistoryPage?
        /// Newest snapshot entries only: a v3 snapshot is the whole transcript.
        var entries: [JSONObject] = []
        var ids = Set<String>()
        var live: [JSONObject] = []
        var received: Int64 = 0
        var dropped = false

        init(total: Int64, page: HistoryPage?) {
            self.total = total
            self.page = page
        }

        func add(_ entry: JSONObject) {
            guard ids.insert(entry.entryId()).inserted else { return }
            entries.append(entry)
            if entries.count > EntryWindow.liveCapDefault {
                entries.removeFirst()
                dropped = true
            }
        }
    }

    private struct PendingHistory {
        let reqId: Int64
        let cursorId: String
    }

    private struct StreamBaseline {
        let id: Int64
        let revision: Int64
        let message: JSONObject
    }

    private final class OpenRun {
        let runId: Int64
        let refreshesModels: Bool
        let rewind: Bool
        /// A rewind's latest output block: the host sends the rewound prompt verbatim as the last one.
        var lastBlock: String?

        init(runId: Int64, refreshesModels: Bool, rewind: Bool = false) {
            self.runId = runId
            self.refreshesModels = refreshesModels
            self.rewind = rewind
        }
    }

    private struct PendingCompletion {
        let reqId: Int64
        let text: String
    }

    private final class ProbeOutput {
        var text = ""
    }

    /// What a picker request asked the host; its answer builds the sheet's catalog.
    private enum PickerQuery {
        /// `/switch <query>` completions: model selectors, best match first.
        case models(query: String)
        /// `/switch @` completions: the configured roles and their models.
        case roles
        /// `/effort ` completions: every thinking selector oms knows.
        case levels
        /// A bare `/effort`, never shown as a run: its output lists the current model's levels.
        case effortProbe(ProbeOutput)

        var isModels: Bool { if case .models = self { return true } else { return false } }
        var isRolesOrLevels: Bool {
            switch self {
            case .roles, .levels: return true
            default: return false
            }
        }
        var isProbe: Bool { if case .effortProbe = self { return true } else { return false } }
    }

    private let link: CollabLink
    private let deviceName: String
    private let effects: SessionEffects
    private let clock: () -> Int64

    // Connection
    private var phase = Phase.connecting
    private var attempt = 0
    private var nextRetryAtMs: Int64?
    private var statusMessage: String?
    private var welcomed = false
    private var everLive = false
    private var protocolVersion = GuestFrames.protocolVersion
    private var readOnly = false

    // Session
    private var header: JSONObject?
    private var state: JSONObject?
    private var working = false
    private var lastStateStreaming: Bool?
    private let window = EntryWindow()
    private var hasOlder = false
    private var snapshot: PendingSnapshot?
    private var history: PendingHistory?
    private var reqSeq: Int64 = 0

    // Stream
    private var baseline: StreamBaseline?
    private var ghost: StreamGhost?
    private var ghostSeq: Int64 = 0
    private var activeTools = LinkedMap<String, ActiveTool>()

    // Requests
    private var pending: [PendingRequest] = []
    private var seenReqIds: [Int64] = []
    private var seenReqIdSet = Set<Int64>()
    private var awaitingReplay: [Int64]?

    // Agents
    private var agents: [JSONObject] = []
    private var progress = LinkedMap<String, JSONObject>()
    private var lifecycle = LinkedMap<String, JSONObject>()
    private var unlistedBusIds = Set<String>()

    // Host controls: commands (v5), the model catalog (welcome.features), the guest's own requests
    private var features = Set<String>()
    private var hostCommands = false
    private var commands: [CommandInfo]?
    private var completions: CommandCompletions?
    private var completionsReq: PendingCompletion?
    private var models: ModelCatalog?
    private var modelsReq: Int64?
    private var runs: [CommandRun] = []
    private var runReqs: [Int64: OpenRun] = [:]
    private var runSeq: Int64 = 0
    private var rewoundPrompt: RewoundPrompt?
    private var rewoundSeq: Int64 = 0

    // The model & thinking sheet over `/switch` and `/effort`, for v5 hosts without the `models` feature
    private var pickerReqs: [Int64: PickerQuery] = [:]
    private var pickerModels: [ModelInfo]?
    private var pickerRoles: [RoleModel]?
    private var pickerLevels: [String]?
    private var probedLevels: [String]?
    private var modelSearch = ""

    /// `snapshot-chunk` frames received since the last welcome, acknowledged to v5 hosts (spec 4.4).
    private var snapshotChunks: Int64 = 0

    // Toasts
    private var toasts: [Toast] = []
    private var toastSeq: Int64 = 0

    // Timers
    private var timerSeq: Int64 = 0
    private var timerTokens: [SessionTimer: Int64] = [:]

    // The watched subagent's transcript (`fetch-transcript`, polled by byte offset)
    private var watchedAgent: String?
    private var agentEntries: [JSONObject] = []
    private var agentEntryIds = Set<String>()
    private var agentOffset: Int64 = 0
    private var agentReq: Int64?
    private var agentLoaded = false
    private var agentError: String?
    private var agentItems: [TranscriptItem]?
    private let agentTranscript = TranscriptBuilder()

    // Derived-state caches
    private let transcript = TranscriptBuilder()
    private var committed: TranscriptBuilder.Committed?
    private var items: [TranscriptItem]?
    private var agentInfos: [AgentInfo]?

    init(link: CollabLink, deviceName: String, effects: SessionEffects, clock: @escaping () -> Int64) {
        self.link = link
        self.deviceName = deviceName
        self.effects = effects
        self.clock = clock
    }

    var isTerminal: Bool { phase == .ended || phase == .failed }

    /// True once a welcome and its snapshot completed at least once.
    var hasJoined: Bool { everLive }

    private var canMutate: Bool { phase == .live && welcomed && link.canWrite && !readOnly }

    // MARK: Connection lifecycle

    func start() {
        arm(.welcome, Self.welcomeTimeoutMs)
    }

    /// A new socket is being opened (first connect or retry).
    func onConnecting() {
        nextRetryAtMs = nil
    }

    func onSocketOpen() {
        if isTerminal { return }
        dropConnectionState()
        nextRetryAtMs = nil
        effects.send(GuestFrames.hello(name: deviceName, writeToken: link.writeToken, proto: protocolVersion))
    }

    /// The socket dropped and a retry will follow (spec 2.4/2.6).
    func onSocketLost(_ reason: String) {
        if isTerminal { return }
        dropConnectionState()
        phase = .reconnecting
        statusMessage = reason
    }

    func onRetryScheduled(attempt: Int, atMs: Int64) {
        if isTerminal { return }
        self.attempt = attempt
        nextRetryAtMs = atMs
    }

    func fail(_ message: String) {
        if terminate(.failed, message) { effects.signal(.failed(message: message)) }
    }

    func end(_ reason: String) {
        if terminate(.ended, reason) { effects.signal(.ended(reason: reason)) }
    }

    func onTimer(_ timer: SessionTimer, token: Int64) {
        guard timerTokens[timer] == token else { return }
        timerTokens.removeValue(forKey: timer)
        switch timer {
        case .welcome:
            if !everLive && !welcomed { fail(Self.errWelcomeTimeout) }
        case .snapshot:
            if snapshot != nil { fail(Self.errSnapshotTimeout) }
        case .history:
            if history != nil {
                history = nil
                toast(.warning, "Loading older messages timed out. Try again.")
            }
        case .agentTranscript:
            if agentReq != nil {
                agentReq = nil
                agentError = Self.errAgentTranscriptTimeout
            } else {
                fetchAgentTranscript()
            }
        }
    }

    /// Socket-scoped state that a new connection replaces (spec 2.6 step 2).
    private func dropConnectionState() {
        if agentReq != nil {
            // The reply died with the socket: ask again once reconnected.
            agentReq = nil
            if watchedAgent != nil { arm(.agentTranscript, Self.agentPollMs) }
        }
        welcomed = false
        snapshot = nil
        disarm(.snapshot)
        clearHistoryRequest()
        resetStream()
        dropControlRequests()
    }

    /// Replies to requests sent on a lost socket never arrive; a command may still have run on the host.
    private func dropControlRequests() {
        completionsReq = nil
        modelsReq = nil
        pickerReqs.removeAll()
        if runReqs.isEmpty { return }
        for open in runReqs.values {
            updateRun(open.runId) { run in
                var run = run
                run.status = .failed
                run.error = Self.errRunLost
                return run
            }
        }
        runReqs.removeAll()
    }

    private func terminate(_ to: Phase, _ message: String) -> Bool {
        if isTerminal { return false }
        phase = to
        statusMessage = message
        attempt = 0
        nextRetryAtMs = nil
        welcomed = false
        snapshot = nil
        for timer in SessionTimer.allCases { disarm(timer) }
        clearHistoryRequest()
        resetStream()
        dropControlRequests()
        activeTools.removeAll()
        pending.removeAll()
        awaitingReplay = nil
        invalidateTranscript()
        effects.shutdown()
        return true
    }

    // MARK: Host frames

    func onFrame(_ frame: HostFrame) {
        if isTerminal { return }
        settleReplay(frame)
        switch frame {
        case .welcome(let welcome): onWelcome(welcome)
        case .snapshotChunk(let entries, let final):
            acknowledgeChunk()
            onSnapshotChunk(entries: entries, final: final)
        case .entry(let entry): onEntry(entry)
        case .event(let event): onEvent(event)
        case .stream(let id, let revision, let message): onStream(id: id, revision: revision, message: message)
        case .streamDelta(let id, let previousRevision, let revision, let patch):
            onStreamDelta(id: id, previousRevision: previousRevision, revision: revision, patch: patch)
        case .history(let reqId, let entries, let page, let error): onHistory(reqId: reqId, entries: entries, page: page, error: error)
        case .state(let state): onState(state)
        case .bus(let channel, let data): onBus(channel: channel, data: data)
        case .agents(let list):
            agents = list
            pruneBusMaps()
            agentInfos = nil
        case .uiRequest(let request): onUiRequest(request)
        case .uiRequestEnd(let reqId): onUiRequestEnd(reqId)
        case .commands(let list):
            if welcomed && hostCommands && canWriteLink { commands = list }
        case .commandOutput(let reqId, let text, let delta): onCommandOutput(reqId: reqId, text: text, delta: delta)
        case .commandEnd(let reqId, let status, let message): onCommandEnd(reqId: reqId, status: status, message: message)
        case .completions(let reqId, let items): onCompletions(reqId: reqId, items: items)
        case .models(let reqId, let catalog, let error): onModels(reqId: reqId, catalog: catalog, error: error)
        case .bye(let reason): end(reason)
        case .error(let message):
            if welcomed { toast(.error, message) } else { onJoinRefused(message) }
        case .transcript(let reqId, let text, let newSize, let error):
            onAgentTranscript(reqId: reqId, text: text, newSize: newSize, error: error)
        case .unknown:
            break
        }
    }

    /// Applying `frame` failed: snapshot and stream failures are fatal, others become a toast (collab-web).
    func onApplyError(_ frame: HostFrame) {
        switch frame {
        case .welcome, .snapshotChunk: fail("Could not apply the host's session snapshot")
        case .stream, .streamDelta: fail(Self.errStreamPatch)
        default: toast(.error, "Could not apply an update from the host")
        }
    }

    /// Paged history (and therefore `hasOlder`/`loadOlder`) only exists from v4.
    private var pagedHistory: Bool { GuestFrames.hasPagedHistory(protocolVersion) }

    /// `protocol mismatch: host speaks v(\d+)`: the version, or nil when absent or not a 32-bit int.
    private static func mismatchVersion(_ message: String) -> Int? {
        let marker = "protocol mismatch: host speaks v"
        guard let range = message.range(of: marker) else { return nil }
        let digits = message[range.upperBound...].prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int32(digits).map(Int.init)
    }

    /// An `error` before `welcome` ends the join (spec 4.2), except a protocol mismatch from a host
    /// speaking another supported version: switch to it and rejoin at once.
    private func onJoinRefused(_ message: String) {
        let hostVersion = Self.mismatchVersion(message)
        guard let hostVersion, hostVersion != protocolVersion else {
            fail(message)
            return
        }
        if GuestFrames.supportedVersions.contains(hostVersion) {
            protocolVersion = hostVersion
            dropConnectionState()
            effects.reconnect()
        } else {
            fail(unsupportedVersion(Int64(hostVersion)))
        }
    }

    private func unsupportedVersion(_ hostVersion: Int64) -> String {
        if hostVersion > Int64(GuestFrames.protocolVersion) {
            return "This oms speaks collab v\(hostVersion); update oms remote"
        }
        return "This oms speaks collab v\(hostVersion), which oms remote no longer supports; update oms"
    }

    private func onWelcome(_ frame: HostFrame.Welcome) {
        if let proto = frame.proto, proto != Int64(protocolVersion) {
            fail(unsupportedVersion(proto))
            return
        }
        disarm(.welcome)
        welcomed = true
        header = frame.header
        readOnly = frame.readOnly
        features = frame.features
        hostCommands = GuestFrames.hasCommands(protocolVersion)
        // A v5 host sends a full-control guest its command list right after the welcome; keep the
        // previous list until then so the composer does not flicker on a reconnect.
        if !hostCommands || !canWriteLink { commands = nil }
        if !hasFeature(GuestFrames.featureModels) { models = nil }
        resetPicker()
        completions = nil
        snapshotChunks = 0
        agents = frame.agents
        progress.removeAll()
        lifecycle.removeAll()
        unlistedBusIds = []
        agentInfos = nil
        resetStream()
        activeTools.removeAll()
        clearHistoryRequest()
        // The host replays pending dialogs after every welcome (spec 7.3): keep their ids so the
        // replay does not notify again and requests settled while away are reported resolved.
        if !pending.isEmpty {
            var waiting = awaitingReplay ?? []
            for request in pending where !waiting.contains(request.reqId) { waiting.append(request.reqId) }
            awaitingReplay = waiting
            pending.removeAll()
        }
        // A reconnect that finds the agent idle again still reports the turn that finished meanwhile.
        if let state = frame.state { onState(state) } else { setWorking(false) }
        if frame.entryCount <= 0 {
            hasOlder = frame.history?.beforeId != nil
            window.replace([])
            snapshot = nil
            goLive()
        } else {
            snapshot = PendingSnapshot(total: frame.entryCount, page: frame.history)
            arm(.snapshot, Self.snapshotGapMs)
        }
        invalidateTranscript()
    }

    private func onSnapshotChunk(entries: [JSONObject], final: Bool) {
        guard let pendingSnapshot = snapshot else { return }
        for entry in entries { pendingSnapshot.add(entry) }
        pendingSnapshot.received += Int64(entries.count)
        if !final && pendingSnapshot.received < pendingSnapshot.total {
            arm(.snapshot, Self.snapshotGapMs)
            return
        }
        disarm(.snapshot)
        let merged = pendingSnapshot.entries + pendingSnapshot.live.filter { !pendingSnapshot.ids.contains($0.entryId()) }
        let trimmed = window.replace(merged)
        hasOlder = pendingSnapshot.page?.beforeId != nil || pendingSnapshot.dropped || trimmed
        snapshot = nil
        goLive()
        invalidateTranscript()
    }

    private func goLive() {
        phase = .live
        everLive = true
        attempt = 0
        nextRetryAtMs = nil
        statusMessage = nil
    }

    private func onEntry(_ entry: JSONObject) {
        // The committed row supersedes the finished ghost, even while a snapshot is buffering.
        if ghost?.done == true && entry.isAssistantMessageEntry() {
            ghost = nil
            invalidateTranscript()
        }
        if !welcomed { return }
        if let pendingSnapshot = snapshot {
            let id = entry.entryId()
            if !pendingSnapshot.ids.contains(id) && !pendingSnapshot.live.contains(where: { $0.entryId() == id }) {
                pendingSnapshot.live.append(entry)
            }
            return
        }
        guard let trimmed = window.append(entry) else { return }
        if trimmed { hasOlder = true }
        invalidateTranscript()
    }

    private func onStream(id: Int64, revision: Int64, message: JSONObject) {
        if !welcomed { return }
        let current = ghost
        let continuing = current != nil && current?.done == false && (baseline == nil || baseline?.id == id)
        baseline = StreamBaseline(id: id, revision: revision, message: message)
        ghost = StreamGhost(key: continuing ? current!.key : nextGhostKey(), message: message, done: false)
        items = nil
    }

    private func onStreamDelta(id: Int64, previousRevision: Int64, revision: Int64, patch: JSONObject) {
        if !welcomed { return }
        guard let base = baseline, base.id == id, base.revision == previousRevision, revision > previousRevision else {
            fail(Self.errStreamDesync)
            return
        }
        guard let message = CollabStream.apply(base.message, patch) else {
            fail(Self.errStreamPatch)
            return
        }
        baseline = StreamBaseline(id: id, revision: revision, message: message)
        ghost = StreamGhost(key: ghost?.key ?? nextGhostKey(), message: message, done: false)
        items = nil
    }

    private func resetStream() {
        if baseline == nil && ghost == nil { return }
        baseline = nil
        ghost = nil
        items = nil
    }

    private func nextGhostKey() -> String {
        ghostSeq += 1
        return "stream:\(ghostSeq)"
    }

    private func onEvent(_ event: JSONObject) {
        switch event.str("type") {
        case "message_update":
            // v3 forwards assistant updates as events carrying the whole message so far.
            guard let message = event.obj("message"), message.str("role") == "assistant" else { return }
            let current = ghost
            baseline = nil
            let key = (current.flatMap { $0.done ? nil : $0.key }) ?? nextGhostKey()
            ghost = StreamGhost(key: key, message: message, done: false)
            items = nil
        case "message_start", "message_end":
            guard let message = event.obj("message"), message.str("role") == "assistant" else { return }
            let done = event.str("type") == "message_end"
            baseline = nil
            let key = (done ? ghost?.key : nil) ?? nextGhostKey()
            ghost = StreamGhost(key: key, message: message, done: done)
            items = nil
        case "tool_execution_start":
            guard let id = event.str("toolCallId") else { return }
            activeTools[id] = ActiveTool(toolCallId: id, toolName: event.str("toolName") ?? "tool", args: event["args"], intent: event.str("intent"), partialResult: nil)
            invalidateTranscript()
        case "tool_execution_update":
            guard let id = event.str("toolCallId") else { return }
            let partial = event["partialResult"]
            if var existing = activeTools[id] {
                existing.partialResult = partial
                activeTools[id] = existing
            } else {
                activeTools[id] = ActiveTool(toolCallId: id, toolName: event.str("toolName") ?? "tool", args: event["args"], intent: nil, partialResult: partial)
            }
            invalidateTranscript()
        case "tool_execution_end":
            guard let id = event.str("toolCallId") else { return }
            if activeTools.removeValue(forKey: id) != nil { invalidateTranscript() }
        case "agent_start":
            setWorking(true)
        case "agent_end":
            setWorking(false)
        case "notice":
            guard let message = event.str("message") else { return }
            toast(level(event.str("level")), message)
        case "auto_retry_start":
            let attempt = event.long("attempt").map(String.init) ?? "?"
            let max = event.long("maxAttempts").map(String.init) ?? "?"
            toast(.warning, "retry \(attempt)/\(max): \(event.str("errorMessage") ?? "")")
        case "auto_retry_end":
            if event.bool("success") != true { toast(.error, event.str("finalError") ?? "retry failed") }
        case "auto_compaction_start":
            toast(.info, "compacting context (\(event.str("reason") ?? "auto"))")
        case "auto_compaction_end":
            if event.bool("skipped") != true {
                let error = event.str("errorMessage")
                if event.bool("aborted") == true {
                    toast(.warning, "compaction aborted")
                } else if let error {
                    toast(.error, "compaction failed: \(error)")
                } else {
                    toast(.info, "context compacted")
                }
            }
        default:
            break
        }
    }

    private func setWorking(_ value: Bool) {
        if working == value { return }
        working = value
        invalidateTranscript()
    }

    private func onState(_ next: JSONObject) {
        let wasStreaming = lastStateStreaming
        applyState(next)
        if wasStreaming == true && lastStateStreaming == false {
            effects.signal(.turnFinished(title: UiMappers.title(header, state)))
        }
    }

    /// `state` is authoritative for "working" in both directions (spec 5.6).
    private func applyState(_ next: JSONObject) {
        state = next
        let streaming = next.bool("isStreaming") == true
        lastStateStreaming = streaming
        setWorking(streaming)
        if !streaming {
            if !activeTools.isEmpty {
                activeTools.removeAll()
                invalidateTranscript()
            }
            if ghost?.done == true {
                ghost = nil
                items = nil
            }
        }
    }

    private func onHistory(reqId: Int64, entries: [JSONObject], page: HistoryPage, error: String?) {
        guard let request = history else { return }
        if request.reqId != reqId || !welcomed { return }
        clearHistoryRequest()
        if let error {
            toast(.warning, "Could not load older messages: \(error)")
            return
        }
        // Live trimming moved the window's head: this page no longer joins up with it.
        if window.firstId() != request.cursorId { return }
        let trimmed = window.prepend(entries)
        hasOlder = page.beforeId != nil || trimmed
        invalidateTranscript()
    }

    private func clearHistoryRequest() {
        if history == nil { return }
        history = nil
        disarm(.history)
    }

    private func onBus(channel: String, data: JSONObject) {
        switch channel {
        case "task:subagent:progress":
            if let p = data.obj("progress"), let id = p.str("id") { progress[id] = p }
        case "task:subagent:lifecycle":
            if let id = data.str("id") { lifecycle[id] = data }
        default:
            return
        }
        agentInfos = nil
    }

    /// Drops bus payloads whose agent is missing from two consecutive `agents` frames (spec 5.8).
    private func pruneBusMaps() {
        let listed = Set(agents.compactMap { $0.str("id") })
        let previouslyUnlisted = unlistedBusIds
        var unlisted = Set<String>()
        func prune(_ map: inout LinkedMap<String, JSONObject>) {
            map.removeAll { id, _ in
                if listed.contains(id) { return false }
                if previouslyUnlisted.contains(id) { return true }
                unlisted.insert(id)
                return false
            }
        }
        prune(&progress)
        prune(&lifecycle)
        unlistedBusIds = unlisted
    }

    private func onUiRequest(_ json: JSONObject) {
        if readOnly || !link.canWrite { return }
        guard let request = UiMappers.request(json) else { return }
        if pending.contains(where: { $0.reqId == request.reqId }) { return }
        pending.append(request)
        awaitingReplay?.removeAll { $0 == request.reqId }
        if seenReqIdSet.insert(request.reqId).inserted {
            seenReqIds.append(request.reqId)
            while seenReqIds.count > Self.maxSeenRequests {
                seenReqIdSet.remove(seenReqIds.removeFirst())
            }
            effects.signal(.needsInput(request))
        }
    }

    private func onUiRequestEnd(_ reqId: Int64) {
        let before = pending.count
        pending.removeAll { $0.reqId == reqId }
        var removed = pending.count != before
        if let waiting = awaitingReplay, waiting.contains(reqId) {
            awaitingReplay = waiting.filter { $0 != reqId }
            removed = true
        }
        if removed { effects.signal(.requestResolved(reqId: reqId)) }
    }

    /// The replay burst (stream baseline + ui-requests) ends at the first other frame after the snapshot.
    private func settleReplay(_ frame: HostFrame) {
        guard let waiting = awaitingReplay else { return }
        if !welcomed || snapshot != nil { return }
        switch frame {
        case .welcome, .snapshotChunk, .stream, .streamDelta, .uiRequest, .uiRequestEnd, .commands:
            return
        default:
            break
        }
        awaitingReplay = nil
        for reqId in waiting { effects.signal(.requestResolved(reqId: reqId)) }
    }

    // MARK: User actions

    func sendPrompt(_ text: String) {
        let trimmed = text.ktTrimmed
        if trimmed.isEmpty || !canMutate { return }
        effects.send(GuestFrames.prompt(trimmed))
    }

    func abort() {
        if canMutate { effects.send(GuestFrames.abort()) }
    }

    func respond(reqId: Int64, value: String?) {
        if !canMutate { return }
        let before = pending.count
        pending.removeAll { $0.reqId == reqId }
        if pending.count == before { return }
        effects.send(GuestFrames.uiResponse(reqId: reqId, value: value))
        effects.signal(.requestResolved(reqId: reqId))
    }

    func agentCommand(agentId: String, command: AgentCommand, text: String?) {
        if !canMutate { return }
        let frame: JSONObject
        switch command {
        case .chat:
            guard let body = text?.ktTrimmed, !body.isEmpty else { return }
            frame = GuestFrames.agentCmd("chat", agentId: agentId, text: body)
        case .kill:
            frame = GuestFrames.agentCmd("kill", agentId: agentId, text: nil)
        case .revive:
            frame = GuestFrames.agentCmd("revive", agentId: agentId, text: nil)
        }
        effects.send(frame)
    }

    // MARK: Subagent transcripts

    static let agentPollMs: Int64 = 1_500
    static let agentReplyTimeoutMs: Int64 = 12_000
    /// Newest entries kept for a watched subagent.
    static let agentEntryCap = 800
    static let errAgentTranscriptTimeout = "The computer didn't send this agent's transcript. Try again."
    static let errAgentNoTranscript = "This agent has no transcript to show."

    /// Follow `agentId`'s transcript (nil stops). Reads it from the start, then polls for new lines.
    func watchAgent(_ agentId: String?) {
        if agentId == watchedAgent { return }
        watchedAgent = agentId
        agentEntries = []
        agentEntryIds = []
        agentOffset = 0
        agentReq = nil
        agentLoaded = false
        agentError = nil
        agentItems = nil
        disarm(.agentTranscript)
        guard let agentId else { return }
        if let info = agents.first(where: { $0.str("id") == agentId }), info.bool("hasSessionFile") == false {
            agentLoaded = true
            agentError = Self.errAgentNoTranscript
            return
        }
        fetchAgentTranscript()
    }

    private func fetchAgentTranscript() {
        guard let agentId = watchedAgent, agentReq == nil, agentError == nil else { return }
        guard phase == .live, welcomed else {
            arm(.agentTranscript, Self.agentPollMs)
            return
        }
        let reqId = nextReqId()
        agentReq = reqId
        arm(.agentTranscript, Self.agentReplyTimeoutMs)
        effects.send(GuestFrames.fetchTranscript(reqId: reqId, agentId: agentId, fromByte: agentOffset))
    }

    private func onAgentTranscript(reqId: Int64, text: String, newSize: Int64, error: String?) {
        guard reqId == agentReq else { return }
        agentReq = nil
        disarm(.agentTranscript)
        if let error, !error.isEmpty {
            // Terminal: shown, never hot-retried.
            agentError = error
            agentLoaded = true
            return
        }
        var added = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let entry = JSON.parseObject(String(line)) else { continue }
            let id = entry.entryId()
            if !id.isEmpty && !agentEntryIds.insert(id).inserted { continue }
            agentEntries.append(entry)
            added = true
        }
        if agentEntries.count > Self.agentEntryCap {
            agentEntries.removeFirst(agentEntries.count - Self.agentEntryCap)
        }
        if added { agentItems = nil }
        agentLoaded = true
        let advanced = newSize > agentOffset
        agentOffset = max(agentOffset, newSize)
        if !text.isEmpty && advanced {
            // More may be waiting: keep reading until caught up.
            fetchAgentTranscript()
        } else {
            arm(.agentTranscript, Self.agentPollMs)
        }
    }

    private func agentView() -> AgentTranscriptView? {
        guard let agentId = watchedAgent else { return nil }
        let running = agents.first(where: { $0.str("id") == agentId })?.str("status") == "running"
        let items: [TranscriptItem]
        if let agentItems {
            items = agentItems
        } else {
            items = agentTranscript.committed(agentEntries, active: LinkedMap(), working: running).items
            agentItems = items
        }
        return AgentTranscriptView(agentId: agentId, items: items, loading: !agentLoaded, error: agentError)
    }

    func loadOlder() {
        if !pagedHistory || phase != .live || !welcomed || !hasOlder || history != nil || snapshot != nil { return }
        guard let cursor = window.firstId() else { return }
        let reqId = nextReqId()
        history = PendingHistory(reqId: reqId, cursorId: cursor)
        arm(.history, Self.historyTimeoutMs)
        effects.send(GuestFrames.fetchHistory(reqId: reqId, cursor: .before(cursor)))
    }

    func dismissToast(id: Int64) {
        toasts.removeAll { $0.id == id }
    }

    // MARK: Commands and models

    private func nextReqId() -> Int64 {
        reqSeq += 1
        return reqSeq
    }

    private func hasFeature(_ feature: String) -> Bool { features.contains(feature) }

    /// The link carries a write token and the host did not mark this peer read-only.
    private var canWriteLink: Bool { link.canWrite && !readOnly }

    private var canControl: Bool { canMutate && hostCommands }

    /// v5 hosts release the welcome snapshot in chunks and send more only as earlier ones are
    /// acknowledged; a guest that never acks stalls its own join (spec 4.4). Every chunk counts, an
    /// empty final one included.
    private func acknowledgeChunk() {
        if !welcomed || !GuestFrames.hasSnapshotAck(protocolVersion) { return }
        snapshotChunks += 1
        effects.send(GuestFrames.snapshotAck(chunks: snapshotChunks))
        // The host sends a full-control guest its command list before the first chunk; when none
        // came, it has none to offer (its command sources failed).
        if hostCommands && canWriteLink && commands == nil { commands = [] }
    }

    func loadModels() {
        if !hasFeature(GuestFrames.featureModels) {
            loadPicker()
            return
        }
        if !canMutate || modelsReq != nil { return }
        let reqId = nextReqId()
        modelsReq = reqId
        effects.send(GuestFrames.fetchModels(reqId: reqId))
    }

    /// Only the latest query's answer is kept; a selector never contains a space, so neither does a query.
    func searchModels(_ query: String) {
        let q = query.ktTrimmed
        if !canPickModel || q.contains(" ") || q == modelSearch { return }
        modelSearch = q
        pickerReqs = pickerReqs.filter { !$0.value.isModels }
        askPicker(.models(query: q), "/switch \(q)")
    }

    private func hostOffers(_ name: String) -> Bool {
        commands?.contains { $0.name == name || $0.aliases.contains(name) } == true
    }

    /// The host lets this guest run `/switch`, and has no native catalog to use instead.
    private var canPickModel: Bool { canControl && !hasFeature(GuestFrames.featureModels) && hostOffers("switch") }

    private var canPickThinking: Bool { canControl && !hasFeature(GuestFrames.featureModels) && hostOffers("effort") }

    private func loadPicker() {
        if pickerReqs.values.contains(where: { $0.isRolesOrLevels }) { return }
        if canPickModel {
            pickerReqs = pickerReqs.filter { !$0.value.isModels }
            askPicker(.models(query: modelSearch), "/switch \(modelSearch)")
            askPicker(.roles, "/switch @")
        }
        if canPickThinking {
            askPicker(.levels, "/effort ")
            probeThinking()
        }
    }

    private func askPicker(_ query: PickerQuery, _ text: String) {
        let reqId = nextReqId()
        pickerReqs[reqId] = query
        effects.send(GuestFrames.complete(reqId: reqId, text: text))
    }

    /// Which levels the current model takes; they change with the model, so this repeats after a switch.
    private func probeThinking() {
        if !canPickThinking || pickerReqs.values.contains(where: { $0.isProbe }) { return }
        let reqId = nextReqId()
        pickerReqs[reqId] = .effortProbe(ProbeOutput())
        effects.send(GuestFrames.command(reqId: reqId, text: "/effort"))
    }

    private func resetPicker() {
        pickerReqs.removeAll()
        pickerModels = nil
        pickerRoles = nil
        pickerLevels = nil
        probedLevels = nil
        modelSearch = ""
    }

    private var pickerLoaded: Bool { pickerModels != nil || pickerLevels != nil || probedLevels != nil }

    private func pickerCatalog(_ header: SessionHeaderInfo?) -> ModelCatalog? {
        if !pickerLoaded { return nil }
        return ModelCatalog(
            models: pickerModels ?? [],
            roles: pickerRoles ?? [],
            currentKey: header?.modelId,
            thinkingLevel: header?.thinkingLevel,
            thinkingLevels: probedLevels ?? pickerLevels ?? [],
            searchOnHost: true
        )
    }

    private func onPickerCompletions(_ query: PickerQuery, _ items: [CompletionItem]) {
        switch query {
        case .models(let q):
            if q == modelSearch { pickerModels = items.compactMap(Self.pickerModel) }
        case .roles:
            pickerRoles = items.compactMap(Self.pickerRole)
        case .levels:
            pickerLevels = items.map { $0.value.ktTrimmed }.filter { !$0.isEmpty && !$0.contains(" ") }
        case .effortProbe:
            break
        }
    }

    func runCommand(_ text: String) {
        let command = text.ktTrimmed
        if !canControl || !command.hasPrefix("/") || command.utf16.count < 2 { return }
        let name = String(String(command.dropFirst()).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)[0]).lowercased()
        startRun(command.takeUtf16(Self.maxRunLabel), refreshesModels: Self.modelCommands.contains(name)) {
            GuestFrames.command(reqId: $0, text: command)
        }
    }

    /// Only a command that is still producing output (a streaming `/btw` answer) stops; the host ends it `cancelled`.
    func cancelCommandRun(id: Int64) {
        if !canControl { return }
        guard let reqId = runReqs.first(where: { $0.value.runId == id })?.key else { return }
        effects.send(GuestFrames.commandCancel(reqId: reqId))
    }

    /// Ask for the host's argument completions of a `/name argument-prefix` draft. Only the latest
    /// draft's answer is kept; a draft without an argument clears them.
    func complete(_ text: String) {
        if !canControl { return }
        if !text.hasPrefix("/") || !text.contains(" ") {
            completions = nil
            completionsReq = nil
            return
        }
        if completions?.text == text || completionsReq?.text == text { return }
        let reqId = nextReqId()
        completionsReq = PendingCompletion(reqId: reqId, text: text)
        effects.send(GuestFrames.complete(reqId: reqId, text: text))
    }

    func setModel(provider: String, id: String) {
        if !hasFeature(GuestFrames.featureModels) {
            if !canPickModel { return }
            let model = pickerModels?.first { $0.provider == provider && $0.id == id }
            let selector = model?.selector ?? "\(provider)/\(id)"
            startRun("Model → \(model?.name ?? id)", refreshesModels: true) { GuestFrames.command(reqId: $0, text: "/switch \(selector)") }
            return
        }
        if !canMutate { return }
        let name = models?.models.first { $0.provider == provider && $0.id == id }?.name ?? id
        startRun("Model → \(name)", refreshesModels: true) { GuestFrames.setModel(reqId: $0, provider: provider, id: id) }
    }

    func setThinking(_ level: String) {
        if !hasFeature(GuestFrames.featureModels) {
            let trimmed = level.ktTrimmed
            if !canPickThinking || trimmed.contains(" ") || trimmed.isEmpty { return }
            startRun("Thinking → \(trimmed)", refreshesModels: true) { GuestFrames.command(reqId: $0, text: "/effort \(trimmed)") }
            return
        }
        if !canMutate { return }
        startRun("Thinking → \(level)", refreshesModels: true) { GuestFrames.setThinking(reqId: $0, level: level) }
    }

    func dismissCommandRun(id: Int64) {
        runs.removeAll { $0.id == id && $0.status != .running }
    }

    /// `/rewind <entryId>`: the host refuses it while the agent works; the host then resyncs every guest (spec 5.2a).
    func rewind(entryId: String) {
        let id = entryId.ktTrimmed
        if !canControl || !hostOffers(Self.rewindCommand) || id.isEmpty || id.unicodeScalars.contains(where: { $0.properties.isWhitespace }) {
            return
        }
        startRun("Rewind to an earlier prompt", refreshesModels: false, rewind: true) {
            GuestFrames.command(reqId: $0, text: "/rewind \(id)")
        }
    }

    func consumeRewoundPrompt(id: Int64) {
        if rewoundPrompt?.id == id { rewoundPrompt = nil }
    }

    private func startRun(_ label: String, refreshesModels: Bool, rewind: Bool = false, frame: (Int64) -> JSONObject) {
        let reqId = nextReqId()
        runSeq += 1
        let runId = runSeq
        runs.append(CommandRun(id: runId, label: label, status: .running))
        while runs.count > Self.maxRuns { runs.removeFirst() }
        runReqs[reqId] = OpenRun(runId: runId, refreshesModels: refreshesModels, rewind: rewind)
        effects.send(frame(reqId))
    }

    /// Output blocks are separated by a blank line; a `delta` continues the previous block.
    private func onCommandOutput(reqId: Int64, text: String, delta: Bool) {
        if case .effortProbe(let probe)? = pickerReqs[reqId] {
            if !delta && !probe.text.isEmpty { probe.text += "\n" }
            probe.text += text
            return
        }
        guard let open = runReqs[reqId] else { return }
        if text.isEmpty { return }
        if open.rewind {
            if delta, let block = open.lastBlock {
                open.lastBlock = block + text
            } else {
                open.lastBlock = text
            }
        }
        updateRun(open.runId) { run in
            var run = run
            let output: String
            if let previous = run.output {
                output = delta ? previous + text : previous + "\n\n" + text
            } else {
                output = text
            }
            run.output = output.takeUtf16(Self.maxRunOutput)
            return run
        }
    }

    /// The single terminal reply to `command`, `set-model` and `set-thinking`.
    private func onCommandEnd(reqId: Int64, status: String, message: String?) {
        if case .effortProbe(let probe)? = pickerReqs[reqId] {
            pickerReqs.removeValue(forKey: reqId)
            if status == "done", let levels = Self.parseThinkingLevels(probe.text) { probedLevels = levels }
            return
        }
        guard let open = runReqs.removeValue(forKey: reqId) else { return }
        let detail = message.flatMap { $0.isNotBlank ? $0 : nil }
        updateRun(open.runId) { run in
            var run = run
            switch status {
            // `prompt`: handed to the agent, so it continues in the transcript.
            case "done", "prompt":
                run.status = .done
            case "cancelled":
                run.status = .failed
                run.error = detail ?? "Cancelled"
            default:
                run.status = .failed
                run.error = detail ?? Self.errRunFailed
            }
            return run
        }
        if open.rewind && status == "done", let prompt = open.lastBlock {
            rewoundSeq += 1
            rewoundPrompt = RewoundPrompt(id: rewoundSeq, text: prompt)
        }
        // The catalog's current model and its thinking levels may have changed.
        if open.refreshesModels && models != nil { loadModels() }
        if open.refreshesModels && pickerLoaded { probeThinking() }
    }

    private func onCompletions(reqId: Int64, items: [CompletionItem]) {
        if let picker = pickerReqs.removeValue(forKey: reqId) {
            onPickerCompletions(picker, items)
            return
        }
        guard let request = completionsReq, request.reqId == reqId else { return }
        completionsReq = nil
        completions = CommandCompletions(text: request.text, items: items)
    }

    private func onModels(reqId: Int64, catalog: ModelCatalog, error: String?) {
        if reqId != modelsReq { return }
        modelsReq = nil
        if let error {
            toast(.warning, "Could not load the host's models: \(error)")
            return
        }
        models = catalog
    }

    private func updateRun(_ runId: Int64, _ change: (CommandRun) -> CommandRun) {
        if let index = runs.firstIndex(where: { $0.id == runId }) { runs[index] = change(runs[index]) }
    }

    private func toast(_ level: ToastLevel, _ text: String) {
        toastSeq += 1
        toasts.append(Toast(id: toastSeq, level: level, text: text, atMs: clock()))
        while toasts.count > Self.maxToasts { toasts.removeFirst() }
    }

    private func level(_ value: String?) -> ToastLevel {
        switch value {
        case "warning": return .warning
        case "error": return .error
        default: return .info
        }
    }

    // MARK: Timers

    private func arm(_ timer: SessionTimer, _ delayMs: Int64) {
        timerSeq += 1
        let token = timerSeq
        timerTokens[timer] = token
        effects.schedule(timer, token: token, delayMs: delayMs)
    }

    private func disarm(_ timer: SessionTimer) {
        if timerTokens.removeValue(forKey: timer) != nil { effects.cancel(timer) }
    }

    // MARK: UI state

    func uiState() -> SessionUiState {
        let headerInfo = UiMappers.header(header, state, working: working)
        let native = hasFeature(GuestFrames.featureModels)
        let agentList: [AgentInfo]
        if let cached = agentInfos {
            agentList = cached
        } else {
            let progressMap = progress
            agentList = agents.compactMap { UiMappers.agent($0, progress: { progressMap[$0] }) }
            agentInfos = agentList
        }
        return SessionUiState(
            connection: ConnectionStatus(
                phase: phase,
                attempt: phase == .reconnecting ? attempt : 0,
                nextRetryAtMs: phase == .reconnecting ? nextRetryAtMs : nil,
                message: statusMessage
            ),
            hostLabel: "\(link.relayHost) · \(link.roomId.takeUtf16(6))…",
            readOnly: readOnly || !link.canWrite,
            header: headerInfo,
            items: transcriptItems(),
            hasOlder: hasOlder && pagedHistory,
            loadingOlder: history != nil,
            pending: pending,
            agents: agentList,
            toasts: toasts,
            controls: HostControls(
                commands: hostCommands,
                models: native,
                modelPicker: native || (hostCommands && canWriteLink && (hostOffers("switch") || hostOffers("effort"))),
                rewind: hostCommands && canWriteLink && hostOffers(Self.rewindCommand)
            ),
            commands: commands,
            completions: completions,
            models: native ? models : pickerCatalog(headerInfo),
            loadingModels: modelsReq != nil || pickerReqs.values.contains { $0.isModels || $0.isRolesOrLevels },
            commandRuns: runs,
            rewoundPrompt: rewoundPrompt,
            agentView: agentView()
        )
    }

    private func invalidateTranscript() {
        committed = nil
        items = nil
    }

    private func transcriptItems() -> [TranscriptItem] {
        if let items { return items }
        let base: TranscriptBuilder.Committed
        if let committed {
            base = committed
        } else {
            base = transcript.committed(window.entries, active: activeTools, working: working)
            committed = base
        }
        let live = transcript.live(base, ghost: ghost, active: activeTools, working: working)
        let result = live.isEmpty ? base.items : base.items + live
        items = result
        return result
    }

    // MARK: Constants

    static let welcomeTimeoutMs: Int64 = 30_000
    static let snapshotGapMs: Int64 = 30_000
    static let historyTimeoutMs: Int64 = 10_000
    static let maxToasts = 50
    static let maxRuns = 20

    /// The host's rewind builtin; guests type it as its alias `/rewind`.
    private static let rewindCommand = "branch"
    private static let maxRunLabel = 80

    /// Characters of output kept per run; the host already bounds each frame.
    private static let maxRunOutput = 256 * 1024

    /// Thinking selectors a role may carry as a `:level` suffix (`provider/id:high`).
    private static let roleLevels: Set<String> = ["off", "minimal", "low", "medium", "high", "xhigh", "max", "auto"]

    /// A `/switch` completion: `value` is the selector (`provider/id`), the description the model name.
    static func pickerModel(_ item: CompletionItem) -> ModelInfo? {
        let selector = item.value.ktTrimmed
        if selector.isEmpty || selector.contains(" ") { return nil }
        var provider = ""
        var id = selector
        if let slash = selector.firstIndex(of: "/"), slash > selector.startIndex {
            provider = String(selector[..<slash])
            id = String(selector[selector.index(after: slash)...])
        }
        let description = item.description?.ktTrimmed
        let name = (description?.isEmpty == false ? description : nil) ?? item.label
        return ModelInfo(provider: provider, id: id, name: name, reasoning: false, selector: selector)
    }

    /// A `/switch @` completion: the label is `@role`, the description the configured `provider/id[:level]`.
    static func pickerRole(_ item: CompletionItem) -> RoleModel? {
        var role = item.label.ktTrimmed
        if role.hasPrefix("@") { role.removeFirst() }
        if role.isEmpty { return nil }
        var configured = item.description?.ktTrimmed ?? ""
        var level: String?
        if let colon = configured.lastIndex(of: ":"), colon > configured.startIndex {
            let suffix = String(configured[configured.index(after: colon)...])
            if roleLevels.contains(suffix) {
                level = suffix
                configured = String(configured[..<colon])
            }
        }
        guard let slash = configured.firstIndex(of: "/"), slash > configured.startIndex,
              configured.index(after: slash) < configured.endIndex else { return nil }
        return RoleModel(
            role: role,
            provider: String(configured[..<slash]),
            id: String(configured[configured.index(after: slash)...]),
            thinkingLevel: level
        )
    }

    /// A bare `/effort` prints `Thinking: <level>` and `Available: a, b, c`, or says the model has no
    /// adjustable thinking level. Nil when the output is neither, so the full level list stays.
    static func parseThinkingLevels(_ output: String) -> [String]? {
        for line in output.ktLines {
            let text = line.ktTrimmed
            if !text.hasPrefix("Available:") { continue }
            return text.dropFirst("Available:".count).split(separator: ",", omittingEmptySubsequences: false).map { part in
                var item = Substring(part.trimmingCharacters(in: .whitespacesAndNewlines))
                while item.hasPrefix("`") { item = item.dropFirst() }
                while item.hasSuffix("`") { item = item.dropLast() }
                return String(item)
            }.filter { !$0.isEmpty }
        }
        return output.contains("no adjustable thinking level") ? [] : nil
    }

    /// Commands after which the model catalog (current model, thinking levels) is reloaded.
    private static let modelCommands: Set<String> = ["model", "models", "switch", "effort", "modelpreset", "fast", "slow"]

    static let errRunLost = "Connection lost before the host answered; it may still have run"
    static let errRunFailed = "The host could not run it"
    private static let maxSeenRequests = 1024

    static let errWelcomeTimeout = "Timed out waiting for the host's welcome"
    static let errSnapshotTimeout = "Timed out waiting for the host's session snapshot"
    static let errStreamDesync = "Assistant stream lost synchronization. Rejoin the session to restore the current response."
    static let errStreamPatch = "Assistant stream patch could not be decoded. Rejoin the session to restore the current response."
}
