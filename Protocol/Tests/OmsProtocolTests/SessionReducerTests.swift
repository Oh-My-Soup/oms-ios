import Foundation
import XCTest
@testable import OmsProtocol

final class SessionReducerTests: XCTestCase {
    private var effects = RecordingEffects()

    override func setUp() {
        super.setUp()
        effects = RecordingEffects()
    }

    private func reducer(writable: Bool = true) -> SessionReducer {
        let r = SessionReducer(link: Fixtures.link(writable: writable), deviceName: "pixel", effects: effects, clock: { 1_000 })
        r.start()
        r.onSocketOpen()
        return r
    }

    private func welcome(entryCount: Int, beforeId: String? = nil, readOnly: Bool = false, streaming: Bool = false) -> String {
        let before = beforeId.map { "\"\($0)\"" } ?? "null"
        let history = #"{"beforeId":\#(before),"afterId":null,"total":\#(entryCount + 10)}"#
        let ro = readOnly ? #","readOnly":true"# : ""
        return #"{"t":"welcome","proto":5,"header":{"type":"session","id":"s1","title":"Fix login","cwd":"/home/u/proj"},"#
            + #""state":\#(state(streaming)),"agents":[],"entryCount":\#(entryCount)\#(ro),"history":\#(history)}"#
    }

    private func state(_ streaming: Bool) -> String {
        #"{"isStreaming":\#(streaming),"isAborting":false,"queuedMessageCount":0,"sessionName":"s","cwd":"/home/u/proj","#
            + #""model":{"id":"claude-x","name":"Claude X","provider":"anthropic","contextWindow":200000},"thinkingLevel":"high","#
            + #""contextUsage":{"tokens":50000,"contextWindow":200000,"percent":25},"participants":[{"name":"alice","role":"host"}]}"#
    }

    private func chunk(_ final: Bool, _ entries: String...) -> String { chunk(final, entries) }

    private func chunk(_ final: Bool, _ entries: [String]) -> String {
        #"{"t":"snapshot-chunk","entries":[\#(entries.joined(separator: ","))],"final":\#(final)}"#
    }

    private func user(_ id: String, _ text: String) -> String {
        #"{"type":"message","id":"\#(id)","parentId":null,"timestamp":"t","message":{"role":"user","content":"\#(text)"}}"#
    }

    private func assistant(_ id: String, _ content: String, stop: String = "stop") -> String {
        #"{"type":"message","id":"\#(id)","parentId":null,"timestamp":"t","message":{"role":"assistant","content":\#(content),"stopReason":"\#(stop)"}}"#
    }

