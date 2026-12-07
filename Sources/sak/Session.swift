// One sak session: the agent, its tools, and everything a request needs.
// Switching provider or model builds a new agent and carries the conversation over.

import Foundation
import SwiftAgentKit
import SwiftAgentKitTools
import LLMProviderKit

struct SessionOptions {
    var autoApprove = false
    var readOnly = false
    /// --check-only: read-only, plus run_shell in a sandbox that refuses any
    /// write to the project (a reviewer that runs the tests). Set only when
    /// the sandbox works here.
    var checkOnly = false
    var maxTurns = 30
    var console = Console()
    /// Whether the project's own .sak/mcp.json may start its servers (Trust.swift).
    var trustedProject = true
    /// --no-mcp: no MCP servers at all this run.
    var noMCP = false
    /// --tools: only these tools (empty: none at all); nil: all of them.
    var tools: [String]? = nil
    /// --effort: how hard a thinking model thinks; nil: the model's default.
    var effort: LLMReasoningEffort? = nil
    /// --context: the window in tokens, over what sak works out.
    var context: Int? = nil
    /// --talk: this session's place in the folder's room (Talk.swift).
    var talk: TalkMember? = nil
}

/// Counters for one request and for the whole session. Written from the
/// agent's event callbacks, so it's lock-protected.
final class Stats: @unchecked Sendable {
    struct Totals { var requests = 0, inputTokens = 0, outputTokens = 0, cachedTokens = 0, toolCalls = 0 }
    private let lock = NSLock()
    private var _session = Totals()
    private var _lastSummary: AgentRunSummary?
    private var _deniedTools: [String] = []
    private var _toolsThisRequest: [String] = []
    private var _streamEndedWithNewline = true

    var session: Totals { lock.withLock { _session } }
    var lastSummary: AgentRunSummary? { lock.withLock { _lastSummary } }
    var deniedTools: [String] { lock.withLock { _deniedTools } }
    /// The tools this request called, in order (for the journal's kind).
    var toolsThisRequest: [String] { lock.withLock { _toolsThisRequest } }
    /// Whether the last streamed text ended a line — a prompt or progress
    /// line printed next must not run on from the model's sentence.
    var streamEndedWithNewline: Bool { lock.withLock { _streamEndedWithNewline } }
    func streamed(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        lock.withLock { _streamEndedWithNewline = chunk.hasSuffix("\n") }
    }

    func beginRequest() {
        lock.withLock { _session.requests += 1; _lastSummary = nil; _deniedTools = []; _toolsThisRequest = [] }
    }
    func add(_ usage: AgentTokenUsage?) {
        guard let usage else { return }
        lock.withLock {
            _session.inputTokens += usage.promptTokens ?? 0
            _session.outputTokens += usage.completionTokens ?? 0
            _session.cachedTokens += usage.cachedTokens ?? 0
        }
    }
    /// Writes out any answer text the Markdown renderer is still holding (a
    /// line without its line break yet). Called before a tool runs or asks:
    /// held back, a sentence the model said before a tool call came out after
    /// it, run together with the final answer ("…HH:mm.Fixed.", 2026-11-10).
    private var _flushStream: (@Sendable () -> Void)?
    func setFlushStream(_ flush: (@Sendable () -> Void)?) { lock.withLock { _flushStream = flush } }
    func flushStream() { lock.withLock { _flushStream }?() }

    func toolCalled(_ name: String) { lock.withLock { _session.toolCalls += 1; _toolsThisRequest.append(name) } }
    func finished(_ summary: AgentRunSummary) { lock.withLock { _lastSummary = summary } }
    func denied(_ tool: String) {
        lock.withLock { if !_deniedTools.contains(tool) { _deniedTools.append(tool) } }
    }
}

/// Says when a tool call is taking long: after 5 s, then every 10 s, a dim
/// "… name still running (15 s)" — silence must never look like a hang
/// (a page that took a minute to load, 2026-11-09).
final class ToolWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var timers: [String: Task<Void, Never>] = [:]

    func started(_ call: AgentToolCall, console: Console) {
        let name = call.name
        // Waiting is wait_message's job: a line every 10 s of a 10-minute wait is noise.
        if name == Talk.wait { return }
        let task = Task.detached {
            try? await Task.sleep(for: .seconds(5))
            var elapsed = 5
            while !Task.isCancelled {
                console.progress("  … \(name) still running (\(elapsed) s)", .dim)
                try? await Task.sleep(for: .seconds(10))
                elapsed += 10
            }
        }
        lock.withLock { timers[call.id] = task }
    }

    func finished(_ call: AgentToolCall) {
        lock.withLock { timers.removeValue(forKey: call.id) }?.cancel()
    }
}

