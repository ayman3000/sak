// delegate (from rak, sak's Rust sibling): hands work to helper agents, each
// with a fresh context; only their answers come back, so a wide search or a
// long read doesn't fill the main conversation.
//
// - `questions`: read-only helpers, side by side. They can list, search and
//   read files, map the code and fetch pages, never change anything.
// - `task` with `writes` (rak alpha.48): a writing helper that may also edit
//   files and run commands, but only change the paths it owns (Lanes.swift).
//   Several delegate calls in one reply run at the same time, one writer each,
//   and writers running together must own separate paths. Every edit or
//   command a writer makes is approved like the main agent's own.
//
// No helper can delegate again, and a --tools list holds for it too.

import Foundation
import SwiftAgentKit
import SwiftAgentKitTools
import LLMProviderKit

struct DelegateTool: AgentTool {
    let name = "delegate"
    let description = """
    Hand work to helper agents with a fresh context; only their final answers come back. They see NONE of this \
    conversation: put everything a helper needs in its question or task (paths, names, what to report). \
    Read-only: `questions`, one per helper, run side by side; each can list, search and read files, use code_map \
    and fetch pages, but change nothing. Use it for research whose steps you don't need to see. \
    Writing: `task` plus `writes` (the files or folders it owns, e.g. ["frontend"]) gives a worker that may also \
    edit files and run commands, but change only inside those paths — use it for separate work, such as one helper \
    for the frontend and one for the backend, by making several delegate calls in one reply (they run at the same \
    time; their `writes` must not overlap). Not worth it for a small or one-file change. Review what a writer \
    changed before you rely on it.
    """
    let parameters = ToolParameters(
        properties: [
            "questions": ToolParameterProperty(
                type: "array",
                description: "Read-only: one question per helper (at most \(DelegateTool.maxHelpers)), each complete on its own.",
                itemsType: "string"),
            "task": ToolParameterProperty(
                type: "string",
                description: "One whole task for one helper, with the context it needs. With `writes` the helper may change files."),
            "writes": ToolParameterProperty(
                type: "array",
                description: "With `task`: the files or folders this helper owns and may change. Omit for a read-only helper.",
                itemsType: "string"),
        ],
        required: [])
    var inputExamples: [String] { [
        #"{"questions": ["In /Users/me/app, where is the session token refreshed? Give file:line and how it is triggered."]}"#,
        #"{"task": "Add a /health endpoint to backend/server.py that returns {\"ok\": true}, with a test; run the backend tests.", "writes": ["backend"]}"#,
    ] }
    // Writers change files, but each guards its own paths (ActiveLanes), so
    // several delegate calls in one reply may run at the same time.
    var isReadOnly: Bool { false }
    var isConcurrencySafe: Bool { true }
    var retriesTransientFailures: Bool { false }

    static let maxHelpers = 4
    static let maxTurns = 15
    /// A writer does more than look: building and testing take turns.
    static let maxWriterTurns = 40

    let kind: ProviderKind
    let model: String
    let settings: Settings
    let cwd: URL
    let effort: LLMReasoningEffort?
    /// --tools: what a helper may use too (nil: every tool it would have).
    let allowed: [String]?
    let console: Console
    /// --read-only: no writing helpers.
    var readOnly = false
    var approvals = Approvals()
    var stats: Stats? = nil
    var gate: Gate? = nil
    var jobs: Jobs? = nil
    /// A writing helper's edits are the request's, taken back with it (/undo).
    var undo: UndoJournal? = nil
    var lanes = ActiveLanes()