    private func entryFrame(_ entry: String) -> String { #"{"t":"entry","entry":\#(entry)}"# }

    private func event(_ json: String) -> String { #"{"t":"event","event":\#(json)}"# }

    private func uiRequest(
        _ reqId: Int,
        title: String = "Allow tool: bash\nReason: runs tests",
        options: String = #"["Approve","Approve bash for this session","Deny"]"#
    ) -> String {
        #"{"t":"ui-request","request":{"reqId":\#(reqId),"kind":"select","title":\#(JSON.encode(.string(title))),"options":\#(options)}}"#
    }

    private func keys(_ r: SessionReducer) -> [String] { r.uiState().items.map(\.key) }

    private func v3Welcome(entryCount: Int) -> String {
        #"{"t":"welcome","proto":3,"header":{"type":"session","id":"s1","title":"Fix login"},"state":\#(state(true)),"agents":[],"entryCount":\#(entryCount)}"#
    }

    private func requestResolved(_ signals: [SessionSignal]) -> [Int64] {
        signals.compactMap { if case .requestResolved(let id) = $0 { return id } else { return nil } }
    }

    private func needsInput(_ signals: [SessionSignal]) -> [Int64] {
        signals.compactMap { if case .needsInput(let request) = $0 { return request.reqId } else { return nil } }
    }

    private func assistantItem(_ item: TranscriptItem?, file: StaticString = #filePath, line: UInt = #line) -> AssistantItem? {
        guard case .assistant(let value)? = item else {
            XCTFail("not an assistant row: \(String(describing: item))", file: file, line: line)
            return nil
        }
        return value
    }

    private func toolCall(_ item: TranscriptItem?, file: StaticString = #filePath, line: UInt = #line) -> ToolCallView? {
        guard case .tool(_, let call)? = item else {
            XCTFail("not a tool row: \(String(describing: item))", file: file, line: line)
            return nil
        }
        return call
    }

    private func toolBlock(_ block: AssistantBlock, file: StaticString = #filePath, line: UInt = #line) -> ToolCallView? {
        guard case .tool(let call) = block else {
            XCTFail("not a tool block: \(block)", file: file, line: line)
            return nil
        }
        return call
    }

    private func sent(_ type: String) -> [JSONObject] { effects.sent.filter { $0.str("t") == type } }

    private func acks() -> [Int64?] { sent("snapshot-ack").map { $0.long("chunks") } }

    func testSnapshotRendersRowsWithToolFoldingAndMarkers() throws {
        let r = reducer()
        let bashArgs = #"{"command":"bun test\n--watch","i":"run the suite"}"#
        r.feed(
            welcome(entryCount: 12, beforeId: "e1"),
            chunk(
                false,
                user("e1", "hello"),
                #"{"type":"custom_message","id":"e2","customType":"collab-prompt","content":"run tests","display":true,"details":{"from":"Pixel"}}"#,
                assistant(
                    "e3",
                    #"[{"type":"thinking","thinking":"plan"},{"type":"text","text":"Running"},"#
                        + #"{"type":"toolCall","id":"c1","name":"bash","arguments":\#(bashArgs)},"#
                        + #"{"type":"toolCall","id":"c2","name":"read","arguments":{"path":"src/a.ts"}}]"#,
                    stop: "toolUse"
                ),
                #"{"type":"message","id":"e4","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"ok"}],"isError":false}}"#,
                #"{"type":"message","id":"e5","message":{"role":"toolResult","toolCallId":"cX","toolName":"grep","content":[{"type":"text","text":"match"},"…[3 items elided for collab session]"],"isError":true}}"#,
                #"{"type":"compaction","id":"e6","summary":"s","firstKeptEntryId":"e1","tokensBefore":12345}"#
            ),
            chunk(
                true,
                #"{"type":"model_change","id":"e7","model":"anthropic/claude-x"}"#,
                #"{"type":"thinking_level_change","id":"e8","thinkingLevel":null}"#,
                #"{"type":"custom_message","id":"e9","customType":"hidden","content":"x","display":false}"#,
                #"{"type":"custom_message","id":"e10","customType":"note","content":[{"type":"text","text":"hi"}],"display":true}"#,
                #"{"type":"label","id":"e11"}"#,
                #"{"type":"message","id":"e12","message":{"role":"developer","content":"sys"}}"#
            )
        )
        let ui = r.uiState()
        XCTAssertEqual(.live, ui.connection.phase)
        XCTAssertTrue(ui.hasOlder)
        XCTAssertEqual("Fix login", ui.header?.title)
        XCTAssertEqual("anthropic/claude-x", ui.header?.modelId)
        XCTAssertEqual(["e1", "e2", "e3", "e5", "e6", "e7", "e8", "e10"], ui.items.map(\.key))

        XCTAssertEqual(.user(UserItem(key: "e1", text: "hello")), ui.items[0])
        XCTAssertEqual(.user(UserItem(key: "e2", text: "run tests", from: "Pixel")), ui.items[1])

        let turn = try XCTUnwrap(assistantItem(ui.items[2]))
        XCTAssertEqual([.thinking(text: "plan"), .text(markdown: "Running")], Array(turn.blocks.prefix(2)))
        let bash = try XCTUnwrap(toolBlock(turn.blocks[2]))
        XCTAssertEqual("run the suite", bash.intent)
        XCTAssertEqual("bun test", bash.summary)
        XCTAssertEqual(Fixtures.json(#"{"command":"bun test\n--watch"}"#), Fixtures.json(bash.argsJson))
        XCTAssertEqual(.done, bash.status)
        XCTAssertEqual("ok", bash.output)
        let read = try XCTUnwrap(toolBlock(turn.blocks[3]))
        XCTAssertEqual("src/a.ts", read.summary)
        XCTAssertTrue(read.resultMissing, "a committed call without result while idle is 'not on this page'")

        let orphan = try XCTUnwrap(toolCall(ui.items[3]))
        XCTAssertEqual("grep", orphan.name)
        XCTAssertEqual(.error, orphan.status)
        XCTAssertEqual("match\n…[3 items elided for collab session]", orphan.output)

        XCTAssertEqual(.marker(key: "e6", kind: .compaction, text: "context compacted · 12.3k tokens"), ui.items[4])
        XCTAssertEqual(.marker(key: "e7", kind: .modelChange, text: "model → anthropic/claude-x"), ui.items[5])
        XCTAssertEqual(.marker(key: "e8", kind: .thinkingChange, text: "thinking → off"), ui.items[6])
        XCTAssertEqual(.custom(key: "e10", customType: "note", text: "hi"), ui.items[7])
    }

    func testLiveEntriesDuringSnapshotAreMergedOnceAfterIt() {
        let r = reducer()
        r.feed(welcome(entryCount: 2), chunk(false, user("e1", "a")))
        XCTAssertEqual(.connecting, r.uiState().connection.phase)
        r.feed(entryFrame(user("e2", "b")), entryFrame(user("e3", "c")), chunk(true, user("e2", "b")))
        XCTAssertEqual(.live, r.uiState().connection.phase)
        XCTAssertEqual(["e1", "e2", "e3"], keys(r))
        r.feed(entryFrame(user("e3", "c")))
        XCTAssertEqual(["e1", "e2", "e3"], keys(r))
    }

    func testStreamGhostIsReplacedByTheCommittedEntry() throws {
        let r = reducer()
        r.feed(welcome(entryCount: 1, streaming: true), chunk(true, user("e1", "hi")))
        r.feed(event(#"{"type":"message_start","message":{"role":"assistant","content":[]}}"#))
        r.feed(#"{"t":"stream","id":1,"revision":0,"message":{"role":"assistant","content":[{"type":"text","text":"Hel"}]}}"#)
        let ghostKey = keys(r).last!
        XCTAssertEqual(["e1", ghostKey], keys(r))

        r.feed(
            #"{"t":"stream-delta","id":1,"previousRevision":0,"revision":1,"patch":{"metadata":{"role":"assistant"},"contentLength":1,"#
                + #""changes":[{"index":0,"kind":"append","field":"text","offset":3,"text":"lo","properties":{"type":"text"}}]}}"#
        )
        let ghost = try XCTUnwrap(assistantItem(r.uiState().items.last))
        XCTAssertEqual(ghostKey, ghost.key)
        XCTAssertTrue(ghost.streaming)
        XCTAssertEqual([.text(markdown: "Hello")], ghost.blocks)

        r.feed(event(#"{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"Hello"}],"stopReason":"stop"}}"#))
        XCTAssertEqual(["e1", ghostKey], keys(r), "the finished ghost stays until its entry lands")

        r.feed(entryFrame(assistant("e2", #"[{"type":"text","text":"Hello"}]"#)))
        XCTAssertEqual(["e1", "e2"], keys(r))
        XCTAssertFalse(try XCTUnwrap(assistantItem(r.uiState().items.last)).streaming)
    }

    func testStreamDeltaWithoutMatchingBaselineFailsTheSession() {
        let r = reducer()
        r.feed(welcome(entryCount: 0))
        r.feed(#"{"t":"stream","id":1,"revision":0,"message":{"role":"assistant","content":[]}}"#)
        r.feed(#"{"t":"stream-delta","id":1,"previousRevision":2,"revision":3,"patch":{"metadata":{},"contentLength":0,"changes":[]}}"#)
        XCTAssertEqual(.failed, r.uiState().connection.phase)
        let failures = effects.signals.compactMap { if case .failed(let message) = $0 { return message } else { return nil } }
        XCTAssertEqual(1, failures.count)
        XCTAssertTrue(failures.first?.lowercased().contains("rejoin") == true)
        XCTAssertTrue(effects.didShutdown)
    }

    func testRunningToolsShowPartialOutputAndUnreferencedOnesTrailTheTranscript() throws {
        let r = reducer()
        r.feed(welcome(entryCount: 0, streaming: true))
        r.feed(event(#"{"type":"tool_execution_start","toolCallId":"t9","toolName":"bash","args":{"command":"ls"},"intent":"list"}"#))
        r.feed(event(#"{"type":"tool_execution_update","toolCallId":"t9","toolName":"bash","args":{},"partialResult":{"content":[{"type":"text","text":"a.txt"}]}}"#))
        let items = r.uiState().items
        XCTAssertEqual(1, items.count)
        let tail = try XCTUnwrap(toolCall(items.first))
        XCTAssertEqual(.running, tail.status)
        XCTAssertEqual("a.txt", tail.output)
        XCTAssertEqual("list", tail.intent)
        r.feed(event(#"{"type":"tool_execution_end","toolCallId":"t9","toolName":"bash","result":{"content":[]}}"#))
        XCTAssertTrue(r.uiState().items.isEmpty)
    }

    func testApprovalRequestIsAnsweredAndRemovedLocally() {
        let r = reducer()
        r.feed(welcome(entryCount: 0), uiRequest(9))
        XCTAssertEqual(1, r.uiState().pending.count)
        let request = r.uiState().pending[0]
        XCTAssertEqual("bash", request.approvalTool)
        XCTAssertEqual("Approve", request.approveOnceLabel)
        XCTAssertEqual(.needsInput(request), effects.signals.last)

        r.respond(reqId: 9, value: "Approve")
        XCTAssertTrue(r.uiState().pending.isEmpty)
        XCTAssertEqual(Fixtures.json(#"{"t":"ui-response","reqId":9,"value":"Approve"}"#), effects.sent.last)

        r.feed(uiRequest(10))
        r.respond(reqId: 10, value: nil)
        XCTAssertEqual(Fixtures.json(#"{"t":"ui-response","reqId":10}"#), effects.sent.last)

        r.feed(uiRequest(11))
        r.feed(#"{"t":"ui-request-end","reqId":11}"#)
        XCTAssertTrue(r.uiState().pending.isEmpty)
        XCTAssertEqual(.requestResolved(reqId: 11), effects.signals.last)
    }

    func testReplayedRequestsAfterReconnectDoNotNotifyAgain() {
        let r = reducer()
        r.feed(welcome(entryCount: 0), uiRequest(5), uiRequest(7))
        r.onSocketLost("connection lost")
        r.onSocketOpen()
        r.feed(welcome(entryCount: 0), uiRequest(5), uiRequest(6))
        XCTAssertEqual([5, 6], r.uiState().pending.map(\.reqId))
        XCTAssertEqual([5, 7, 6], needsInput(effects.signals))
        // Request 7 was settled while we were away: the replay burst ends without it.
        r.feed(#"{"t":"state","state":\#(state(false))}"#)
        XCTAssertEqual([7], requestResolved(effects.signals))
    }

    func testHistoryPagePrependsOlderEntries() {
        let r = reducer()
        r.feed(welcome(entryCount: 2, beforeId: "e3"), chunk(true, user("e3", "c"), user("e4", "d")))
        XCTAssertTrue(r.uiState().hasOlder)
        r.loadOlder()
        r.loadOlder()
        XCTAssertEqual([Fixtures.json(#"{"t":"fetch-history","reqId":1,"cursor":{"kind":"before","id":"e3"}}"#)], sent("fetch-history"))
        XCTAssertTrue(r.uiState().loadingOlder)

        r.feed(#"{"t":"history","reqId":1,"entries":[\#(user("e1", "a")),\#(user("e2", "b"))],"page":{"beforeId":null,"afterId":"e2","total":4}}"#)
        let ui = r.uiState()
        XCTAssertEqual(["e1", "e2", "e3", "e4"], ui.items.map(\.key))
        XCTAssertFalse(ui.hasOlder)
        XCTAssertFalse(ui.loadingOlder)
        r.loadOlder()
        XCTAssertEqual(1, sent("fetch-history").count)
    }

    func testMutationsNeedALiveWritableSession() {
        let viewOnly = reducer(writable: false)
        viewOnly.sendPrompt("hi")
        viewOnly.feed(welcome(entryCount: 0, readOnly: true), uiRequest(1))
        viewOnly.sendPrompt("hi")
        viewOnly.abort()
        viewOnly.agentCommand(agentId: "0-Explore", command: .kill, text: nil)
        XCTAssertTrue(viewOnly.uiState().readOnly)
        XCTAssertTrue(viewOnly.uiState().pending.isEmpty)
        XCTAssertEqual(["hello"], effects.sent.map { $0.str("t") })

        effects.sent.removeAll()
        let writable = reducer()
        writable.sendPrompt("too early")
        writable.feed(welcome(entryCount: 0))
        writable.sendPrompt("   ")
        writable.sendPrompt("  run tests  ")
        writable.agentCommand(agentId: "0-Explore", command: .chat, text: "focus")
        XCTAssertEqual(
            [
                Fixtures.json(#"{"t":"hello","proto":5,"name":"pixel","history":"paged","writeToken":"oKGio6SlpqeoqaqrrK2urw"}"#),
                Fixtures.json(#"{"t":"prompt","text":"run tests"}"#),
                Fixtures.json(#"{"t":"agent-cmd","cmd":"chat","agentId":"0-Explore","text":"focus"}"#),
            ],
            effects.sent
        )
    }

    func testErrorBeforeWelcomeIsFatalAndAfterWelcomeIsAToast() {
        let early = reducer()
        early.feed(#"{"t":"error","message":"Session transition in progress; join again when it completes"}"#)
        XCTAssertEqual(.failed, early.uiState().connection.phase)
        XCTAssertEqual("Session transition in progress; join again when it completes", early.uiState().connection.message)

        let live = SessionReducer(link: Fixtures.link(), deviceName: "pixel", effects: RecordingEffects(), clock: { 1_000 })
        live.onSocketOpen()
        live.feed(welcome(entryCount: 0), #"{"t":"error","message":"prompt failed: busy"}"#)
        XCTAssertEqual(.live, live.uiState().connection.phase)
        let toasts = live.uiState().toasts
        XCTAssertEqual(1, toasts.count)
        XCTAssertEqual(.error, toasts.first?.level)
        XCTAssertEqual("prompt failed: busy", toasts.first?.text)
    }

    func testToastsAreCappedAndDismissable() {
        let r = reducer()
        r.feed(welcome(entryCount: 0))
        for i in 0..<55 { r.feed(event(#"{"type":"notice","level":"warning","message":"n\#(i)"}"#)) }
        r.feed(event(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"delayMs":1000,"errorMessage":"overloaded"}"#))
        let toasts = r.uiState().toasts
        XCTAssertEqual(50, toasts.count)
        XCTAssertEqual("n6", toasts.first?.text)
        XCTAssertEqual("retry 1/3: overloaded", toasts.last?.text)
        r.dismissToast(id: toasts.first!.id)
        XCTAssertEqual("n7", r.uiState().toasts.first?.text)
    }

    func testTurnFinishedAndByeSignals() {
        let r = reducer()
        r.feed(welcome(entryCount: 0, streaming: true))
        r.feed(#"{"t":"state","state":\#(state(false))}"#)
        XCTAssertEqual(.turnFinished(title: "Fix login"), effects.signals.last)
        XCTAssertFalse(r.uiState().header?.isStreaming ?? true)

        r.feed(#"{"t":"bye","reason":"host stopped"}"#)
        XCTAssertEqual(.ended, r.uiState().connection.phase)
        XCTAssertEqual(.ended(reason: "host stopped"), effects.signals.last)
        XCTAssertTrue(effects.didShutdown)
    }

    func testAgentProgressMergesAndIsPrunedAfterTwoUnlistedRosters() {
        let r = reducer()
        r.feed(welcome(entryCount: 0))
        let roster = #"{"t":"agents","agents":[{"id":"0-Explore","displayName":"Explore","kind":"sub","parentId":"Main","status":"running","hasSessionFile":true,"createdAt":1,"lastActivity":2}]}"#
        let progress = #"{"t":"bus","channel":"task:subagent:progress","data":{"index":0,"agent":"Explore","task":"scan","progress":"#
            + #"{"index":0,"id":"0-Explore","agent":"Explore","status":"running","task":"scan","currentTool":"grep","recentTools":[],"recentOutput":["found 3"],"toolCount":4,"requests":2,"tokens":900,"cost":0.01,"durationMs":1200}}}"#
        r.feed(roster, progress)
        XCTAssertEqual(1, r.uiState().agents.count)
        let agent = r.uiState().agents[0]
        XCTAssertEqual("grep", agent.progress?.currentTool)
        XCTAssertEqual(["found 3"], agent.progress?.recentOutput)

        r.feed(#"{"t":"agents","agents":[]}"#, roster)
        XCTAssertEqual(4, r.uiState().agents.first?.progress?.toolCount, "one unlisted roster keeps progress")
        r.feed(#"{"t":"agents","agents":[]}"#, #"{"t":"agents","agents":[]}"#, roster)
        XCTAssertEqual(1, r.uiState().agents.count)
        XCTAssertNil(r.uiState().agents.first?.progress, "two consecutive unlisted rosters prune it")
    }

    func testWatchedSubagentTranscriptIsReadByOffsetAndPolled() throws {
        let r = reducer()
        r.feed(welcome(entryCount: 0), chunk(true))
        r.feed(#"{"t":"agents","agents":[{"id":"0-Explore","displayName":"Explore","kind":"sub","status":"running","hasSessionFile":true}]}"#)
        r.watchAgent("0-Explore")
        let first = try XCTUnwrap(sent("fetch-transcript").last)
        XCTAssertEqual("0-Explore", first.str("agentId"))
        XCTAssertEqual(0, first.long("fromByte"))
        XCTAssertEqual(true, r.uiState().agentView?.loading)

        let lines = #"{"type":"session","id":"s"}"# + "\n" + user("u1", "scan the repo") + "\n"
            + assistant("a1", #"[{"type":"text","text":"Found 3 callers."}]"#) + "\n"
        r.feed(#"{"t":"transcript","reqId":\#(first.long("reqId")!),"text":\#(JSON.encode(.string(lines))),"newSize":300}"#)
        let view = try XCTUnwrap(r.uiState().agentView)
        XCTAssertFalse(view.loading)
        XCTAssertEqual(["u1", "a1"], view.items.map(\.key))
        // Text came back, so it reads on from the new offset right away.
        let next = try XCTUnwrap(sent("fetch-transcript").last)
        XCTAssertEqual(300, next.long("fromByte"))

        // Caught up: an empty read arms the poll timer instead of reading again.
        let count = sent("fetch-transcript").count
        r.feed(#"{"t":"transcript","reqId":\#(next.long("reqId")!),"text":"","newSize":300}"#)
        XCTAssertEqual(count, sent("fetch-transcript").count)
        XCTAssertNotNil(effects.timers[.agentTranscript])

        r.watchAgent(nil)
        XCTAssertNil(r.uiState().agentView)
    }

    func testSubagentTranscriptErrorIsShownAndNotRetried() throws {
        let r = reducer()
        r.feed(welcome(entryCount: 0), chunk(true))
        r.watchAgent("1-Docs")
        let request = try XCTUnwrap(sent("fetch-transcript").last)
        r.feed(#"{"t":"transcript","reqId":\#(request.long("reqId")!),"text":"","newSize":0,"error":"no such agent"}"#)
        XCTAssertEqual("no such agent", r.uiState().agentView?.error)
        XCTAssertNil(effects.timers[.agentTranscript])
    }

    func testV3HostMismatchSwitchesTheSessionToV3AndRejoins() {
        let r = reducer()
        r.downgrade(to: 3)
        XCTAssertEqual(1, effects.reconnects)
        XCTAssertEqual(.connecting, r.uiState().connection.phase)
        XCTAssertTrue(effects.signals.isEmpty, "a supported mismatch is not a failure")
        XCTAssertEqual(Fixtures.json(#"{"t":"hello","proto":3,"name":"pixel","writeToken":"oKGio6SlpqeoqaqrrK2urw"}"#), effects.sent.last)
        r.feed(v3Welcome(entryCount: 0))
        XCTAssertEqual(.live, r.uiState().connection.phase)
        // Later reconnects of this session keep speaking v3.
        r.onSocketLost("connection lost")
        r.onSocketOpen()
        XCTAssertEqual(3, effects.sent.last?.long("proto"))
    }

    func testUnsupportedHostVersionIsFatal() {
        let r = reducer()
        r.feed(#"{"t":"error","message":"protocol mismatch: host speaks v6, guest sent v5"}"#)
        XCTAssertEqual(.failed, r.uiState().connection.phase)
        XCTAssertEqual("This oms speaks collab v6; update oms remote", r.uiState().connection.message)
        XCTAssertEqual(0, effects.reconnects)
    }

    func testV3MessageUpdatesBuildTheGhostUntilTheEntryLands() throws {
        let r = reducer()
        r.downgrade(to: 3)
        r.feed(v3Welcome(entryCount: 1), chunk(true, user("e1", "hi")))
        r.feed(event(#"{"type":"message_start","message":{"role":"assistant","content":[]}}"#))
        r.feed(event(#"{"type":"message_update","message":{"role":"assistant","content":[{"type":"text","text":"Hel"}]}}"#))
        let ghostKey = keys(r).last!
        r.feed(event(#"{"type":"message_update","message":{"role":"assistant","content":[{"type":"text","text":"Hello"}]}}"#))
        let ghost = try XCTUnwrap(assistantItem(r.uiState().items.last))
        XCTAssertEqual(["e1", ghostKey], keys(r))
        XCTAssertTrue(ghost.streaming)
        XCTAssertEqual([.text(markdown: "Hello")], ghost.blocks)

        r.feed(event(#"{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"Hello"}],"stopReason":"stop"}}"#))
        r.feed(entryFrame(assistant("e2", #"[{"type":"text","text":"Hello"}]"#)))
        XCTAssertEqual(["e1", "e2"], keys(r))
    }

    func testV3SnapshotKeepsTheNewestEntriesAndNeverPages() {
        let r = reducer()
        r.downgrade(to: 3)
        let entries = (1...650).map { user("e\($0)", "m\($0)") }
        r.feed(v3Welcome(entryCount: 650), chunk(false, Array(entries.prefix(400))), chunk(true, Array(entries.dropFirst(400))))
        let ui = r.uiState()
        XCTAssertEqual(EntryWindow.liveCapDefault, ui.items.count)
        XCTAssertEqual("e51", ui.items.first?.key)
        XCTAssertEqual("e650", ui.items.last?.key)
        XCTAssertFalse(ui.hasOlder)
        r.loadOlder()
        XCTAssertTrue(sent("fetch-history").isEmpty)
    }

    private func featuredWelcome(features: String = #"["models"]"#, readOnly: Bool = false) -> String {
        String(welcome(entryCount: 0, readOnly: readOnly).dropLast()) + #","features":\#(features)}"#
    }

    private func commandsFrame() -> String {
        #"{"t":"commands","commands":["#
            + #"{"name":"effort","aliases":["think"],"hint":"[level]","subcommands":[{"name":"high","description":"More"}],"source":"builtin"},"#
            + #"{"name":"explain","description":"Explain a file","source":"template"},{"source":"builtin"}]}"#
    }

    func testV5SnapshotChunksAreAcknowledgedCumulativelyPerWelcome() {
        let r = reducer()
        r.feed(welcome(entryCount: 3), chunk(false, user("e1", "a")), chunk(false, user("e2", "b")))
        XCTAssertEqual([1, 2], acks(), "each chunk is acknowledged as it arrives, before the snapshot completes")
        XCTAssertEqual(.connecting, r.uiState().connection.phase)
        r.feed(chunk(true, user("e3", "c")))
        XCTAssertEqual([1, 2, 3], acks())
        XCTAssertEqual(.live, r.uiState().connection.phase)

        // A new welcome restarts the count; an empty snapshot still has its one final chunk.
        r.onSocketLost("gone")
        r.onSocketOpen()
        effects.sent.removeAll()
        r.feed(welcome(entryCount: 0), chunk(true))
        XCTAssertEqual([1], acks())

        // v4 and v3 hosts do not pace snapshots and do not know the frame.
        effects.sent.removeAll()
        let v4 = reducer()
        v4.downgrade(to: 4)
        v4.feed(welcome(entryCount: 1).replacingOccurrences(of: "\"proto\":5", with: "\"proto\":4"), chunk(true, user("e1", "a")))
        XCTAssertEqual(.live, v4.uiState().connection.phase)
        XCTAssertTrue(acks().isEmpty)
    }

    func testCommandsComeFromV5HostsToFullLinksOnly() {
        let v4 = reducer()
        v4.downgrade(to: 4)
        v4.feed(welcome(entryCount: 0).replacingOccurrences(of: "\"proto\":5", with: "\"proto\":4"))
        v4.runCommand("/compact")
        XCTAssertFalse(v4.uiState().controls.commands)
        XCTAssertTrue(sent("command").isEmpty, "a v4 host would take the frame for garbage")

        let viewer = reducer(writable: false)
        viewer.feed(welcome(entryCount: 0, readOnly: true), commandsFrame())
        viewer.runCommand("/compact")
        XCTAssertNil(viewer.uiState().commands)
        XCTAssertTrue(sent("command").isEmpty)

        let r = reducer()
        r.feed(welcome(entryCount: 1), commandsFrame(), chunk(true, user("e1", "a")))
        XCTAssertTrue(r.uiState().controls.commands)
        let commands = r.uiState().commands ?? []
        XCTAssertEqual(["effort", "explain"], commands.map(\.name))
        XCTAssertEqual(["think"], commands.first?.aliases)
        XCTAssertEqual(["high"], commands.first?.subcommands.map(\.name))
        XCTAssertTrue(commands.first?.takesArgs == true)
        XCTAssertEqual("template", commands.last?.source)

        // No list before the first chunk: the host has none to offer, so the palette stops waiting.
        let bare = reducer()
        bare.feed(welcome(entryCount: 1), chunk(true, user("e1", "a")))
        XCTAssertEqual([], bare.uiState().commands)
    }

    func testCommandRunsCollectOutputAndSettleOnCommandEnd() {
        let r = reducer()
        r.feed(welcome(entryCount: 0))
        effects.sent.removeAll()

        r.runCommand("  /btw what changed? ")
        XCTAssertEqual(1, effects.sent.count)
        let sentFrame = effects.sent[0]
        let reqId = sentFrame.long("reqId")!
        XCTAssertEqual(Fixtures.json(#"{"t":"command","reqId":\#(reqId),"text":"/btw what changed?"}"#), sentFrame)
        XCTAssertEqual([.running], r.uiState().commandRuns.map(\.status))

        r.feed(
            #"{"t":"command-output","reqId":\#(reqId),"text":"Two"}"#,
            #"{"t":"command-output","reqId":\#(reqId),"text":" files","delta":true}"#,
            #"{"t":"command-output","reqId":\#(reqId),"text":"Done."}"#,
            #"{"t":"command-output","reqId":999,"text":"someone else's"}"#
        )
        XCTAssertEqual(["Two files\n\nDone."], r.uiState().commandRuns.map(\.output))

        r.cancelCommandRun(id: r.uiState().commandRuns[0].id)
        XCTAssertEqual(Fixtures.json(#"{"t":"command-cancel","reqId":\#(reqId)}"#), effects.sent.last)
        r.feed(#"{"t":"command-end","reqId":\#(reqId),"status":"cancelled"}"#)
        XCTAssertEqual(1, r.uiState().commandRuns.count)
        let cancelled = r.uiState().commandRuns[0]
        XCTAssertEqual(.failed, cancelled.status)
        XCTAssertEqual("Cancelled", cancelled.error)
        XCTAssertEqual("Two files\n\nDone.", cancelled.output)

        r.runCommand("/skill:review the diff")
        r.feed(#"{"t":"command-end","reqId":\#(effects.sent.last!.long("reqId")!),"status":"prompt"}"#)
        XCTAssertEqual(.done, r.uiState().commandRuns.last?.status)

        r.runCommand("/mcp list")
        r.feed(#"{"t":"command-end","reqId":\#(effects.sent.last!.long("reqId")!),"status":"error","message":"/mcp is host-only"}"#)
        let refused = r.uiState().commandRuns.last
        XCTAssertEqual(.failed, refused?.status)
        XCTAssertEqual("/mcp is host-only", refused?.error)

        r.runCommand("/compact")
        r.onSocketLost("gone")
        let lost = r.uiState().commandRuns.last
        XCTAssertEqual(.failed, lost?.status)
        XCTAssertEqual(SessionReducer.errRunLost, lost?.error)
    }

    func testCompletionsFollowTheLatestDraftOnly() throws {
        let r = reducer()
        r.feed(welcome(entryCount: 0))
        effects.sent.removeAll()

        r.complete("/switch @sm")
        r.complete("/switch @smo")
        r.complete("/switch @smo")
        let reqIds = effects.sent.map { $0.long("reqId")! }
        XCTAssertEqual(["/switch @sm", "/switch @smo"], effects.sent.map { $0.str("text") })
        let (first, second) = (reqIds[0], reqIds[1])

        r.feed(#"{"t":"completions","reqId":\#(first),"items":[{"value":"@smol","label":"@smol"}]}"#)
        XCTAssertNil(r.uiState().completions, "a reply for an older draft is dropped")
        r.feed(#"{"t":"completions","reqId":\#(second),"items":[{"value":"@smol","label":"@smol","description":"openai/gpt-5.2"},{"label":"no value"}]}"#)
        let completions = try XCTUnwrap(r.uiState().completions)
        XCTAssertEqual("/switch @smo", completions.text)
        XCTAssertEqual(["@smol"], completions.items.map(\.value))
        XCTAssertEqual("openai/gpt-5.2", completions.items.first?.description)

        // Only an argument has host completions: a bare command name clears them without asking.
        r.complete("/sw")
        XCTAssertNil(r.uiState().completions)
        XCTAssertEqual(2, effects.sent.count)
    }

    func testModelControlsNeedTheModelsFeatureAndReloadTheCatalogAfterAChange() throws {
        let plain = reducer()
        plain.feed(welcome(entryCount: 0))
        plain.loadModels()
        plain.setModel(provider: "openai", id: "gpt")
        plain.setThinking("low")
        XCTAssertFalse(plain.uiState().controls.models)
        XCTAssertTrue(effects.sent.allSatisfy { !["fetch-models", "set-model", "set-thinking"].contains($0.str("t") ?? "") })

        let r = reducer()
        r.feed(featuredWelcome())
        effects.sent.removeAll()
        r.loadModels()
        XCTAssertEqual(1, effects.sent.count)
        let fetch = effects.sent[0]
        XCTAssertEqual("fetch-models", fetch.str("t"))
        XCTAssertTrue(r.uiState().loadingModels)
        r.feed(
            #"{"t":"models","reqId":\#(fetch.long("reqId")!),"models":[{"provider":"anthropic","id":"claude-x","name":"Claude X","reasoning":true,"scoped":true},"#
                + #"{"provider":"openai","id":"gpt","name":"GPT","reasoning":false}],"roles":[{"role":"smol","provider":"openai","id":"gpt"}],"#
                + #""current":{"provider":"anthropic","id":"claude-x"},"thinkingLevel":"high","thinkingLevels":["off","auto","low","high"]}"#
        )
        let catalog = try XCTUnwrap(r.uiState().models)
        XCTAssertFalse(r.uiState().loadingModels)
        XCTAssertEqual("anthropic/claude-x", catalog.currentKey)
        XCTAssertEqual([true, false], catalog.models.map(\.scoped))
        XCTAssertEqual(["smol"], catalog.roles.map(\.role))

        effects.sent.removeAll()
        r.setModel(provider: "openai", id: "gpt")
        XCTAssertEqual(1, effects.sent.count)
        let set = effects.sent[0]
        XCTAssertEqual(Fixtures.json(#"{"t":"set-model","reqId":\#(set.long("reqId")!),"provider":"openai","id":"gpt"}"#), set)
        XCTAssertEqual("Model → GPT", r.uiState().commandRuns.last?.label)
        r.feed(#"{"t":"command-end","reqId":\#(set.long("reqId")!),"status":"done"}"#)
        XCTAssertEqual(.done, r.uiState().commandRuns.last?.status)
        let reload = effects.sent.last!
        XCTAssertEqual("fetch-models", reload.str("t"), "the catalog's current model is stale after a switch")

        // A refused catalog keeps the one already shown and says why.
        r.feed(#"{"t":"models","reqId":\#(reload.long("reqId")!),"models":[],"roles":[],"thinkingLevels":[],"error":"Model controls are unavailable"}"#)
        XCTAssertEqual(catalog, r.uiState().models)
        XCTAssertEqual(.warning, r.uiState().toasts.last?.level)
        XCTAssertTrue(r.uiState().toasts.last?.text.hasSuffix("Model controls are unavailable") == true)
    }

    private func pickerCommandsFrame() -> String {
        #"{"t":"commands","commands":[{"name":"switch","hint":"[model]","source":"builtin"},"#
            + #"{"name":"effort","aliases":["think"],"hint":"[level]","source":"builtin"}]}"#
    }

    private func stateFrame(_ modelId: String, _ thinking: String) -> String {
        #"{"t":"state","state":{"isStreaming":false,"queuedMessageCount":0,"cwd":"/w","participants":[],"#
            + #""model":{"provider":"anthropic","id":"\#(modelId)","name":"\#(modelId)","contextWindow":null},"thinkingLevel":"\#(thinking)"}}"#
    }

    private func sentText(_ type: String) -> [String?] { sent(type).map { $0.str("text") } }

    func testStockV5HostsGetTheModelSheetThroughSwitchAndEffortCommands() throws {
        // A v5 host that does not let this guest run /switch or /effort has no picker to offer.
        let bare = reducer()
        bare.feed(
            welcome(entryCount: 0),
            commandsFrame().replacingOccurrences(of: "\"name\":\"effort\"", with: "\"name\":\"compact\"")
                .replacingOccurrences(of: "\"think\"", with: "\"zip\"")
        )
        XCTAssertFalse(bare.uiState().controls.modelPicker)

        let r = reducer()
        r.feed(welcome(entryCount: 0), pickerCommandsFrame(), stateFrame("claude-x", "high"))
        XCTAssertTrue(r.uiState().controls.modelPicker)
        XCTAssertFalse(r.uiState().controls.models, "the native catalog stays a host feature")
        effects.sent.removeAll()

        r.loadModels()
        XCTAssertEqual(["/switch ", "/switch @", "/effort "], sentText("complete"))
        XCTAssertEqual(["/effort"], sentText("command"), "the current model's levels come from a bare /effort")
        XCTAssertTrue(r.uiState().loadingModels)
        var req: [String: Int64] = [:]
        for frame in effects.sent { req[frame.str("text") ?? ""] = frame.long("reqId") }

        r.feed(
            #"{"t":"completions","reqId":\#(req["/switch "]!),"items":[{"value":"anthropic/claude-x ","label":"anthropic/claude-x","description":"Claude X"},"#
                + #"{"value":"ollama/qwen3:8b ","label":"ollama/qwen3:8b","description":"Qwen3 8B"}]}"#,
            #"{"t":"completions","reqId":\#(req["/switch @"]!),"items":[{"value":"@smol ","label":"@smol","description":"ollama/qwen3:8b:low"},{"value":"@x ","label":"@x","description":"unset"}]}"#,
            #"{"t":"completions","reqId":\#(req["/effort "]!),"items":[{"value":"off","label":"off"},{"value":"low","label":"low"},{"value":"high","label":"high"},{"value":"max","label":"max"}]}"#,
            #"{"t":"command-output","reqId":\#(req["/effort"]!),"text":"Thinking: high\nAvailable: off, low, high"}"#,
            #"{"t":"command-end","reqId":\#(req["/effort"]!),"status":"done"}"#
        )
        let catalog = try XCTUnwrap(r.uiState().models)
        XCTAssertFalse(r.uiState().loadingModels)
        XCTAssertTrue(catalog.searchOnHost)
        XCTAssertEqual(["anthropic/claude-x", "ollama/qwen3:8b"], catalog.models.map(\.key), "host rank order, ids with a colon intact")
        XCTAssertEqual("Qwen3 8B", catalog.models[1].name)
        XCTAssertEqual("anthropic/claude-x", catalog.currentKey)
        XCTAssertEqual("high", catalog.thinkingLevel)
        XCTAssertEqual(["off", "low", "high"], catalog.thinkingLevels, "the probe narrows the full list to what this model takes")
        XCTAssertEqual(1, catalog.roles.count)
        let role = catalog.roles[0]
        XCTAssertEqual(["smol", "ollama", "qwen3:8b", "low"], [role.role, role.provider, role.id, role.thinkingLevel])
        XCTAssertTrue(r.uiState().commandRuns.isEmpty, "the probe is not shown as a run")

        effects.sent.removeAll()
        r.setModel(provider: "ollama", id: "qwen3:8b")
        XCTAssertEqual(1, effects.sent.count)
        let switchFrame = effects.sent[0]
        XCTAssertEqual(Fixtures.json(#"{"t":"command","reqId":\#(switchFrame.long("reqId")!),"text":"/switch ollama/qwen3:8b"}"#), switchFrame)
        XCTAssertEqual("Model → Qwen3 8B", r.uiState().commandRuns.last?.label)
        r.feed(#"{"t":"command-end","reqId":\#(switchFrame.long("reqId")!),"status":"done"}"#)
        XCTAssertEqual(.done, r.uiState().commandRuns.last?.status)
        XCTAssertEqual(["/switch ollama/qwen3:8b", "/effort"], sentText("command"), "a switch re-reads the new model's levels")

        // A model without thinking levels hides the chips; unparseable output keeps the last list.
        let probe = effects.sent.last!.long("reqId")!
        r.feed(
            #"{"t":"command-output","reqId":\#(probe),"text":"ollama/qwen3:8b has no adjustable thinking level."}"#,
            #"{"t":"command-end","reqId":\#(probe),"status":"done"}"#
        )
        XCTAssertEqual([], r.uiState().models?.thinkingLevels)

        effects.sent.removeAll()
        r.setThinking("low")
        XCTAssertEqual(["/effort low"], sentText("command"))

        // Search goes to the host; an answer for an older query is dropped.
        effects.sent.removeAll()
        r.searchModels("qw")
        r.searchModels("qwen")
        XCTAssertEqual(["/switch qw", "/switch qwen"], sentText("complete"))
        let older = effects.sent[0].long("reqId")!
        let newer = effects.sent[1].long("reqId")!
        r.feed(#"{"t":"completions","reqId":\#(older),"items":[{"value":"x/old ","label":"x/old"}]}"#)
        r.feed(#"{"t":"completions","reqId":\#(newer),"items":[{"value":"ollama/qwen3:8b ","label":"ollama/qwen3:8b","description":"Qwen3 8B"}]}"#)
        XCTAssertEqual(["ollama/qwen3:8b"], r.uiState().models?.models.map(\.key))
    }

    func testThinkingProbeOutputParsing() {
        XCTAssertEqual(["off", "auto", "high"], SessionReducer.parseThinkingLevels("Thinking: model default\nAvailable: off, auto, high"))
        XCTAssertEqual([], SessionReducer.parseThinkingLevels("The current model has no adjustable thinking level."))
        XCTAssertNil(SessionReducer.parseThinkingLevels("Usage: /effort [level]"))
    }

    private let rewindCommands =
        #"{"t":"commands","commands":[{"name":"branch","aliases":["rewind"],"hint":"[n|entry id]","source":"builtin"}]}"#

    func testRewindRunsOnTheHostAndHandsBackThePromptItWentPast() throws {
        let plain = reducer()
        plain.feed(welcome(entryCount: 0), commandsFrame())
        plain.rewind(entryId: "e3")
        XCTAssertFalse(plain.uiState().controls.rewind)
        XCTAssertTrue(sent("command").isEmpty, "a host that does not offer /rewind is not asked")

        let r = reducer()
        r.feed(welcome(entryCount: 0), rewindCommands)
        XCTAssertTrue(r.uiState().controls.rewind)
        effects.sent.removeAll()
        r.rewind(entryId: "e3")
        XCTAssertEqual(1, effects.sent.count)
        let sentFrame = effects.sent[0]
        let reqId = sentFrame.long("reqId")!
        XCTAssertEqual(Fixtures.json(#"{"t":"command","reqId":\#(reqId),"text":"/rewind e3"}"#), sentFrame)

        // The status block, then the prompt verbatim as the last block (it may arrive in deltas).
        r.feed(
            #"{"t":"command-output","reqId":\#(reqId),"text":"Rewound 1 turn; the old path is kept as a branch."}"#,
            #"{"t":"command-output","reqId":\#(reqId),"text":"fix the login"}"#,
            #"{"t":"command-output","reqId":\#(reqId),"text":"\n\nand add a test","delta":true}"#
        )
        XCTAssertNil(r.uiState().rewoundPrompt, "the prompt is handed back only once the rewind succeeded")
        r.feed(#"{"t":"command-end","reqId":\#(reqId),"status":"done"}"#)
        let prompt = try XCTUnwrap(r.uiState().rewoundPrompt)
        XCTAssertEqual("fix the login\n\nand add a test", prompt.text)
        r.consumeRewoundPrompt(id: prompt.id)
        XCTAssertNil(r.uiState().rewoundPrompt)

        // A refused rewind (agent busy) hands nothing back.
        effects.sent.removeAll()
        r.rewind(entryId: "e1")
        XCTAssertEqual(1, effects.sent.count)
        let refused = effects.sent[0].long("reqId")!
        r.feed(
            #"{"t":"command-output","reqId":\#(refused),"text":"Wait for the current response to finish."}"#,
            #"{"t":"command-end","reqId":\#(refused),"status":"error"}"#
        )
        XCTAssertNil(r.uiState().rewoundPrompt)
    }

    func testMidConnectionWelcomeReplacesTheTranscriptWithTheHostsNewBranch() {
        let r = reducer()
        r.feed(
            welcome(entryCount: 4),
            chunk(
                true,
                user("e1", "a"),
                assistant("e2", #"[{"type":"text","text":"b"}]"#),
                user("e3", "c"),
                assistant("e4", #"[{"type":"text","text":"d"}]"#)
            ),
            uiRequest(5)
        )
        XCTAssertEqual(["e1", "e2", "e3", "e4"], keys(r))
        effects.sent.removeAll()

        // A rewind on the host: the same socket gets a fresh welcome holding the shorter branch.
        r.feed(welcome(entryCount: 2), chunk(false, user("e1", "a")))
        XCTAssertEqual(["e1", "e2", "e3", "e4"], keys(r), "the old view stays until the new snapshot is complete")
        XCTAssertEqual(.live, r.uiState().connection.phase)
        r.feed(chunk(true, assistant("e2", #"[{"type":"text","text":"b"}]"#)), uiRequest(5))
        XCTAssertEqual(["e1", "e2"], keys(r))
        XCTAssertEqual([1, 2], acks(), "the resync's chunks are acknowledged from 1 again")
        // The pending question the host replayed after the welcome is the same one: not resolved, not re-notified.
        XCTAssertEqual([5], r.uiState().pending.map(\.reqId))
        r.feed(#"{"t":"state","state":\#(state(false))}"#)
        XCTAssertTrue(requestResolved(effects.signals).isEmpty)
        XCTAssertEqual(1, needsInput(effects.signals).count)
    }
}

extension SessionReducer {
    func feed(_ frames: String...) {
        for frame in frames { onFrame(HostFrames.decode(frame)) }
    }

    /// An older host refuses the v5 hello; the reducer switches and the owner opens a new socket.
    func downgrade(to version: Int) {
        feed(#"{"t":"error","message":"protocol mismatch: host speaks v\#(version), guest sent v5"}"#)
        onSocketOpen()
    }
}