/// Lets a callback reach the agent it belongs to (set right after the agent is built).
final class AgentRef: @unchecked Sendable {
    private let lock = NSLock()
    private weak var _agent: Agent?
    var agent: Agent? {
        get { lock.withLock { _agent } }
        set { lock.withLock { _agent = newValue } }
    }
}

/// What the user said "always" to in this session: a tool, a whole MCP
/// server's tools, or everything. (An MCP server brings dozens of tools; one
/// answer per tool was one answer too many — 2026-11-09.)
final class Approvals: @unchecked Sendable {
    private let lock = NSLock()
    private var tools: Set<String> = []
    private var servers: Set<String> = []
    private var everything = false
    private var auto = false
    private var approvedCalls: Set<String> = []
    /// Auto mode (-y, /yes): nothing asks.
    var isAuto: Bool {
        get { lock.withLock { auto } }
        set { lock.withLock { auto = newValue } }
    }
    /// The call ids the approval step let through. The engine's own
    /// confirmation gate only passes these, so a call that somehow skipped
    /// the step is refused, not run.
    func approve(call id: String) { _ = lock.withLock { approvedCalls.insert(id) } }
    func takeApproval(call id: String) -> Bool { lock.withLock { approvedCalls.remove(id) != nil } }
    func isAllowed(tool: String, server: String?) -> Bool {
        lock.withLock { everything || tools.contains(tool) || (server.map { servers.contains($0) } ?? false) }
    }
    func allow(tool: String) { lock.withLock { stamp(); tools.insert(tool) } }
    func allow(server: String) { lock.withLock { stamp(); servers.insert(server) } }
    func allowEverything() { lock.withLock { stamp(); everything = true } }

    /// When the first "always" was given: a continued chat keeps them for
    /// SAK_ALLOW_HOURS after that (Allowed.swift).
    private var since = 0
    private func stamp() { if since == 0 { since = Int(Date().timeIntervalSince1970) } }

    /// What is allowed now, to save with the chat.
    var granted: Granted { lock.withLock { Granted(everything: everything, tools: tools, servers: servers, since: since) } }

    /// A continued chat's approvals replace this one's.
    func restore(_ granted: Granted) {
        lock.withLock { (everything, tools, servers, since) = (granted.everything, granted.tools, granted.servers, granted.since) }
    }

    /// Asking again for everything ("/yes off").
    func forgetAll() { restore(Granted()) }
}

/// The Markdown renderer for one request, shared between the task that
/// streams the answer and the tool callback that flushes it.
final class SharedRenderer: @unchecked Sendable {
    private let lock = NSLock()
    private var renderer = Markdown.Renderer()
    func push(_ chunk: String) -> String { lock.withLock { renderer.push(chunk) } }
    func finish() -> String { lock.withLock { renderer.finish() } }
}

/// The answer typed at an approval prompt. Anything that isn't a yes is a no.
enum ApprovalAnswer: Equatable {
    case once, alwaysTool, alwaysServer, everything, no

    /// Pure — unit-tested. `A` (capital) is "everything"; `a` is "always for this tool".
    init(_ typed: String, hasServer: Bool) {
        let raw = typed.trimmingCharacters(in: .whitespaces)
        switch raw == "A" ? "A" : raw.lowercased() {
        case "y", "yes": self = .once
        case "a", "always": self = .alwaysTool
        case "s", "server": self = hasServer ? .alwaysServer : .no
        case "A", "all", "everything": self = .everything
        default: self = .no
        }
    }
}

/// What one request produced.
struct RunOutcome {
    var response: String
    var error: Error?
    var summary: AgentRunSummary?
    var deniedTools: [String]
    var cancelled: Bool { (error as? AgentError) == .cancelled }

    /// Pure — unit-tested. The process exit code (see `sak --help`): 0 done,
    /// 1 error, 3 a tool needed approval and was denied, 4 turn limit,
    /// 130 stopped with Ctrl-C.
    var exitCode: Int32 {
        if !deniedTools.isEmpty { return 3 }
        if let error {
            switch error as? AgentError {
            case .cancelled?: return 130
            case .maxTurnsReached?, .maxTurnsReachedWithSummary?: return 4
            default: return 1
            }
        }
        return 0
    }
}