    func execute(parameters: [String: Any]) async throws -> AgentToolResult {
        let writes = Lanes.paths(parameters["writes"])
        let task = (parameters["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !writes.isEmpty {
            guard !task.isEmpty else {
                return .error(toolCallId: "", toolName: name, message: "`writes` needs a `task`: the work for the helper that owns those paths.")
            }
            return await write(task, lanes: writes)
        }
        var questions = Self.questions(parameters["questions"])
        if !task.isEmpty { questions.insert(task, at: 0) }
        guard !questions.isEmpty else {
            return .error(toolCallId: "", toolName: name, message: "Give `questions` (a list) for read-only helpers, or `task` with `writes` for a writing helper.")
        }
        let asked = Array(questions.prefix(Self.maxHelpers))
        let answers = await withTaskGroup(of: (Int, String).self) { group in
            for (i, question) in asked.enumerated() {
                group.addTask { (i, await self.answer(question, number: i + 1, of: asked.count)) }
            }
            var out = [String](repeating: "", count: asked.count)
            for await (i, answer) in group { out[i] = answer }
            return out
        }
        var text = Self.combine(asked, answers)
        if questions.count > asked.count {
            text += "\n\n(Only the first \(Self.maxHelpers) questions were asked; ask the rest in another call.)"
        }
        return .success(toolCallId: "", toolName: name, result: text)
    }

    // MARK: - Read-only helpers

    private func answer(_ question: String, number: Int, of count: Int) async -> String {
        let label = count > 1 ? "helper \(number)" : "helper"
        do {
            let tools = Session.only(allowed, from: Session.makeTools(settings: settings, cwd: cwd, readOnly: true))
            let child = try await makeChild(tools: tools, prompt: Self.helperPrompt(cwd: cwd), maxTurns: Self.maxTurns, label: label)
            let reply = try await run(child, question)
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "(the helper gave no answer)" : trimmed
        } catch {
            return "(the helper failed: \(error))"
        }
    }

    // MARK: - Writing helpers

    private func write(_ task: String, lanes paths: [String]) async -> AgentToolResult {
        func refuse(_ why: String) -> AgentToolResult { .error(toolCallId: "", toolName: name, message: why) }
        if readOnly { return refuse("Writing helpers are off in read-only mode; ask with `questions` instead.") }
        let urls = paths.map { Lanes.resolve($0, in: cwd) }
        if let why = Lanes.problem(urls, project: cwd) { return refuse(why) }
        let ticket: Int
        switch lanes.claim(urls) {
        case .failure(let refusal): return refuse(refusal.message)
        case .success(let t): ticket = t
        }
        defer { lanes.release(ticket) }

        let label = Self.label(paths)
        let tally = Tally()
        let refused = RefusedCall()
        do {
            let child = try await makeChild(tools: writerTools(lanes: urls), prompt: Self.writerPrompt(cwd: cwd, lanes: paths),
                                      maxTurns: Self.maxWriterTurns, label: label, tally: tally, refused: refused)
            let reply = try await run(child, task).trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = refused.tool == nil && !reply.isEmpty
            console.progress("  \(ok ? "✓" : "✗") [\(label)] \(tally.line(ok: ok, toolCalls: tally.toolCalls))", ok ? .dim : .yellow)
            if let tool = refused.tool {
                return refuse("The person did not approve the helper's \(tool), so the helper stopped there; nothing was changed by that call. "
                    + "Don't try to make the change another way: tell the person what was not done.\n\(tally.footer)")
            }
            if reply.isEmpty { return refuse("The helper ended with an empty reply. Look at what it changed yourself.\n\(tally.footer)") }
            return .success(toolCallId: "", toolName: name, result: "\(reply)\n\(tally.footer)")
        } catch {
            console.progress("  ✗ [\(label)] \(tally.line(ok: false, toolCalls: tally.toolCalls))", .yellow)
            return refuse("The helper failed: \(error)\n\(tally.footer)")
        }
    }

    /// Read tools on the whole project; write tools and the shell only in the lanes.
    private func writerTools(lanes: [URL]) -> [any AgentTool] {
        let read = Session.makeTools(settings: settings, cwd: cwd, readOnly: true).filter { $0.name != "todo" }
        let lane = FileToolPolicy(allowedRoots: lanes, baseDirectory: cwd)
        var tools = read + [FileWriteTool(policy: lane), EditFileTool(policy: lane)] as [any AgentTool]
        // Without the sandbox the shell can't be fenced, so the helper gets none.
        if Sandbox.works {
            let profile = Sandbox.profile(locked: [Lanes.real(cwd)], open: lanes.map(Lanes.real))
            tools.append(LaneShellTool(inner: ShellTool(defaultWorkingDirectory: cwd), profile: profile))
        }
        return Session.only(allowed, from: tools)
    }

    // MARK: - Running a helper

    private func makeChild(tools: [any AgentTool], prompt: String, maxTurns: Int, label: String,
                           tally: Tally? = nil, refused: RefusedCall? = nil) async throws -> Agent {
        let provider = try kind.makeProvider(model: model, settings: settings)
        let child = Agent(config: AgentConfig(
            provider: provider, model: model, reasoningEffort: effort,
            systemPrompt: prompt,
            maxTurns: maxTurns, contextWindow: ModelWindows.fallback(kind), maxMessages: 400, tools: tools,
            // Like the main agent: finished output set aside, not trimmed away.
            contextManager: ContextManager()))
        let console = self.console, stats = self.stats, gate = self.gate, jobs = self.jobs, cwd = self.cwd
        child.onEvent { event in
            switch event {
            case .toolExecutionStarted(let call):
                tally?.started()
                console.progress("  ↳ \(label): \(describe(call, compact: true))", .dim)
            case .toolExecutionFinished(let call, let result):
                guard let tally, refused?.tool == nil else { break }
                let command = call.name == "run_shell" ? call.parameters["command"].map { String(describing: $0.value) } : nil
                if let command {
                    gate?.noteShell(command)
                    if !result.isError { jobs?.record(command: command, result: result.result) }
                    tally.ran(command, ok: Tally.succeeded(result))
                } else if ["edit_file", "write_file"].contains(call.name), !result.isError,
                          let path = call.parameters["path"].map({ String(describing: $0.value) }) {
                    gate?.noteEdit()
                    tally.changed(Self.relative(path, to: cwd))
                }
                if result.isError { console.progress("    ✗ \(oneLine(result.result, max: 100))", .yellow) }
            case .llmCallCompleted(_, let response):
                stats?.add(response.usage)
            default: break
            }
        }
        guard let refused else { return child }
        // A writer's edits and commands ask the person, like the main agent's.
        let approvals = self.approvals, undo = self.undo
        let needsApproval = Set(tools.filter(\.requiresConfirmation).map(\.name))
        let weak = WeakAgent(child)
        var callbacks = AgentCallbacks()
        callbacks.beforeTool = { call, _ in
            guard needsApproval.contains(call.name) else { undo?.before(call); return nil }
            let allowed: Bool
            if approvals.isAuto || approvals.isAllowed(tool: call.name, server: nil) {
                allowed = true
            } else if isatty(STDIN_FILENO) == 0 {
                allowed = false
            } else {
                allowed = Session.ask("[\(label)] \(ChangePreview.question(call))", tool: call.name, server: nil, approvals: approvals) != .no
            }
            if allowed { approvals.approve(call: call.id); undo?.before(call); return nil }
            refused.note(call.name)
            weak.agent?.requestCancel()
            return .success(toolCallId: call.id, toolName: call.name, result: Session.refusalNote)
        }
        callbacks.afterTool = { call, result, _ in
            if !result.isError { undo?.after(call) }
            return nil
        }
        callbacks.onToolConfirmation = { call, _ in approvals.takeApproval(call: call.id) }
        try await child.setCallbacks(callbacks)
        return child
    }

    private func run(_ child: Agent, _ text: String) async throws -> String {
        try await withTaskCancellationHandler {
            try await child.run(text)
        } onCancel: {
            child.requestCancel()
        }
    }

    // MARK: - Pure (unit-tested)

    /// The questions from the call: a list, or one question given as text.
    static func questions(_ value: Any?) -> [String] {
        let raw: [String] = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func combine(_ questions: [String], _ answers: [String]) -> String {
        guard questions.count > 1 else { return answers.first ?? "" }
        return zip(questions, answers).enumerated().map { i, pair in
            "## Question \(i + 1): \(oneLine(pair.0, max: 120))\n\n\(pair.1)"
        }.joined(separator: "\n\n")
    }

    /// Pure — unit-tested. A path as the project sees it: `backend/api.py`,
    /// whether the model wrote it relative or in full (under either spelling
    /// of a /private folder).
    static func relative(_ path: String, to cwd: URL) -> String {
        for root in [cwd.path, Lanes.real(cwd).path, cwd.standardizedFileURL.resolvingSymlinksInPath().path] {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        }
        return path
    }

    /// A writer's tag in the progress lines: its paths.
    static func label(_ lanes: [String]) -> String { oneLine(lanes.joined(separator: ", "), max: 40) }

    static func helperPrompt(cwd: URL) -> String {
        """
        You are a read-only helper of sak, a coding agent. The project folder is \(cwd.path); relative paths \
        resolve there. You can list, search and read files, use code_map, and fetch pages; you cannot change \
        anything. Answer the one question you are given. Your final message goes back to the agent that asked, \
        not to a person: make it complete on its own, with the facts, file paths and line numbers you found, \
        and say plainly what you could not find. Make independent tool calls together in one reply.
        """
    }

    static func writerPrompt(cwd: URL, lanes: [String]) -> String {
        """
        You are a working helper of sak, a coding agent: another agent gave you one task and sees only your final \
        reply. The project folder is \(cwd.path); relative paths resolve there. You may read the whole project, but \
        change files only inside your assigned paths: \(lanes.map { "`\($0)`" }.joined(separator: ", ")). Everything \
        else is read-only, and other helpers may be working elsewhere at the same time. Edit with edit_file (small \
        exact replacements) or write_file (new files). Shell commands, if you have run_shell, run in a sandbox that \
        refuses writes outside your paths. Do the work, run the relevant checks, then reply with: what you changed \
        (file paths), the commands you ran with their real results, and anything left undone or needing a change \
        outside your paths. Never claim a check you did not run.
        """
    }
}

/// What a writing helper did, from its finished calls: shown as one line when
/// it finishes, and as a footer on its answer.
final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String] = []
    private var commands: [(String, Bool)] = []
    private var calls = 0

