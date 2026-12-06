// sak — a terminal coding agent for Apple developers, built on SwiftAgentKit.
//
//   sak                          chat in the current folder (/help for commands)
//   sak "fix the failing test"   one request, then exit
//   swift test 2>&1 | sak "why does this fail?"     piped input
//   sak --read-only --json "review this repo"       for scripts and CI
//
// Settings (API keys, SAK_PROVIDER, SAK_MODEL) come from the environment,
// ./.env or ~/.config/sak/.env — see DotEnv.swift.

import Foundation
import SwiftAgentKit
import LLMProviderKit

let version = "0.3.0-alpha"

// MARK: - Arguments

struct Arguments {
    var provider: ProviderKind?
    var model: String?
    var autoApprove = false
    var readOnly = false
    var checkOnly = false
    var maxTurns = 30
    /// --turns was given (talk mode otherwise lifts the limit).
    var turnsGiven = false
    /// --talk (or --name, --role, --talk-limit): join this folder's room.
    var talk = false
    var talkName: String?
    var talkRole = ""
    var talkLimit = Talk.defaultLimit
    var json = false
    var quiet = false
    var continueLast = false
    var trust = false
    /// -C: the project folder (default: where sak was started).
    var cwd: String?
    var noMCP = false
    /// --tools a,b: only these tools; an empty list (--tools none) is none at all.
    var tools: [String]?
    var effort: LLMReasoningEffort?
    /// --context: the model's window in tokens, when sak's guess is wrong.
    var context: Int?
    var promptWords: [String] = []
}

/// What `--max-turns 0` (no limit) becomes: SwiftAgentKit reads 0 as "one
/// model call, no tools", so "no limit" is a number no request reaches.
nonisolated(unsafe) let unlimitedTurns = 100_000

/// Pure — unit-tested. `--tools` as names: "none" is no tools at all.
func toolList(_ text: String) -> [String] {
    let names = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return names.count == 1 && names[0].lowercased() == "none" ? [] : names
}

func usage() -> String {
    """
    sak \(version) — a coding agent for your terminal, built on SwiftAgentKit

    usage: sak [options] [prompt…]

      With no prompt, starts a chat (type /help inside). With a prompt, or with
      input piped in, runs one request and exits.

    options:
      -P, --provider NAME   ollama, ollama-cloud, anthropic, openai, openrouter, huggingface,
                            groq, deepseek, mistral, gemini, zai, zai-coding, lmstudio,
                            llamacpp, vllm (a model with -m, or picked from a list in a chat)
      -m, --model NAME      model id (e.g. claude-opus-5-5, kimi-k2.6:cloud)
      -y, --yes, --auto     approve edits, shell commands and MCP tools without asking
                            (auto mode; SAK_AUTO=1 in .env or the environment does the same)
      --effort LEVEL        reasoning effort: none, minimal, low, medium, high, xhigh or max
                            (for models that think; others ignore it)
      --context N           the model's context window in tokens, when sak's guess is wrong
      -r, --read-only       no edit or shell tools — safe for CI and reviews
      --check-only          a reviewer: read-only, but runs tests and builds in a sandbox
                            that refuses any write to the project (macOS sandbox-exec)
      --tools LIST          only these tools, comma-separated (read_file,search_files);
                            none: no tools at all, just the model
      --no-mcp              don't start the MCP servers (mcp.json, Naseem's) for this run
      --talk                join this folder's room: agents in one folder message each other
                            (send_message, wait_message; see `sak talk --help`)
      --name NAME           this agent's name in the room (implies --talk)
      --role TEXT           one line the other agents see next to the name; builder
                            or reviewer also gives the agent that job (a reviewer's
                            chat starts with its request ready)
      --talk-limit N        messages this agent may send (default 40; 0: no limit)
      -c, --continue        continue this folder's last chat
      -C, --cwd DIR         the project folder (default: where sak was started)
      --json                print one JSON result (for scripts); progress → stderr
      -q, --quiet           no progress lines, only the answer
      --max-turns N         model calls allowed per request (default 30; 0: no limit).
                            --turns N is the same
      --trust               use this folder's own .env settings and .sak/mcp.json for
                            this run without asking (a new folder is asked once, in a terminal)
      -v, -V, --version     print the version
      -h, --help            this help

    exit codes:
      0 done · 1 error · 2 bad usage or missing key · 3 a tool needed approval
      and was denied · 4 hit the turn limit · 130 stopped with Ctrl-C

    settings: ~/.config/sak/.env (or ./.env) — each provider's own key (ANTHROPIC_API_KEY,
    OPENAI_API_KEY, GEMINI_API_KEY, OPENROUTER_API_KEY, OLLAMA_API_KEY, HF_TOKEN,
    GROQ_API_KEY, DEEPSEEK_API_KEY, MISTRAL_API_KEY, ZAI_API_KEY), TAVILY_API_KEY,
    SAK_PROVIDER, SAK_MODEL, OLLAMA_HOST
    """
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    Console().error("sak: \(message)")
    exit(code)
}