@MainActor
final class Session {
    let settings: Settings
    let cwd: URL
    var options: SessionOptions
    private(set) var choice: ModelChoice
    private(set) var agent: Agent
    private var provider: any LLMProvider
    private(set) var tools: [any AgentTool] = []
    let stats = Stats()
    let approvals = Approvals()
    /// The model's task list (the todo tool), checked when it says it's done.
    let todo = TodoList()
    /// Servers run_shell left running in the background (/jobs).
    let jobs = Jobs()
    /// The files each request wrote, as they were before it (/undo).
    let undo: UndoJournal
    /// The `## Gate` command from naseem/rules.md, when there is one.
    let gate: Gate?
    /// A builder in talk mode that worked but sent nothing for review is
    /// sent back once to send it (Talk.swift).
    let reviewCheck: ReviewCheck?
    /// Where finished tool output is set aside (the ContextManager's store),
    /// per folder, so a chat continued with -c can still read it back.
    let artifacts: any ArtifactStore
    let context: ProjectContext
    /// The model's context window in use, and where the number came from.
    private(set) var window: (tokens: Int, source: ModelWindows.Source) = (0, .assumed)
    /// MCP servers from mcp.json: their tools and a line or two about them.
    let mcp: MCPServers.Connected

    var console: Console { options.console }

    init(settings: Settings, cwd: URL, choice: ModelChoice, options: SessionOptions) async throws {
        self.settings = settings
        self.cwd = cwd
        self.choice = choice
        self.options = options
        self.context = ProjectContext(projectDirectory: cwd, settings: settings)
        self.undo = UndoJournal(cwd: cwd)
        self.gate = options.readOnly ? nil : Gate.load(projectDirectory: cwd)
        self.reviewCheck = options.talk.flatMap(ReviewCheck.init)
        self.artifacts = Compactor.artifactStore(for: cwd)
        self.mcp = options.noMCP ? MCPServers.Connected() : await MCPServers.connect(projectDirectory: cwd, readOnly: options.readOnly, withNaseem: settings["SAK_NASEEM"] != "0",
                                            trustedProject: options.trustedProject)
        (self.agent, self.provider, self.window) = try await Self.makeAgent(settings: settings, cwd: cwd, choice: choice, options: options,
                                                               context: context, stats: stats, approvals: approvals, todo: todo, jobs: jobs, undo: undo, gate: gate, artifacts: artifacts, mcp: mcp)
        self.tools = await agent.registeredTools()
    }

    // MARK: - Switching

    /// Use a different provider/model. The conversation so far comes along.
    func switchTo(_ newChoice: ModelChoice) async throws {
        let history = agent.conversation.allMessages().filter { $0.role != .system }
        let (newAgent, newProvider, newWindow) = try await Self.makeAgent(settings: settings, cwd: cwd, choice: newChoice, options: options,
                                                               context: context, stats: stats, approvals: approvals, todo: todo, jobs: jobs, undo: undo, gate: gate, artifacts: artifacts, mcp: mcp)
        newAgent.conversation.replaceNonSystemMessages(history)
        agent = newAgent
        provider = newProvider
        window = newWindow
        choice = newChoice
        tools = await agent.registeredTools()
    }

    /// /effort: a new agent at this effort, with the conversation so far.
    func setEffort(_ effort: LLMReasoningEffort?) async throws {
        let before = options.effort
        options.effort = effort
        do { try await switchTo(choice) } catch { options.effort = before; throw error }
    }

    func setAutoApprove(_ on: Bool) async {
        options.autoApprove = on
        approvals.isAuto = on
        await agent.setAutonomousMode(on)
    }

    func clearConversation() { agent.conversation.replaceNonSystemMessages([]) }

    /// Saves the chat and, beside it, what was allowed in it.
    func saveChat(name: String) async throws {
        try await SavedSessions.save(agent, name: name)
        AllowedStore.save(approvals.granted, name: name)
    }

