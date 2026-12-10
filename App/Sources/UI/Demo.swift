import Foundation
import OmsProtocol

/*
 * Sample data for previews and the in-app demo (port of Demo.kt). Exercises every row type,
 * tool status, markers, subagents, a pending approval plus a queued ask question, and a toast.
 */

func sampleApprovalRequest() -> PendingRequest {
    PendingRequest(
        reqId: 41,
        kind: .select,
        title: [
            "Allow tool: bash",
            "Reason: command is not in the allowlist",
            "",
            "$ git push --force-with-lease origin fix/relay-keepalive",
            "cwd: ~/projects/oh-my-soup",
            "",
            "Provider safety checks:",
            "  - rewrites remote history (force push)",
        ].joined(separator: "\n"),
        options: [
            RequestOption(label: "Approve"),
            RequestOption(label: "Approve bash for this session"),
            RequestOption(label: "Deny"),
        ]
    )
}

func sampleAskMultiSelect() -> PendingRequest {
    PendingRequest(
        reqId: 42,
        kind: .select,
        title: "Which transports should the relay keepalive cover?",
        options: [
            RequestOption(label: "WebSocket ping frames", description: "Send a protocol-level ping every 15 s"),
            RequestOption(label: "Application heartbeat", description: "A small encrypted frame the host echoes"),
            RequestOption(label: "TCP keepalive", description: "OS-level probes; slow to detect drops on mobile"),
            RequestOption(label: PendingRequest.other),
            RequestOption(label: PendingRequest.next),
            RequestOption(label: PendingRequest.chat),
        ],
        initialIndex: 0,
        selectionMarker: "checkbox",
        checkedIndices: [0, 1],
        markableCount: 3
    )
}

func sampleAskSingleSelect() -> PendingRequest {
    PendingRequest(
        reqId: 43,
        kind: .select,
        title: "Where should the new ping interval live?",
        options: [
            RequestOption(label: "Relay config", description: "packages/collab-web/scripts/local-relay.ts"),
            RequestOption(label: "Host constant", description: "Shared by every guest"),
            RequestOption(label: PendingRequest.other),
            RequestOption(label: PendingRequest.chat),
        ],
        initialIndex: 1,
        selectionMarker: "radio",
        markableCount: 2
    )
}

func sampleEditorRequest() -> PendingRequest {
    PendingRequest(
        reqId: 44,
        kind: .editor,
        title: "Custom answer: Where should the new ping interval live?",
        prefill: "Put it next to the reconnect backoff"
    )
}

private let readOutput = [
    " 1  import { RelayRoom } from \"./room\";",
    " 2",
    " 3  const IDLE_TIMEOUT_MS = 30_000;",
    " 4  const PING_INTERVAL_MS = 45_000;",
    " 5",
    " 6  export function startRelay(port: number) {",
    " 7  \tconst rooms = new Map<string, RelayRoom>();",
    " 8  \t// Idle sockets are closed after IDLE_TIMEOUT_MS without traffic.",
    " 9  \tconst server = Bun.serve({ port, websocket: { idleTimeout: IDLE_TIMEOUT_MS / 1000 } });",
    "10  \treturn { server, rooms };",
    "11  }",
    "12",
    "13  export function pingAll(rooms: Map<string, RelayRoom>) {",
    "14  \tfor (const room of rooms.values()) room.ping();",
    "15  }",
].joined(separator: "\n")

private let testFailure = """
bun test v1.3.4

packages/collab-web/test/relay.test.ts:
\u{2713} relay > routes frames between peers [3.12ms]
\u{2713} relay > closes the room on bye [1.08ms]
\u{2717} relay > keeps idle guests connected [30012.44ms]
  error: guest socket closed after 30000ms (code 1001)
      at <anonymous> (packages/collab-web/test/relay.test.ts:88:9)

 2 pass
 1 fail
Ran 3 tests across 1 file. [30.21s]
"""

private let answerMarkdown = """
Found it. The relay closes sockets that are idle for **30 s**, but guests only ping every **45 s**,
so a quiet phone on mobile data gets dropped before its first ping.

The fix is to ping more often than the idle timeout:

```ts
const IDLE_TIMEOUT_MS = 30_000;
const PING_INTERVAL_MS = 15_000; // must stay well below IDLE_TIMEOUT_MS
```

I'll also add a regression test that holds a guest idle for 40 s.
"""