/// A mistake on the command line: said, with where to look, and exit 2.
func usageError(_ message: String) -> Never {
    fail("\(message)\nTry `sak --help`.")
}

func parseArguments(_ argv: [String] = Array(CommandLine.arguments.dropFirst())) -> Arguments {
    var parsed = Arguments()
    var args = argv[...]
    while let arg = args.popFirst() {
        switch arg {
        case "-P", "--provider":
            guard let value = args.popFirst() else { usageError("--provider needs a name") }
            guard let kind = ProviderKind(alias: value) else {
                usageError("unknown provider '\(value)' — use one of: \(ProviderKind.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            parsed.provider = kind
        case "-m", "--model":
            guard let value = args.popFirst() else { usageError("--model needs a name") }
            parsed.model = value
        case "-y", "--yes", "--auto": parsed.autoApprove = true
        case "-r", "--read-only": parsed.readOnly = true
        case "--check-only": (parsed.readOnly, parsed.checkOnly) = (true, true)
        case "--talk": parsed.talk = true
        case "--name":
            guard let value = args.popFirst() else { usageError("--name needs a name") }
            (parsed.talk, parsed.talkName) = (true, value)
        case "--role":
            guard let value = args.popFirst() else { usageError("--role needs a line of text") }
            (parsed.talk, parsed.talkRole) = (true, value)
        case "--talk-limit":
            (parsed.talk, parsed.talkLimit) = (true, number(arg, args.popFirst(), min: 0))
        case "-c", "--continue": parsed.continueLast = true
        case "--json": parsed.json = true
        case "--trust": parsed.trust = true
        case "--no-mcp": parsed.noMCP = true
        case "-C", "--cwd":
            guard let value = args.popFirst() else { usageError("\(arg) needs a folder") }
            parsed.cwd = value
        case "--tools":
            guard let value = args.popFirst() else { usageError("--tools needs a list (or none)") }
            parsed.tools = toolList(value)
        case "--effort":
            let value = args.popFirst() ?? ""
            guard let level = Commands.effortLevel(value) else {
                usageError("--effort is none, minimal, low, medium, high, xhigh or max")
            }
            parsed.effort = level
        case "--context":
            parsed.context = number(arg, args.popFirst(), min: 1_000)
        case "-q", "--quiet": parsed.quiet = true
        case "--turns", "--max-turns":
            let n = number(arg, args.popFirst(), min: 0)
            parsed.maxTurns = n == 0 ? unlimitedTurns : n
            parsed.turnsGiven = true
        case "-v", "-V", "--version":
            print("sak \(version)")
            exit(0)
        case "-h", "--help":
            print(usage())
            exit(0)
        case "--":
            parsed.promptWords += args
            args = []
        default:
            if arg.hasPrefix("-"), arg.count > 1, parsed.promptWords.isEmpty {
                usageError("unknown option \(arg)")
            }
            parsed.promptWords.append(arg)
        }
    }
    return parsed
}

/// A flag's number, or a usage error that says what came instead.
func number(_ flag: String, _ value: String?, min: Int) -> Int {
    guard let value else { usageError("\(flag) needs a number") }
    guard let n = Int(value), n >= min else {
        usageError("\(flag) needs a number\(min > 0 ? " of at least \(min)" : ""), not `\(value)`")
    }
    return n
}

/// Flags win, then the last /model choice, then the model last used with
/// that provider, then SAK_PROVIDER / SAK_MODEL, then the provider's default.
/// The provider alone when nothing names a model and it has no default
/// (Groq, LM Studio… — see ProviderKind.defaultModel).
func resolveChoice(_ args: Arguments, settings: Settings, saved: ModelChoice? = ModelChoice.saved(),
                   last: [String: String] = ModelChoice.lastModels()) -> (provider: ProviderKind, model: String?) {
    let configured = settings["SAK_PROVIDER"].flatMap(ProviderKind.init(alias:))
    let provider = args.provider ?? saved?.provider ?? configured ?? .ollama
    let model = args.model
        ?? (saved?.provider == provider ? saved?.model : nil)
        ?? last[provider.rawValue]
        ?? (configured == provider || (configured == nil && provider == .ollama) ? settings["SAK_MODEL"] : nil)
        ?? provider.defaultModel
    return (provider, model)
}

// MARK: - Start

// `sak __mic LANGUAGE`: /mic's helper, started as its own app (Mic.swift).
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == Mic.helperCommand {
    await Mic.helperMain(language: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "")
}

// `sak talk log|who|say|clear`: the person's side of a room (Talk.swift).
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "talk",
   TalkCommand.isCommand(Array(CommandLine.arguments.dropFirst(2))) {
    TalkCommand.run(Array(CommandLine.arguments.dropFirst(2)))
}

let args = parseArguments()
// -C: work in another folder, as if sak were started there (run_shell
// commands included).
if let dir = args.cwd {
    let path = (dir as NSString).expandingTildeInPath
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
          FileManager.default.changeCurrentDirectoryPath(path) else { usageError("--cwd: \(dir) is not a folder") }
}
let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
// A cloned repository's own .env settings and MCP servers wait until the
// folder is trusted (Trust.swift). Asked only with someone at the terminal.
let trust = Trust.decide(cwd, forced: args.trust,
                         canAsk: isatty(STDIN_FILENO) != 0 && isatty(STDERR_FILENO) != 0)
if let note = trust.note { Console(progressToStderr: true).progress(note, .yellow) }   // stdout stays the answer's
let settings = Settings(projectDirectory: cwd, trustedProject: trust.trusted)
let resolved = resolveChoice(args, settings: settings)

// Piped input becomes part of the request: `git diff | sak "review this"`.
let stdinIsTTY = isatty(STDIN_FILENO) != 0
let piped = stdinIsTTY ? "" : readPipedInput()
let oneShot = !args.promptWords.isEmpty || !piped.isEmpty || args.json || !stdinIsTTY

/// What was piped in, or "" when the pipe is open but nothing is coming — a
/// launcher (an app's Process, a cron job, a CI step) often leaves stdin
/// attached without writing to it, and reading to EOF then waits forever
/// (sak 0.2 did; a smoke run hung on its first request). A real pipe has
/// its data within a moment; we give it a quarter second, then read to EOF
/// only if something arrived.
func readPipedInput(fd: Int32 = STDIN_FILENO, waitMilliseconds: Int32 = 250) -> String {
    var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
    let ready = poll(&fds, 1, waitMilliseconds)
    guard ready > 0, fds[0].revents & Int16(POLLIN | POLLHUP) != 0 else { return "" }
    let data = FileHandle(fileDescriptor: fd).readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

var console = Console()
console.progressToStderr = oneShot
console.quiet = args.quiet

// A provider with no default model (Groq, LM Studio…) and none named: a
// chat lists its models to pick from; a one-off run can't ask.
let choice: ModelChoice
if let model = resolved.model {
    choice = ModelChoice(provider: resolved.provider, model: model)
} else {
    let kind = resolved.provider
    if oneShot { usageError("\(kind.displayName) has no default model: name one with -m (in a chat, sak lists them to pick from)") }
    if let reason = kind.unavailableReason(in: settings) { fail("\(kind.displayName) \(reason)") }
    let models: [LLMModelInfo]
    do { models = try await Commands.chatModels(kind, settings: settings) } catch {
        fail("couldn't list \(kind.displayName)'s models (\(error)) — name one with -m")
    }
    console.out("Provider: \(console.styled(kind.displayName, .bold)) — pick a model (type to narrow, or type a name it doesn't list)")
    switch Picker.pick(Commands.modelChoices(models), start: nil, allowTyped: true) {
    case .item(let i): choice = ModelChoice(provider: kind, model: models[i].id)
    case .typed(let name): choice = ModelChoice(provider: kind, model: name)
    case .cancelled: fail("no model picked — name one with -m", code: 2)
    }
    choice.save()
}

// SAK_AUTO=1: auto mode for every run — for a tool that drives sak (an editor,
// an agent, a script) and can't answer prompts. Same as -y.
let autoApprove = args.autoApprove || settings.autoMode
// --check-only needs the sandbox; without it (inside another sandbox) the run
// is plain read-only, and says so.
let checkOnly = args.checkOnly && Sandbox.works
if args.checkOnly, !checkOnly {
    console.progress("--check-only: the sandbox can't be applied here (already inside a sandbox?); this run is read-only with no commands.", .yellow)
}
// --talk: join this folder's room before the agent is built (its prompt
// names the others). One request spans the whole conversation, so the turn
// limit is lifted unless --turns says otherwise.
var talk: TalkMember?
if args.talk {
    do {
        talk = try TalkMember.join(project: cwd, name: args.talkName, model: choice.model, role: args.talkRole,
                                   limit: args.talkLimit, continued: args.continueLast)
    } catch {
        usageError("--talk: \(error)")
    }
}
let options = SessionOptions(autoApprove: autoApprove, readOnly: args.readOnly, checkOnly: checkOnly,
                             maxTurns: args.talk && !args.turnsGiven ? unlimitedTurns : args.maxTurns, console: console, trustedProject: trust.trusted,
                             noMCP: args.noMCP, tools: args.tools, effort: args.effort, context: args.context, talk: talk)
let session: Session
do {
    session = try await Session(settings: settings, cwd: cwd, choice: choice, options: options)
} catch {
    fail("\(error)")
}

// A --tools name no tool has is most likely a typo: say so rather than run without it.
let unknown = Session.unknownTools(args.tools, available: Session.makeTools(settings: settings, cwd: cwd, readOnly: args.readOnly, checkOnly: checkOnly).map(\.name)
                                   + ["delegate", "artifact_read", "artifact_search", "artifact_list"]
                                   + session.mcp.tools.map(\.name))
if !unknown.isEmpty {
    console.progress("--tools: no tool named \(unknown.joined(separator: ", "))\(args.readOnly && unknown.contains(where: ["write_file", "edit_file", "run_shell"].contains) ? " (read-only mode has no edit or shell tools)" : "") — see /tools", .yellow)
}

if args.continueLast {
    let name = SavedSessions.defaultName(for: cwd)
    let (found, line) = await session.continueChat(name: name)
    if found {
        console.progress("(continuing this folder's last chat)")
        if let line { console.progress(line, .yellow) }
    } else if !oneShot {
        console.progress("(no earlier chat in this folder — starting fresh)")
    }
}

let interrupts = Interrupts()
interrupts.install(console: console)
if let talk { console.progress(talk.roomLine()) }

// MARK: - One request (prompt, pipe, or --json)

if oneShot {
    for line in session.mcp.lines { console.progress(line, line.contains("couldn't") ? .yellow : .dim) }
    var prompt = args.promptWords.joined(separator: " ")
    if !piped.isEmpty {
        prompt = prompt.isEmpty ? piped : "\(prompt)\n\n<input>\n\(piped)\n</input>"
    }
    if prompt.isEmpty { fail("nothing to do — give a prompt or pipe input in (see sak --help)") }

    let outcome = await session.run(prompt, streamTo: !args.json, interrupts: interrupts)
    // A one-off run in a room that ends without its last message: its final
    // answer (a verdict, a hand-off) goes to the others.
    if let n = talk?.handOver(outcome.response) {
        console.progress("talk: final answer delivered to the room as message \(n)")
    }
    let code = outcome.exitCode
    if args.json {
        printJSON(outcome, code: code, session: session)
    } else if code == 3 {
        console.error("sak: needed approval for \(outcome.deniedTools.joined(separator: ", ")) — rerun with -y to allow it, or use --read-only")
    } else if let error = outcome.error, !outcome.cancelled {
        console.error("sak: \(describe(error))")
    }
    exit(code)
}

func describe(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? String(describing: error)
}

@MainActor
func printJSON(_ outcome: RunOutcome, code: Int32, session: Session) {
    let totals = session.stats.session
    var object: [String: Any] = [
        "ok": code == 0,
        "exit_code": Int(code),
        "provider": session.choice.provider.rawValue,
        "model": session.choice.model,
        "response": outcome.response,
        "tool_calls": totals.toolCalls,
        "denied_tools": outcome.deniedTools,
        "usage": ["input_tokens": totals.inputTokens, "output_tokens": totals.outputTokens,
                  "cached_tokens": totals.cachedTokens],
        "context_window": session.window.tokens,
    ]
    if let summary = outcome.summary {
        object["turns"] = summary.totalTurns
        object["tool_errors"] = summary.toolErrors
        object["elapsed_seconds"] = NSDecimalNumber(string: String(format: "%.2f", summary.elapsed))
    }
    if let error = outcome.error { object["error"] = describe(error) }
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    print(String(decoding: data, as: UTF8.self))
}

// MARK: - Chat

/// "asks before changes", "read-only" or "auto mode" — for the panel and the status rule.
@MainActor
func modeLabel() -> String {
    session.options.checkOnly ? "check-only" : session.options.readOnly ? "read-only" : session.options.autoApprove ? "auto mode" : "asks before changes"
}

@MainActor
func banner() async {
    let c = session.choice
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var notes: [(label: String, value: String)] = []
    if session.context.notesDirectory != nil { notes.append(("notes", "naseem/ (shared with Naseem)")) }
    for file in settings.loadedFiles { notes.append(("config", Welcome.shortPath(file, home: home, max: 26))) }
    let skills = ((try? await session.context.skillStore?.loadAll()) ?? []).map(\.name).sorted()
    let info = Welcome.Info(
        version: version, model: c.model, provider: c.provider.displayName,
        folder: Welcome.shortPath(cwd.path, home: home, max: 24), branch: Welcome.gitBranch(in: cwd),
        mode: modeLabel(), window: session.window.tokens, notes: notes,
        toolGroups: Welcome.group(tools: session.tools.map(\.name), mcpServerOf: session.mcp.serverOf),
        toolCount: session.tools.count, skills: skills,
        warnings: session.mcp.lines.filter { $0.contains("couldn't") || $0.contains("sign-in") })
    for line in Welcome.panel(info, width: Console.width, color: Console.stdoutColor) { console.out(line) }
}

/// The rule above the prompt: model, how full the context is, folder, mode.
@MainActor
func statusRule() async -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return Welcome.statusRule(
        model: session.choice.model, used: await session.agent.lastPromptTokens, window: session.window.tokens,
        folder: cwd.lastPathComponent, branch: Welcome.gitBranch(in: cwd),
        mode: modeLabel(), width: Console.width, color: Console.stdoutColor)
}

await banner()
let slashCommands = SlashMenu.commands(from: Commands.help)
SlashMenu.install(commands: slashCommands)
LineEditor.start()
let commands = Commands(session: session)

// A reviewer's first request is ready in its chat: Enter sends it.
var ready = talk.flatMap { Talk.job($0.me.role)?.first }
chat: while true {
    console.out("")
    console.out(await statusRule())
    guard var line = LineEditor.readLine(prompt: "❯ ", ready: ready) else { break }
    ready = nil
    // A trailing backslash continues the request on the next line.
    while line.hasSuffix("\\") {
        line.removeLast()
        guard let more = LineEditor.readLine(prompt: "… ") else { break }
        line += "\n" + more
    }
    // "/mo" + Enter runs the menu's first match, "/model".
    let input = SlashMenu.resolve(line.trimmingCharacters(in: .whitespacesAndNewlines), in: slashCommands, known: Commands.known)
    if input.isEmpty { continue }
    console.restyleInput(input, lines: input.split(separator: "\n").count)

    if input.hasPrefix("/") {
        switch await commands.handle(input) {
        case .exit: break chat
        case .ready(let text): ready = text
        case .handled: break
        }
        continue
    }

    console.out("")
    let outcome = await session.run(input, interrupts: interrupts)
    if let error = outcome.error {
        if outcome.cancelled, let refused = outcome.deniedTools.first {
            console.out(console.styled("(stopped: you said no to \(refused). Nothing was changed by it — say what to do instead.)", .yellow))
        } else {
            console.out(outcome.cancelled
                ? console.styled("(stopped)", .yellow)
                : console.styled("error: \(describe(error))", .red))
        }
    }
    try? await session.saveChat(name: SavedSessions.defaultName(for: cwd))
}
await commands.offerToStopJobs()
talk?.leave()
console.out(console.styled("bye — `sak -c` picks this chat up again", .dim))

/// For tests: the parser over a given argument list (main.swift's top-level
/// code can't be called from a test; this can).
func parseArgumentsForTest(_ argv: [String]) -> Arguments { parseArguments(argv) }