    /// Loads a saved chat and what was allowed in it, for SAK_ALLOW_HOURS
    /// after the first "always" (Allowed.swift). False when there is no such
    /// chat; `line` says what is still allowed, or that it ran out.
    func continueChat(name: String) async -> (found: Bool, line: String?) {
        guard await SavedSessions.load(into: agent, name: name) else { return (false, nil) }
        let (kept, line) = AllowedStore.load(name: name)
            .onContinue(now: Int(Date().timeIntervalSince1970), limit: Granted.hours(settings["SAK_ALLOW_HOURS"]))
        approvals.restore(kept)
        return (true, line)
    }

    // MARK: - Running

    func run(_ prompt: String, streamTo stream: Bool = true, interrupts: Interrupts? = nil) async -> RunOutcome {
        stats.beginRequest()
        todo.beginRequest()
        gate?.beginRequest()
        undo.begin(prompt)
        stats.streamed("\n")
        let agent = self.agent
        let stats = self.stats
        let todo = self.todo
        let gate = self.gate
        let reviewCheck = self.reviewCheck
        let console = self.console
        let told = undo.told(prompt)
        // Markdown becomes bold/code/bullets on a terminal; raw everywhere else.
        let renderer = Console.stdoutColor && stream ? SharedRenderer() : nil
        @Sendable func emit(_ text: String) {
            guard !text.isEmpty else { return }
            FileHandle.standardOutput.write(Data(text.utf8)); stats.streamed(text)
        }
        stats.setFlushStream {
            guard let rest = renderer?.finish(), !rest.isEmpty else { return }
            emit(rest + "\n")
        }
        defer { stats.setFlushStream(nil) }
        // Consume the stream in its own task so Ctrl-C can cancel it mid-answer:
        // the agent's flag alone is only checked between steps.
        let consumer = Task { () -> (String, Error?) in
            var response = ""
            // The model wrote the files /undo put back: it's told first.
            var next: String? = told
            do {
                while let message = next {
                    next = nil
                    for try await chunk in agent.runStreaming(message) {
                        response += chunk
                        if stream { emit(renderer?.push(chunk) ?? chunk) }
                    }
                    if stream, let renderer { emit(renderer.finish()) }
                    if Task.isCancelled { return (response, AgentError.cancelled) }
                    // Said it was done with steps of its plan still open: back
                    // once, to finish them or say which it is leaving and why
                    // (rak's finish check). Not after a "no": that waits for the person.
                    if stats.deniedTools.isEmpty, let note = todo.openNote() {
                        if !stats.streamEndedWithNewline { emit("\n") }
                        console.progress("  (steps of the task list are still open — asking the model to finish them)", .dim)
                        response += "\n\n"
                        next = note
                    } else if stats.deniedTools.isEmpty, let note = gate?.takeNote() {
                        // Edited, and the project's gate hasn't run since (Gate.swift).
                        if !stats.streamEndedWithNewline { emit("\n") }
                        console.progress("  (the project's gate hasn't run since the last edit — asking the model to run it)", .dim)
                        response += "\n\n"
                        next = note
                    } else if stats.deniedTools.isEmpty,
                              let note = reviewCheck?.note(acted: ProjectContext.journalKind(toolsRun: stats.toolsThisRequest) != nil) {
                        if !stats.streamEndedWithNewline { emit("\n") }
                        console.progress("  (nothing was sent for review — asking the builder to send it)", .dim)
                        response += "\n\n"
                        next = note
                    }
                }
                return (response, nil)
            } catch {
                return (response, Task.isCancelled ? AgentError.cancelled : error)
            }
        }
        interrupts?.arm {
            agent.requestCancel()
            consumer.cancel()
        }
        defer { interrupts?.disarm() }
        let (response, failure) = await consumer.value
        if stream, !response.isEmpty, !response.hasSuffix("\n") {
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        // Naseem's journal gets a line for work done, never for a question.
        // In a room several agents would each rewrite the journal: none does.
        if !options.readOnly, options.talk == nil, let kind = ProjectContext.journalKind(toolsRun: stats.toolsThisRequest) {
            let result = failure.map { ($0 as? AgentError) == .cancelled ? "stopped" : "error: \($0)" }
                ?? Self.lastParagraph(response)
            context.appendJournal(request: prompt, outcome: result, kind: kind)
        }
        return RunOutcome(response: response, error: failure, summary: stats.lastSummary,
                          deniedTools: stats.deniedTools)
    }

    /// What the model reads in place of a refused tool's result.
    /// One question at a time: writing helpers run side by side and may ask together.
    nonisolated static let promptLock = NSLock()

    /// Asks the person about one tool call in the terminal and records an
    /// "always" answer in `approvals`. `what` is the call as shown.
    nonisolated static func ask(_ what: String, tool: String, server: String?, approvals: Approvals,
                                newLineFirst: Bool = false) -> ApprovalAnswer {
        promptLock.withLock {
            // An "always" given while this one waited for the lock counts.
            if approvals.isAuto || approvals.isAllowed(tool: tool, server: server) { return .once }
            let scope = server.map { "  [s] all \($0) tools" } ?? ""
            let question = (newLineFirst ? "\n" : "")
                + "? allow \(what)\n  [y]es  [n]o  [a]lways for \(tool)\(scope)  [A] everything this session › "
            FileHandle.standardError.write(Data((Console.stderrColor ? ChangePreview.painted(question, tool: tool) : question).utf8))
            let answer = ApprovalAnswer(Swift.readLine() ?? "", hasServer: server != nil)
            switch answer {
            case .alwaysTool: approvals.allow(tool: tool)
            case .alwaysServer: if let server { approvals.allow(server: server) }
            case .everything: approvals.allowEverything()
            case .once, .no: break
            }
            return answer
        }
    }

    /// --check-only's paragraph, in place of the read-only one: telling the
    /// model both "no commands" and "you have run_shell" would contradict.
    nonisolated static let checkOnlyNote = "CHECK-ONLY MODE: you can read files and search, and run_shell runs tests, "
        + "builds and other checks. The operating system refuses any write to the project folder, so you cannot change "
        + "files: report what must change instead. Build caches (.build, __pycache__ …) and the temporary folder can "
        + "still be written. Background servers are not available. End with a verdict line: PASS or NEEDS CHANGES, and why."

    nonisolated static let refusalNote = "Not run: the user said no to this. Do not retry it and do not do the same thing "
        + "another way. Wait for the user's next message."

    /// The answer's closing summary is usually its last paragraph.
    nonisolated static func lastParagraph(_ text: String) -> String {
        let paragraphs = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return paragraphs.last?.replacingOccurrences(of: "\n", with: " ") ?? "(no answer)"
    }

    // MARK: - Building the agent

    private static func makeAgent(settings: Settings, cwd: URL, choice: ModelChoice, options: SessionOptions,
                                  context: ProjectContext, stats: Stats, approvals: Approvals, todo: TodoList, jobs: Jobs,
                                  undo: UndoJournal, gate: Gate?,
                                  artifacts: any ArtifactStore,
                                  mcp: MCPServers.Connected) async throws
        -> (Agent, any LLMProvider, (tokens: Int, source: ModelWindows.Source)) {
        let provider = try choice.provider.makeProvider(model: choice.model, settings: settings)
        var delegate = DelegateTool(kind: choice.provider, model: choice.model, settings: settings, cwd: cwd,
                                    effort: options.effort, allowed: options.tools, console: options.console)
        delegate.readOnly = options.readOnly
        delegate.approvals = approvals
        delegate.stats = stats
        delegate.gate = gate
        delegate.jobs = jobs
        delegate.undo = undo
        let tools = Self.only(options.tools, from: makeTools(settings: settings, cwd: cwd, readOnly: options.readOnly, checkOnly: options.checkOnly, todo: todo)
                              + [delegate] + mcp.tools)
            .map { tool -> any AgentTool in
                // In a room, the file tools can't reach the room's own files.
                options.talk != nil && ["read_file", "write_file", "edit_file"].contains(tool.name) ? RoomGuardTool(inner: tool, cwd: cwd) : tool
            }
            // The message tools stay whatever --tools says: --talk asked for them.
            + (options.talk.map { [SendMessageTool(member: $0), WaitMessageTool(member: $0)] as [any AgentTool] } ?? [])

        // The model's real window (ModelWindows), known before the agent is
        // built: the context settings depend on it.
        let listed = await ModelWindows.listed(from: provider)
        let picked = ModelWindows.pick(model: choice.model, provider: choice.provider, listed: listed)
        let window = options.context ?? picked.window

        let agent = Agent(config: AgentConfig(
            provider: provider,
            model: choice.model,
            reasoningEffort: options.effort,
            systemPrompt: systemPrompt(cwd: cwd, readOnly: options.readOnly, checkOnly: options.checkOnly, context: context)
                + (options.talk.map { Talk.promptBlock(me: $0.me.name, role: $0.me.role, others: $0.others(), limit: $0.limit) } ?? ""),
            // --tools none: just the model, one call per request.
            maxTurns: options.tools == [] ? 0 : options.maxTurns,
            contextWindow: window,
            // Compaction bounds the history; this cap is only a backstop.
            maxMessages: 2_000,
            tools: tools,
            // Naseem's context handling (SwiftAgentKit's ContextManager): finished
            // tool output is set aside, readable again with artifact_read, and the
            // whole conversation is kept rather than trimmed (Compactor.swift).
            contextManager: Compactor.manager(store: artifacts, window: window, toolTokens: Compactor.toolTokens(tools)),
            autonomousMode: options.autoApprove,
            // A reply's calls run together when every one of them is safe to
            // (reads, and delegate: writing helpers guard their own paths);
            // a batch with an edit or a command stays in the model's order.
            // Off by default in SwiftAgentKit, so writing helpers asked for in
            // one reply ran one after the other (2026-12-01).
            parallelToolCalls: true,
            // Near the window's end, the older middle becomes one summary.
            contextCompactor: Compactor(provider: provider, model: choice.model, todo: todo, maxChars: 60_000),
            compactAtFraction: Compactor.atFraction
        ))

        let ref = AgentRef()
        ref.agent = agent
        if let skills = context.skillStore {
            try await agent.setSkillStore(skills)
            // Switching one off or on changes what later sessions see, so read-only leaves it out.
            if !options.readOnly, !options.checkOnly, let shared = skills as? SharedSkillStore,
               options.tools?.contains("set_skill") ?? true {
                await agent.register(SetSkillTool(store: shared, ref: ref))
            }
        }

        let console = options.console
        let watch = ToolWatch()
        var callbacks = AgentCallbacks()
        let serverOf = mcp.serverOf
        approvals.isAuto = options.autoApprove
        let needsApproval = Set(await agent.registeredTools().filter(\.requiresConfirmation).map(\.name))
        // The approval step runs in beforeTool, ahead of the engine's own gate,
        // so a "no" is recorded as the person's decision. Left to the engine it
        // is a failed tool call, and the engine's repair step then tells the
        // model to "fix these errors": it retried the refused change on the
        // next message (2026-11-10).
        let approvalStep: @Sendable (AgentToolCall) async -> AgentToolResult? = { call in
            stats.flushStream()   // what the model said before this call, shown before it
            guard needsApproval.contains(call.name), !approvals.isAuto else { return nil }
            let server = serverOf[call.name]
            func refuse(_ note: String) -> AgentToolResult {
                stats.denied(call.name)
                ref.agent?.requestCancel()
                return .success(toolCallId: call.id, toolName: call.name, result: note)
            }
            if approvals.isAllowed(tool: call.name, server: server) { approvals.approve(call: call.id); return nil }
            // A "no" ends the request (below). Other calls from the same model
            // turn are refused without asking again.
            if !stats.deniedTools.isEmpty { return refuse(Self.refusalNote) }
            guard isatty(STDIN_FILENO) != 0 else {
                // Nobody to ask (a script or CI): stop now rather than let the
                // model try other ways around the refusal. Exit code 3 says why.
                console.progress("  \(call.name) needs approval and there's no terminal to ask — stopping", .yellow)
                return refuse("Not run: this needs the user's approval and nobody is here to give it. Do not try another way.")
            }
            let answer = Self.ask(ChangePreview.question(call), tool: call.name, server: server, approvals: approvals,
                                  newLineFirst: !stats.streamEndedWithNewline)
            stats.streamed("\n")   // the answer ended the line
            switch answer {
            case .once, .alwaysTool, .alwaysServer, .everything: break
            case .no:
                // "No" means stop and wait for the person, as in one-shot mode:
                // left running, the model tries the same change another way
                // (write_file refused → echo > file with run_shell).
                return refuse(Self.refusalNote)
            }
            approvals.approve(call: call.id)
            return nil
        }
        // A file a call may now change is kept first, for /undo.
        callbacks.beforeTool = { call, _ in
            let refused = await approvalStep(call)
            if refused == nil { undo.before(call) }
            return refused
        }
        callbacks.afterTool = { call, result, _ in
            if !result.isError { undo.after(call) }
            return nil
        }
        // The engine's gate comes after beforeTool: it passes only what the
        // step above approved.
        callbacks.onToolConfirmation = { call, _ in approvals.takeApproval(call: call.id) }
        try await agent.setCallbacks(callbacks)

        agent.onEvent { event in
            switch event {
            case .llmCallCompleted(_, let response):
                stats.add(response.usage)
            case .toolExecutionStarted(let call):
                stats.toolCalled(call.name)
                if !stats.streamEndedWithNewline { console.progress("", .dim); stats.streamed("\n") }
                console.progress("→ \(describe(call, compact: true))", .cyan)
                watch.started(call, console: console)
            case .toolExecutionFinished(let call, let result):
                watch.finished(call)
                let shellCommand = call.name == "run_shell" ? call.parameters["command"].map { String(describing: $0.value) } : nil
                if let shellCommand {
                    gate?.noteShell(shellCommand)
                    if !result.isError { jobs.record(command: shellCommand, result: result.result) }
                }
                if ["edit_file", "write_file", "patch_file"].contains(call.name), !result.isError, !stats.deniedTools.contains(call.name) {
                    gate?.noteEdit()
                }
                if stats.deniedTools.contains(call.name) {
                    console.progress("  ✗ not allowed", .yellow)
                } else if call.name == "todo", !result.isError {
                    // The plan, one step a line: squeezed onto one line it can't be read.
                    for line in result.result.split(separator: "\n").dropFirst() { console.progress("  \(line)", .dim) }
                } else {
                    console.progress("  \(result.isError ? "✗" : "✓") \(oneLine(result.result))", result.isError ? .red : .dim)
                }
            case .llmCallRetrying(_, let attempt, let error):
                console.progress("  retrying model call (\(attempt)): \(oneLine(error))", .yellow)
            case .loopDetected(let signature, _, _):
                console.progress("  loop detected: \(oneLine(signature))", .yellow)
            case .contextCompacted(let before, let after, _):
                console.progress("  context compacted: \(before) → \(after) tokens", .dim)
            case .finished(let summary):
                stats.finished(summary)
            default:
                break
            }
        }
        agent.conversation.contextWindow = window
        return (agent, provider, (window, picked.source))
    }

    /// Pure — unit-tested. --tools: only the named ones, in the order they
    /// were built; nil keeps them all.
    nonisolated static func only(_ names: [String]?, from tools: [any AgentTool]) -> [any AgentTool] {
        guard let names else { return tools }
        return tools.filter { names.contains($0.name) }
    }

    /// Pure — unit-tested. Names given to --tools that no tool has, for a
    /// warning: a typo would otherwise just quietly drop the tool.
    nonisolated static func unknownTools(_ names: [String]?, available: [String]) -> [String] {
        (names ?? []).filter { !available.contains($0) }
    }

    nonisolated static func makeTools(settings: Settings, cwd: URL, readOnly: Bool, checkOnly: Bool = false,
                                      todo: TodoList = TodoList()) -> [any AgentTool] {
        // File tools may only touch the folder sak was started in.
        let policy = FileToolPolicy(allowedRoots: [cwd])
        var tools: [any AgentTool] = [
            ListDirTool(policy: policy),
            SearchFilesTool(policy: policy),
            FileReadTool(policy: policy),
            CodeMapTool(policy: policy),
            FetchURLTool(),
            TodoTool(list: todo),
        ]
        if !readOnly {
            tools += [
                FileWriteTool(policy: policy),
                EditFileTool(policy: policy),
                ShellTool(defaultWorkingDirectory: cwd),
            ]
        } else if checkOnly {
            // A checker (rak's --check-only): tests and builds run, but the
            // sandbox refuses any write to the project, so it can't "fix"
            // what it reviews.
            tools.append(LaneShellTool(inner: ShellTool(defaultWorkingDirectory: cwd),
                                       profile: Sandbox.profile(locked: [Lanes.real(cwd)], open: []),
                                       allowBackground: false))
        }
        if let key = settings["TAVILY_API_KEY"] {
            tools.append(TavilySearchTool(apiKey: key))
        }
        return tools
    }

    /// The standing instructions. The lines after "Make the code pass the
    /// tests" came back from rak (sak's Rust sibling), each from a failure seen
    /// on benchmark tasks: claims of checks never run, a missed detail of the
    /// request, a changed signature the grader called, a test that encoded the
    /// model's own misreading, and work past the point of done.
    nonisolated static func systemPrompt(cwd: URL, readOnly: Bool, checkOnly: Bool = false, context: ProjectContext) -> String {
        var prompt = """
        You are sak, a coding agent working in a terminal on macOS, built on SwiftAgentKit.
        The project folder is \(cwd.path). Relative paths resolve there.
        Look before you change: list and read files first. Make focused edits. In a large or unfamiliar \
        project, start with code_map, then read only the lines you need.
        For a task with several steps, start with a short plan in the todo tool: each step a requirement of the \
        request you can check. Keep thinking short; the plan is where it goes. Tick steps off as you go; when all \
        are done and checked, answer.
        Sub-agents (the delegate tool): use them when a task splits into independent parts. Parts that change \
        different folders or files (frontend and backend, code and docs) go to writing helpers side by side: \
        several delegate calls in one reply, each with `task` and its own `writes` paths, which must not overlap. \
        Research whose steps you don't need to see (a sweep over many files, how something works across the \
        codebase) goes to read-only helpers (`questions`). Don't delegate a small or one-file change, or parts \
        that depend on each other's results: do those yourself. A helper sees nothing of this conversation: give \
        it the whole task and its context. When writers finish, read each report, then build or test the combined \
        result yourself before saying it works.
        After changing code, build or test it with run_shell when that makes sense.
        Save steps: make independent tool calls together in one reply, and put related shell commands in one \
        run_shell call (a && b) instead of one call each.
        Answer concisely; Markdown is fine (headings, bullets, code).
        Make the code pass the tests, never the tests pass the code: don't edit or delete a test you were asked to \
        make pass; adding a test is fine. If a test looks wrong, say so and stop.
        Report only what happened: say you ran, tested or verified something only if a command you ran in this \
        conversation did it, and say whether it passed. A screenshot or log you have not looked at checks nothing. \
        Say plainly what you could not check, and why.
        Before you answer, read the request again and check each thing it asks for against what you made: \
        names, paths, formats, and the cases it mentions. Fix what is missing.
        Code others will call is a contract: keep the names, arguments and file layout that the request, the \
        docs or the code's own structure imply, and the usual form for that kind of code; don't change a \
        signature because another form scored better in your own check.
        When the request describes symptoms or rules, check each one with a case built from its own words, not \
        from your idea of the bug; a test you wrote checks only your reading. Where the docs and the code \
        disagree, the docs win unless the request says otherwise.
        Know when you are done: once what was asked works and you have checked it, stop and answer. Don't take \
        on work nobody asked for (speed-ups, extra cases, polish, deeper tests of what already passes); name it \
        in your summary as a possible next step instead.
        Finish with a short summary of what you did.
        """
        if readOnly, checkOnly {
            prompt += "\n\n" + checkOnlyNote
        } else if readOnly {
            prompt += "\n\nYou are in READ-ONLY mode: you can read files and search, but not edit files or run commands. Report what you find and what you would change."
        }
        if let notes = context.promptSection() {
            prompt += "\n\n" + notes
        }
        return prompt
    }
}

/// `edit_file path=… old_text=… new_text=…` for the approval prompt; the
/// compact form (progress lines) shows an edit as its file and line counts,
/// a write as its file and size — the texts themselves made the lines
/// unreadable (2026-11-09).
func describe(_ call: AgentToolCall, compact: Bool = false) -> String {
    let p = call.parameters
    func str(_ k: String) -> String? { p[k].map { String(describing: $0.value) } }
    if compact, call.name == "edit_file", let path = str("path") {
        let old = str("old_text") ?? "", new = str("new_text") ?? ""
        return "edit_file \(path)  (\(old.split(separator: "\n", omittingEmptySubsequences: false).count) → \(new.split(separator: "\n", omittingEmptySubsequences: false).count) lines)"
    }
    if compact, call.name == "todo" {
        // The list itself is shown under the call, one step a line.
        let steps = (p["steps"]?.value as? [Any] ?? []).compactMap(TodoList.parse)
        return "todo  (\(steps.filter { $0.status == .done }.count)/\(steps.count) done)"
    }
    if compact, call.name == "write_file", let path = str("path") {
        return "write_file \(path)  (\((str("content") ?? "").utf8.count) bytes)"
    }
    let args = p.sorted { $0.key < $1.key }
        .map { "\($0.key)=\(oneLine(String(describing: $0.value.value), max: compact ? 60 : 160))" }
        .joined(separator: " ")
    return "\(call.name) \(args)"
}