func buildDemoUiState(nowMs: Int64 = nowMs()) -> SessionUiState {
    let read = ToolCallView(
        toolCallId: "call_read_1",
        name: "read",
        intent: "Check the relay idle timeout",
        summary: "packages/collab-web/scripts/local-relay.ts",
        argsJson: "{\n  \"path\": \"packages/collab-web/scripts/local-relay.ts\"\n}",
        status: .done,
        output: readOutput
    )
    let grep = ToolCallView(
        toolCallId: "call_grep_1",
        name: "grep",
        intent: "Find every ping interval",
        summary: "PING_INTERVAL",
        argsJson: "{\n  \"pattern\": \"PING_INTERVAL\",\n  \"path\": \"packages\"\n}",
        status: .done,
        output: "packages/collab-web/scripts/local-relay.ts:4:const PING_INTERVAL_MS = 45_000;\n" +
            "packages/collab-web/src/client.ts:61:  pingEvery: PING_INTERVAL_MS,"
    )
    let edit = ToolCallView(
        toolCallId: "call_edit_1",
        name: "edit",
        intent: "Ping more often than the idle timeout",
        summary: "packages/collab-web/scripts/local-relay.ts",
        argsJson: "{\n  \"path\": \"packages/collab-web/scripts/local-relay.ts\",\n" +
            "  \"old\": \"const PING_INTERVAL_MS = 45_000;\",\n" +
            "  \"new\": \"const PING_INTERVAL_MS = 15_000;\"\n}",
        status: .done,
        output: "Applied 1 edit to packages/collab-web/scripts/local-relay.ts\n" +
            "-const PING_INTERVAL_MS = 45_000;\n+const PING_INTERVAL_MS = 15_000;"
    )
    let failingTest = ToolCallView(
        toolCallId: "call_bash_1",
        name: "bash",
        intent: "Run the relay tests",
        summary: "bun test packages/collab-web/test/relay.test.ts",
        argsJson: "{\n  \"command\": \"bun test packages/collab-web/test/relay.test.ts\",\n  \"timeout\": 120\n}",
        status: .error,
        output: testFailure
    )
    let orphan = ToolCallView(
        toolCallId: "call_read_0",
        name: "read",
        intent: nil,
        summary: "packages/collab-web/src/client.ts",
        argsJson: "{\n  \"path\": \"packages/collab-web/src/client.ts\"\n}",
        status: .unknown,
        output: nil,
        resultMissing: true
    )
    let running = ToolCallView(
        toolCallId: "call_bash_2",
        name: "bash",
        intent: "Re-run the relay tests with the new interval",
        summary: "bun test packages/collab-web",
        argsJson: "{\n  \"command\": \"bun test packages/collab-web\"\n}",
        status: .running,
        output: "bun test v1.3.4\n\npackages/collab-web/test/relay.test.ts:\n\u{2713} relay > routes frames between peers [2.98ms]"
    )
    let screenshot = ToolCallView(
        toolCallId: "call_web_1",
        name: "web_search",
        intent: "Check Bun's default WebSocket idle timeout",
        summary: "bun serve websocket idleTimeout default",
        argsJson: "{\n  \"query\": \"bun serve websocket idleTimeout default\"\n}",
        status: .done,
        output: "Bun.serve websocket.idleTimeout defaults to 120 seconds; 0 disables it.",
        imageCount: 1
    )

    let items: [TranscriptItem] = [
        .marker(key: "m-model", kind: .modelChange, text: "model \u{2192} anthropic/claude-opus-4-5"),
        .tool(key: "t-orphan", call: orphan),
        .user(UserItem(
            key: "u1",
            text: "Guests on mobile data get dropped after ~30 s. Can you find out why and fix it?"
        )),
        .assistant(AssistantItem(
            key: "a1",
            blocks: [
                .thinking(
                    text: "Thirty seconds smells like an idle timeout. Check the relay's idle settings " +
                        "and compare with how often guests ping."
                ),
                .text(markdown: "Thirty seconds sounds like an idle timeout. Let me check the relay."),
                .tool(read),
                .tool(grep),
                .tool(screenshot),
            ]
        )),
        .assistant(AssistantItem(
            key: "a2",
            blocks: [
                .text(markdown: answerMarkdown),
                .tool(edit),
                .tool(failingTest),
            ]
        )),
        .assistant(AssistantItem(
            key: "a3",
            blocks: [.text(markdown: "The existing test still waits on the old interval.")],
            stopReason: "error",
            errorMessage: "overloaded_error: the API is temporarily overloaded, retrying"
        )),
        .marker(key: "m-compact", kind: .compaction, text: "context compacted \u{00B7} 128,400 tokens"),
        .user(UserItem(
            key: "u2",
            text: "Also bump the reconnect backoff cap to 10 s please. Screenshot of the drop attached.",
            imageCount: 1,
            from: "Pixel 9"
        )),
        .custom(
            key: "c1",
            customType: "reminder",
            text: "Remember to update the relay docs in docs/collab-v5-spec.md."
        ),
        .marker(key: "m-thinking", kind: .thinkingChange, text: "thinking \u{2192} high"),
        .assistant(AssistantItem(
            key: "ghost",
            blocks: [
                .thinking(text: "", redacted: true),
                .text(markdown: "I'll update the backoff cap and re-run the suite:"),
                .tool(running),
            ],
            streaming: true
        )),
    ]

    let header = SessionHeaderInfo(
        title: "Fix relay keepalive",
        cwd: "/home/dev/projects/oh-my-soup/packages/collab-web",
        modelName: "Claude Opus 4.5",
        modelId: "anthropic/claude-opus-4-5",
        thinkingLevel: "high",
        contextPercent: 42.0,
        contextTokens: 84_000,
        contextWindow: 200_000,
        isStreaming: true,
        isAborting: false,
        queuedCount: 1,
        participants: [
            Participant(name: "host", role: "host", readOnly: false),
            Participant(name: "Pixel 9", role: "guest", readOnly: false),
        ]
    )

    let agents = [
        AgentInfo(
            id: "main",
            displayName: "oms",
            kind: "main",
            parentId: nil,
            status: "running",
            hasSessionFile: true,
            lastActivityMs: nowMs - 2_000
        ),
        AgentInfo(
            id: "sub-explore",
            displayName: "explore-relay",
            kind: "sub",
            parentId: "main",
            status: "running",
            hasSessionFile: true,
            lastActivityMs: nowMs - 4_000,
            progress: AgentProgressInfo(
                task: "Map every place that sets a WebSocket timeout or ping interval",
                status: "running",
                currentTool: "grep",
                lastIntent: "Search client reconnect code",
                toolCount: 14,
                tokens: 48_200,
                cost: 0.21,
                durationMs: 95_000,
                recentOutput: ["src/client.ts:61: pingEvery: PING_INTERVAL_MS,", "src/backoff.ts:12: maxDelayMs: 5_000"]
            )
        ),
        AgentInfo(
            id: "sub-tests",
            displayName: "test-runner",
            kind: "sub",
            parentId: "main",
            status: "parked",
            hasSessionFile: true,
            lastActivityMs: nowMs - 8 * 60_000,
            progress: AgentProgressInfo(
                task: "Run the collab-web suite and summarize failures",
                status: "done",
                currentTool: nil,
                lastIntent: "Summarized 1 failing test",
                toolCount: 6,
                tokens: 12_900,
                cost: 0.04,
                durationMs: 41_000
            )
        ),
    ]

    return SessionUiState(
        connection: ConnectionStatus(phase: .live),
        hostLabel: "laptop.tail1234.ts.net \u{00B7} AbC123\u{2026}",
        readOnly: false,
        header: header,
        items: items,
        hasOlder: true,
        loadingOlder: false,
        pending: [sampleApprovalRequest(), sampleAskMultiSelect()],
        agents: agents,
        toasts: [Toast(id: 1, level: .info, text: "retry 1/3: overloaded_error", atMs: nowMs)],
        controls: HostControls(commands: true, models: true, modelPicker: true, rewind: true),
        commands: [
            CommandInfo(name: "model", description: "Switch the model or thinking level"),
            CommandInfo(name: "subagents", description: "List and manage running subagents"),
            CommandInfo(name: "compact", description: "Summarize the conversation to free context", hint: "[instructions]"),
            CommandInfo(name: "rewind", description: "Go back to before your last prompt"),
            CommandInfo(name: "plan", description: "Toggle plan mode: think first, no edits"),
            CommandInfo(name: "review", description: "Review the working tree", source: "skill"),
        ],
        models: ModelCatalog(
            models: [
                ModelInfo(provider: "anthropic", id: "claude-haiku-4-5", name: "Claude Haiku 4.5", reasoning: true, contextWindow: 200_000),
                ModelInfo(provider: "anthropic", id: "claude-opus-4-5", name: "Claude Opus 4.5", reasoning: true, contextWindow: 200_000, scoped: true),
                ModelInfo(provider: "anthropic", id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", reasoning: true, contextWindow: 1_000_000, scoped: true),
                ModelInfo(provider: "openai", id: "gpt-5", name: "GPT-5", reasoning: true, contextWindow: 400_000, scoped: true),
                ModelInfo(provider: "google", id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", reasoning: true, contextWindow: 1_000_000),
            ],
            roles: [
                RoleModel(role: "smol", provider: "anthropic", id: "claude-haiku-4-5"),
                RoleModel(role: "default", provider: "anthropic", id: "claude-opus-4-5"),
                RoleModel(role: "slow", provider: "openai", id: "gpt-5"),
            ],
            currentKey: "anthropic/claude-opus-4-5",
            thinkingLevel: "high",
            thinkingLevels: ["off", "auto", "low", "medium", "high", "xhigh"]
        )
    )
}

/// The demo's canned transcript for a subagent opened full-screen.
func demoAgentTranscript(agentId: String) -> AgentTranscriptView {
    let grep = ToolCallView(
        toolCallId: "sub_grep_1",
        name: "grep",
        intent: "Find timeouts",
        summary: "idleTimeout|pingEvery|PING_INTERVAL",
        argsJson: "{\n  \"pattern\": \"idleTimeout|pingEvery|PING_INTERVAL\"\n}",
        status: .done,
        output: "packages/collab-web/scripts/local-relay.ts:9:  websocket: { idleTimeout: IDLE_TIMEOUT_MS / 1000 }\n" +
            "packages/collab-web/src/client.ts:61:  pingEvery: PING_INTERVAL_MS,\n" +
            "packages/collab-web/src/backoff.ts:12:  maxDelayMs: 5_000"
    )
    let read = ToolCallView(
        toolCallId: "sub_read_1",
        name: "read",
        intent: nil,
        summary: "packages/collab-web/src/backoff.ts",
        argsJson: "{\n  \"path\": \"packages/collab-web/src/backoff.ts\"\n}",
        status: .done,
        output: " 1  export const backoff = {\n 2    baseDelayMs: 500,\n 3    maxDelayMs: 5_000,\n 4  };"
    )
    let running = ToolCallView(
        toolCallId: "sub_grep_2",
        name: "grep",
        intent: nil,
        summary: "reconnect src/",
        argsJson: "{\n  \"pattern\": \"reconnect\"\n}",
        status: .running,
        output: nil
    )
    let items: [TranscriptItem] = [
        .user(UserItem(key: "s-u1", text: "Map every place that sets a WebSocket timeout or ping interval. Report file:line and the value.")),
        .assistant(AssistantItem(
            key: "s-a1",
            blocks: [
                .thinking(text: "Search for the idle timeout, ping interval and backoff settings across the collab packages."),
                .tool(grep),
                .tool(read),
            ]
        )),
        .assistant(AssistantItem(
            key: "s-a2",
            blocks: [
                .text(markdown: "Three settings matter:\n\n- `local-relay.ts:9` idle timeout **30 s**\n- `client.ts:61` ping every **45 s**\n- `backoff.ts:3` reconnect cap **5 s**\n\nChecking the reconnect path next."),
                .tool(running),
            ],
            streaming: true
        )),
    ]
    return AgentTranscriptView(agentId: agentId, items: items)
}

/// Sample hosts for Home screenshots (`-OmsDemoHosts YES`).
func demoHostEntries(nowMs: Int64 = nowMs()) -> [HostEntry] {
    var approval = HostStatus()
    approval.live = true
    approval.working = true
    approval.needsInput = 1
    approval.pendingSummary = "Allow bash?"
    approval.model = "Claude Opus 4.5"
    approval.thinking = "high"
    approval.contextPercent = 18
    approval.runningSubagents = 2
    var working = HostStatus()
    working.live = true
    working.working = true
    working.model = "Claude Sonnet 4.5"
    working.thinking = "medium"
    working.contextPercent = 64
    var idle = HostStatus()
    idle.live = true
    idle.model = "GPT-5"
    idle.thinking = "low"
    idle.contextPercent = 9
    return [
        HostEntry(id: "d1", name: "Work laptop", relayHost: "my.omp.sh", canWrite: true, lastConnectedMs: nowMs, title: "Rate-limit bookings API", status: approval),
        HostEntry(id: "d2", name: "Build box", relayHost: "my.omp.sh", canWrite: true, lastConnectedMs: nowMs, title: "Honor Retry-After in backoff", status: working),
        HostEntry(id: "d3", name: "Home desktop", relayHost: "my.omp.sh", canWrite: false, lastConnectedMs: nowMs, title: "Migrate to Bun 1.4", status: idle),
        HostEntry(id: "d4", name: "my.omp.sh", relayHost: "my.omp.sh", canWrite: true, lastConnectedMs: nowMs - 2 * 3_600_000, title: "Fix relay keepalive"),
    ]
}