    var toolCalls: Int { lock.withLock { calls } }
    func started() { lock.withLock { calls += 1 } }
    func changed(_ path: String) { lock.withLock { if !files.contains(path) { files.append(path) } } }
    func ran(_ command: String, ok: Bool) { lock.withLock { commands.append((command, ok)) } }

    /// Pure — unit-tested. A run_shell result that passed: run_shell reports a
    /// failing command as a finished call, its first line tells ("exit 1 …").
    static func succeeded(_ result: AgentToolResult) -> Bool {
        !result.isError && (result.result.hasPrefix("exit 0") || result.result.hasPrefix("started in background"))
    }

    var footer: String {
        let (f, c) = lock.withLock { (files, commands) }
        return "[helper: changed \(f.isEmpty ? "nothing" : f.joined(separator: ", ")); "
            + "\(c.count) command\(c.count == 1 ? "" : "s"), \(c.filter { !$0.1 }.count) failed]"
    }

    /// Pure — unit-tested. "done · 1 file changed · ran 2 commands (1 failed) ·
    /// 6 tool calls · backend/api.py · swift test ✓": counts first, so a
    /// narrow terminal that cuts the line still shows them.
    func line(ok: Bool, toolCalls: Int) -> String {
        let (files, commands) = lock.withLock { (self.files, self.commands) }
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        var head = "\(ok ? "done" : "failed") · \(plural(files.count, "file")) changed · ran \(plural(commands.count, "command"))"
        let failed = commands.filter { !$0.1 }.count
        if failed > 0 { head += " (\(failed) failed)" }
        var parts = [head, plural(toolCalls, "tool call")]
        if !files.isEmpty { parts.append(oneLine(files.joined(separator: ", "), max: 60)) }
        if !commands.isEmpty {
            parts.append(oneLine(commands.map { "\(oneLine($0.0, max: 30)) \($0.1 ? "✓" : "✗")" }.joined(separator: "; "), max: 70))
        }
        return parts.joined(separator: " · ")
    }
}

/// The tool a writer was refused, if any.
final class RefusedCall: @unchecked Sendable {
    private let lock = NSLock()
    private var name: String?
    var tool: String? { lock.withLock { name } }
    func note(_ tool: String) { lock.withLock { if name == nil { name = tool } } }
}

final class WeakAgent: @unchecked Sendable {
    weak var agent: Agent?
    init(_ agent: Agent) { self.agent = agent }
}
