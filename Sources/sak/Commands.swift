// Slash commands for the interactive chat: /model, /provider, /tools, …

import Foundation
import SwiftAgentKit
import LLMProviderKit

enum CommandResult: Equatable {
    case handled, exit
    /// Text for the next prompt, typed in for the person to read and send (/mic).
    case ready(String)
}

@MainActor
struct Commands {
    let session: Session
    var console: Console { session.console }

    static let help: [(String, String)] = [
        ("/model [name]", "show or switch the model (no name: pick from a list)"),
        ("/provider [name] [model]", "show or switch the provider (no name: pick from a list)"),
        ("/providers", "list providers and which ones have a key"),
        ("/tools", "list the tools the agent can use"),
        ("/mcp", "the MCP servers from mcp.json and their tools"),
        ("/skills [off|on NAME]", "list the skills; switch one off (kept, unused) or on"),
        ("/notes", "show the project notes sak loaded"),
        ("/effort [level]", "how hard a thinking model thinks: none to max (no level: pick)"),
        ("/jobs [stop N|all]", "servers started in the background; stop one or all"),
        ("/talk", "who is in this folder's room (with --talk)"),
        ("/mic", "speak a request; the text lands in the prompt to check before you send it"),
        ("/undo", "take back the files the last request changed; again for the one before"),
        ("/yes [on|off]", "auto-approve edits and shell commands; off also forgets every \"always\""),
        ("/usage", "tokens and tool calls so far"),
        ("/save [name]", "save this conversation"),
        ("/resume [name]", "load a saved conversation (no name: list them)"),
        ("/clear", "start a fresh conversation"),
        ("/help", "this list"),
        ("/exit", "quit (or Ctrl-D)"),
    ]

    /// Every name `handle` accepts, aliases included — what the "/" menu
    /// must leave alone when Enter is pressed.
    static let known: Set<String> = [
        "/help", "/?", "/model", "/m", "/models", "/provider", "/p", "/providers", "/tools", "/mcp", "/skills",
        "/notes", "/effort", "/jobs", "/talk", "/yes", "/auto", "/usage", "/cost", "/save", "/resume", "/load", "/clear", "/reset", "/new",
        "/exit", "/quit", "/q", "/mic", "/undo",
    ]

    func handle(_ line: String) async -> CommandResult {
        let parts = line.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        let name = parts.first?.lowercased() ?? ""
        let args = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        switch name {
        case "help", "?": showHelp()
        case "mic":
            switch await Mic.listen(settings: session.settings, console: console) {
            case .heard(let text):
                console.out(console.styled("Heard it. Read it, change it if you like, and press Enter to send.", .dim))
                return .ready(text)
            case .nothing: console.out(console.styled("Nothing was heard. /mic again, a little closer to the microphone.", .dim))
            case .dropped: console.out(console.styled("Dropped.", .dim))
            case .problem(let why): console.out(console.styled(why, .yellow))
            }
        case "model", "m": await model(args)
        case "models": await listModels()
        case "provider", "p": await provider(args)
        case "providers": listProviders()
        case "tools": listTools()
        case "mcp": showMCP()
        case "skills": await skills(args)
        case "notes": showNotes()
        case "effort": await effort(args)
        case "jobs": await jobs(args)
        case "undo": undo()
        case "talk":
            if let member = session.options.talk {
                console.out(console.styled(member.roomLine(), .dim))
            } else {
                console.out("Not in a room: start sak with --talk --name NAME (see `sak talk --help`).")
            }
        case "yes", "auto": await toggleAutoApprove(args)
        case "usage", "cost": await showUsage()
        case "save": await save(args)
        case "resume", "load": await resume(args)
        case "clear", "reset", "new":
            session.clearConversation()
            console.out(console.styled("(conversation cleared)", .dim))
        case "exit", "quit", "q": return .exit
        default:
            console.out(console.styled("Unknown command /\(name). Type /help.", .yellow))
        }
        return .handled
    }

    // MARK: - Help

    private func showHelp() {
        for (command, text) in Self.help {
            let padded = command.padding(toLength: 26, withPad: " ", startingAt: 0)
            console.out("  \(console.styled(padded, .cyan)) \(text)")
        }
        console.out(console.styled("""

          Ctrl-C stops a running request · ↑/↓ history · Ctrl-R search history
          Multi-line: end a line with \\ to continue it
        """, .dim))
    }

    // MARK: - Model and provider

    private func model(_ args: String) async {
        if args.isEmpty {
            console.out("Model: \(console.styled(session.choice.model, .bold)) on \(session.choice.provider.displayName)")
            await pickModel()
            return
        }
        await switchTo(ModelChoice(provider: session.choice.provider, model: args))
    }

    /// Lets the person pick one of the provider's models with the arrow keys
    /// (typing narrows the list; a name it doesn't list can be typed and used).
    private func pickModel() async {
        guard let model = await pickModel(of: session.choice.provider, current: session.choice.model),
              model != session.choice.model else { return }   // Esc, or the model already in use
        await switchTo(ModelChoice(provider: session.choice.provider, model: model))
    }

    /// One of `kind`'s models, picked with the arrow keys; nil when the
    /// person cancels or the list can't be had.
    private func pickModel(of kind: ProviderKind, current: String?) async -> String? {
        guard let models = await chatModels(kind), !models.isEmpty else { return nil }
        let start = models.firstIndex { $0.id == current }
        switch Picker.pick(Self.modelChoices(models), start: start, allowTyped: true) {
        case .item(let i): return models[i].id
        case .typed(let name): return name
        case .cancelled: return nil
        }
    }

    /// Pure — unit-tested. A row per model: its id, and its window when the provider says.
    nonisolated static func modelChoices(_ models: [LLMModelInfo]) -> [Picker.Choice] {
        models.map { info in
            Picker.Choice(name: info.id, note: info.contextWindow.map { Self.tokens($0) } ?? "")
        }
    }

    /// 262144 → "262K", 1048576 → "1M".
    nonisolated static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? "\(n / 1_000_000)M" : n >= 1_000 ? "\(n / 1_000)K" : "\(n)"
    }

    private func listModels() async {
        guard var models = await chatModels(session.choice.provider) else { return }
        if models.count > 60 {
            // OpenRouter lists hundreds; keep the list readable.
            console.out(console.styled("(\(models.count) models — showing the first 60; /model lets you search them all)", .dim))
            models = Array(models.prefix(60))
        }
        for info in models {
            let marker = info.id == session.choice.model ? console.styled(" ← current", .green) : ""
            let window = info.contextWindow.map { console.styled("  \(Self.tokens($0))", .dim) } ?? ""
            console.out("  \(info.id)\(window)\(marker)")
        }
    }

    /// A provider's models that can chat, by name: no embedding, image or
    /// speech models.
    nonisolated static func chatModels(_ kind: ProviderKind, settings: Settings) async throws -> [LLMModelInfo] {
        let provider = try kind.makeProvider(model: kind.defaultModel ?? "", settings: settings)
        return try await provider.availableModels().filter { info in
            !info.capabilities.contains(.embeddings) && !info.categories.contains(.embedding)
                && !info.id.localizedCaseInsensitiveContains("embed")
                && !info.capabilities.contains(.imageGeneration) && !info.capabilities.contains(.textToSpeech)
        }.sorted { $0.id < $1.id }
    }

    /// `kind`'s chat models, or nil (said) when listing failed.
    private func chatModels(_ kind: ProviderKind) async -> [LLMModelInfo]? {
        do {
            return try await Self.chatModels(kind, settings: session.settings)
        } catch {
            console.out(console.styled("Couldn't list \(kind.displayName) models: \(error)", .yellow))
            console.out(console.styled("You can still switch by name: /model <name>", .dim))
            return nil
        }
    }

    private func provider(_ args: String) async {
        let words = args.split(separator: " ").map(String.init)
        guard let first = words.first else {
            console.out("Provider: \(console.styled(session.choice.provider.displayName, .bold))")
            let kinds = ProviderKind.allCases
            let current = kinds.firstIndex(of: session.choice.provider)
            guard case .item(let i) = Picker.pick(Self.providerChoices(settings: session.settings), start: current, allowTyped: false),
                  kinds[i] != session.choice.provider else { return }
            await switchProvider(kinds[i], model: nil)
            return
        }
        guard let kind = ProviderKind(alias: first) else {
            console.out(console.styled("Unknown provider '\(first)'. Try: \(ProviderKind.allCases.map(\.rawValue).joined(separator: ", "))", .yellow))
            return
        }
        await switchProvider(kind, model: words.count > 1 ? words[1] : nil)
    }

    /// To `kind`, on `model`, else the model last used there, else its
    /// default; with neither (Groq, LM Studio…), the person picks one now.
    private func switchProvider(_ kind: ProviderKind, model: String?) async {
        if let model = model ?? Self.model(for: kind, settings: session.settings) {
            await switchTo(ModelChoice(provider: kind, model: model))
            return
        }
        if let reason = kind.unavailableReason(in: session.settings) {
            console.out(console.styled("Can't switch: \(kind.displayName) \(reason)", .yellow))
            return
        }
        console.out("Provider: \(console.styled(kind.displayName, .bold)) — pick a model")
        guard let picked = await pickModel(of: kind, current: nil) else { return }
        await switchTo(ModelChoice(provider: kind, model: picked))
    }

    /// Pure — unit-tested. A row per provider, saying whether its key is
    /// set; one without its key is dim (pick it and sak says what to add).
    nonisolated static func providerChoices(settings: Settings) -> [Picker.Choice] {
        let labelWidth = ProviderKind.allCases.map(\.label.count).max() ?? 0
        return ProviderKind.allCases.map { kind in
            let state = kind.keyName.map { kind.apiKey(in: settings) == nil ? "\($0) not set" : "\($0) set" } ?? "no key needed"
            return Picker.Choice(name: kind.rawValue,
                                 note: kind.label.padding(toLength: labelWidth + 2, withPad: " ", startingAt: 0) + state,
                                 dim: kind.unavailableReason(in: settings) != nil)
        }
    }

    /// The model a provider switch lands on: the one last used there, else
    /// SAK_MODEL when SAK_PROVIDER names it, else the provider's default.
    nonisolated static func model(for kind: ProviderKind, settings: Settings, saved: ModelChoice? = ModelChoice.saved(),
                      last: [String: String] = ModelChoice.lastModels()) -> String? {
        if let saved, saved.provider == kind { return saved.model }
        if let model = last[kind.rawValue] { return model }
        if settings["SAK_PROVIDER"].flatMap(ProviderKind.init(alias:)) == kind, let model = settings["SAK_MODEL"] { return model }
        return kind.defaultModel
    }

    private func listProviders() {
        for kind in ProviderKind.allCases {
            let current = kind == session.choice.provider ? console.styled(" ← current", .green) : ""
            let status = kind.unavailableReason(in: session.settings).map { console.styled("  (\($0))", .dim) }
                ?? console.styled("  ready", .green)
            console.out("  \(kind.rawValue.padding(toLength: 11, withPad: " ", startingAt: 0))\(status)\(current)")
        }
    }

    private func switchTo(_ choice: ModelChoice) async {
        do {
            try await session.switchTo(choice)
            choice.save()
            console.out("Now using \(console.styled(choice.model, .bold)) on \(choice.provider.displayName).")
        } catch {
            console.out(console.styled("Can't switch: \(error)", .yellow))
        }
    }

    // MARK: - Tools, skills, notes

    private func showMCP() {
        if session.mcp.lines.isEmpty {
            console.out(console.styled("No MCP servers: none enabled in Naseem, and no ~/.config/sak/mcp.json (or ./.sak/mcp.json). The file takes Claude Code's shape:", .dim))
            console.out(console.styled(#"  { "mcpServers": { "chrome-devtools": { "command": "npx", "args": ["-y", "chrome-devtools-mcp@latest", "--isolated"] } } }"#, .dim))
            return
        }
        for line in session.mcp.lines { console.out("  " + line) }
        for tool in session.mcp.tools.sorted(by: { $0.name < $1.name }) {
            let gate = tool.requiresConfirmation ? console.styled(" (asks)", .yellow) : ""
            console.out("  \(console.styled(tool.name, .cyan))\(gate)  \(console.styled(oneLine(tool.description, max: 80), .dim))")
        }
    }

    private func listTools() {
        for tool in session.tools.sorted(by: { $0.name < $1.name }) {
            let gate = tool.requiresConfirmation ? console.styled(" (asks)", .yellow) : ""
            let first = tool.description.split(separator: ".").first.map(String.init) ?? tool.description
            console.out("  \(console.styled(tool.name, .cyan))\(gate)  \(console.styled(oneLine(first, max: 80), .dim))")
        }
        if session.options.checkOnly {
            console.out(console.styled("  check-only mode: no edit tools; run_shell runs in a sandbox that can't write the project", .dim))
        } else if session.options.readOnly {
            console.out(console.styled("  read-only mode: no edit or shell tools", .dim))
        }
        if session.settings["TAVILY_API_KEY"] == nil {
            console.out(console.styled("  add TAVILY_API_KEY to ~/.config/sak/.env for web_search", .dim))
        }
    }

    private func skills(_ args: String) async {
        let words = args.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = words.first?.lowercased() ?? ""
        let name = words.count > 1 ? words[1].trimmingCharacters(in: .whitespaces) : ""
        switch verb {
        case "off", "disable", "on", "enable":
            guard !name.isEmpty else { return console.out(console.styled("usage: /skills off NAME, /skills on NAME", .dim)) }
            await setSkill(name, on: verb == "on" || verb == "enable")
        default:
            await listSkills()
        }
    }

    private func listSkills() async {
        guard let store = session.context.skillStore as? SharedSkillStore,
              let all = try? await store.loadEverything(), !all.isEmpty else {
            console.out(console.styled("No skills found.", .dim))
            return
        }
        let (on, off) = SkillsOff.split(all, off: SkillsOff.read(store.offFile))
        for skill in on {
            console.out("  \(console.styled(skill.name, .cyan))  \(console.styled(oneLine(skill.description, max: 90), .dim))")
        }
        for skill in off {
            console.out(console.styled("  \(skill.name)  (off) \(oneLine(skill.description, max: 84))", .dim))
        }
        console.out(console.styled(off.isEmpty
            ? "/skills off NAME switches one off: its file is kept, and the agent no longer sees it."
            : "/skills on NAME switches one back on; /skills off NAME switches one off.", .dim))
    }

    private func setSkill(_ name: String, on turnOn: Bool) async {
        guard let store = session.context.skillStore as? SharedSkillStore else {
            return console.out(console.styled("No skills in this session.", .dim))
        }
        switch await store.switchSkill(name, on: turnOn, registry: session.agent.skillRegistry) {
        case .success(let skill) where turnOn:
            console.out(console.styled("\(skill.name) is on: the agent can use it again.", .dim))
        case .success(let skill):
            console.out(console.styled("\(skill.name) is off: the agent no longer sees or uses it. Its file is kept; /skills on \(skill.name) brings it back.", .dim))
        case .failure(let why):
            console.out(console.styled(why.description, .yellow))
        }
    }

    private func showNotes() {
        guard let section = session.context.promptSection() else {
            console.out(console.styled("No project notes (no naseem/ folder here).", .dim))
            return
        }
        console.out(section)
    }

    // MARK: - Approval, usage

    // MARK: - Effort

    nonisolated static let effortLevels: [LLMReasoningEffort] = [.off, .minimal, .low, .medium, .high, .xhigh, .max]

    /// Pure — unit-tested. A typed level ("off" is "none"); nil for anything else.
    nonisolated static func effortLevel(_ text: String) -> LLMReasoningEffort? {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        return word == "off" ? .off : effortLevels.first { $0.rawValue == word }
    }

    private func effort(_ args: String) async {
        let current = session.options.effort
        var level: LLMReasoningEffort?
        if args.isEmpty {
            let choices = Self.effortLevels.map { Picker.Choice(name: $0.rawValue) }
                + [Picker.Choice(name: "default", note: "whatever the model does unasked")]
            switch Picker.pick(choices, start: current.flatMap(Self.effortLevels.firstIndex(of:)) ?? Self.effortLevels.count,
                               allowTyped: false) {
            case .item(let i) where i < Self.effortLevels.count: level = Self.effortLevels[i]
            case .item: level = nil
            default:
                console.out(console.styled("Effort unchanged: \(current?.rawValue ?? "the model's default").", .dim))
                return
            }
        } else if args.lowercased() == "default" {
            level = nil
        } else if let typed = Self.effortLevel(args) {
            level = typed
        } else {
            console.out(console.styled("/effort is none, minimal, low, medium, high, xhigh, max or default.", .yellow))
            return
        }
        do {
            try await session.setEffort(level)
            console.out("Effort: \(level?.rawValue ?? "the model's default"). The conversation so far is kept.")
        } catch {
            console.out(console.styled("Couldn't change the effort: \(error)", .red))
        }
    }

    // MARK: - Undo

    /// Puts back the files the last request changed.
    private func undo() {
        guard let report = session.undo.undo() else {
            console.out(console.styled("Nothing to undo: no request has changed a file in this chat.", .dim))
            return
        }
        for (line, style) in UndoJournal.lines(report, cwd: session.cwd) {
            console.out(style.map { console.styled(line, $0) } ?? line)
        }
    }

    // MARK: - Background jobs

    private func jobs(_ args: String) async {
        let list = session.jobs.list()
        let words = args.split(separator: " ").map { $0.lowercased() }
        if words.isEmpty {
            guard !list.isEmpty else {
                console.out("No background jobs in this chat. Servers the agent starts with run_shell in the background show here.")
                return
            }
            Jobs.lines(list).forEach { console.out($0) }
            console.out(console.styled("/jobs stop N stops one (and what it started); /jobs stop all stops every running one.", .dim))
            return
        }
        guard words.count == 2, words[0] == "stop" else {
            console.out("Usage: /jobs, /jobs stop N, /jobs stop all")
            return
        }
        let chosen: [Jobs.Info]
        if words[1] == "all" {
            chosen = list.filter(\.running)
            if chosen.isEmpty { console.out("No background job is running."); return }
        } else if let n = Int(words[1]), list.indices.contains(n - 1) {
            chosen = [list[n - 1]]
        } else {
            console.out("No job \(words[1]): /jobs lists them with their numbers.")
            return
        }
        for info in chosen {
            let stopped = await session.jobs.stop(info.job.pid)
            console.out(stopped
                ? "Stopped pid \(info.job.pid) (\(oneLine(info.job.command, max: 60)))."
                : console.styled("Couldn't stop pid \(info.job.pid).", .yellow))
        }
    }

    /// When the chat ends with servers it started still running: asks whether
    /// to stop them. Left running, they keep going after sak quits.
    func offerToStopJobs() async {
        let running = session.jobs.running()
        guard !running.isEmpty, isatty(STDIN_FILENO) != 0 else { return }
        console.out(running.count == 1 ? "1 background job is still running:" : "\(running.count) background jobs are still running:")
        Jobs.lines(running).forEach { console.out($0) }
        print("Stop \(running.count == 1 ? "it" : "them")? [y/N] ", terminator: "")
        fflush(stdout)
        let answer = (Swift.readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if answer == "y" || answer == "yes" {
            for info in running { await session.jobs.stop(info.job.pid) }
            console.out("Stopped.")
        } else {
            console.out(console.styled("Left running: they keep going after sak quits.", .dim))
        }
    }

    /// /yes toggles auto mode; /yes on and /yes off set it. Turning it off
    /// also forgets every "always" answer (a, s, A), so sak asks again.
    private func toggleAutoApprove(_ args: String) async {
        let word = args.trimmingCharacters(in: .whitespaces).lowercased()
        let on = word == "on" ? true : word == "off" ? false : !session.options.autoApprove
        await session.setAutoApprove(on)
        if !on { session.approvals.forgetAll() }
        console.out(on
            ? console.styled("Auto-approve ON: edits and shell commands run without asking.", .yellow)
            : "Auto-approve off: sak asks before edits and shell commands, including what you said \"always\" to.")
    }

    private func showUsage() async {
        let t = session.stats.session
        let context = await session.agent.lastPromptTokens
        console.out("""
          model          \(session.choice.model) (\(session.choice.provider.displayName))
          requests       \(t.requests)
          input tokens   \(t.inputTokens.grouped)\(t.cachedTokens > 0 ? " (\(t.cachedTokens.grouped) from cache)" : "")
          output tokens  \(t.outputTokens.grouped)
          tool calls     \(t.toolCalls)
          context        ~\(context.grouped) tokens in the last request
          window         \(session.window.tokens.grouped) tokens (\(Self.windowNote(session.window.source)))
        """)
    }

    static func windowNote(_ source: ModelWindows.Source) -> String {
        switch source {
        case .provider: "reported by the provider"
        case .family: "the model family's published window"
        case .assumed: "assumed — the provider didn't say"
        }
    }

    // MARK: - Sessions

    private func save(_ args: String) async {
        let name = args.isEmpty ? SavedSessions.defaultName(for: session.cwd) : args
        do {
            try await session.saveChat(name: name)
            console.out("Saved as \(console.styled(name, .bold)). Resume with /resume \(name) or sak -c.")
        } catch {
            console.out(console.styled("Couldn't save: \(error)", .yellow))
        }
    }

    private func resume(_ args: String) async {
        if args.isEmpty {
            let names = await SavedSessions.list()
            if names.isEmpty { console.out(console.styled("No saved conversations.", .dim)) }
            for name in names { console.out("  \(name)") }
            return
        }
        let (found, line) = await session.continueChat(name: args)
        if found {
            let count = session.agent.conversation.allMessages().filter { $0.role != .system }.count
            console.out("Resumed \(console.styled(args, .bold)) (\(count) messages).")
            if let line { console.out(console.styled(line, .yellow)) }
        } else {
            console.out(console.styled("No saved conversation named \(args).", .yellow))
        }
    }
}

// MARK: - Saved conversations

enum SavedSessions {
    static let store = FileSessionStore(
        directory: Settings.globalFile.deletingLastPathComponent().appendingPathComponent("sessions"))

    /// One automatic slot per project folder, used by `sak -c`.
    static func defaultName(for folder: URL) -> String {
        let base = folder.lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let hash = folder.path.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        return "\(base.isEmpty ? "root" : base)-\(String(hash, radix: 16))"
    }

    static func save(_ agent: Agent, name: String) async throws {
        try await agent.saveSession(store: store, sessionId: name)
    }

    static func load(into agent: Agent, name: String) async -> Bool {
        (try? await agent.loadSession(store: store, sessionId: name)) ?? false
    }

    static func list() async -> [String] {
        ((try? await store.listSessions()) ?? []).sorted()
    }
}

extension Int {
    var grouped: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: self)) ?? String(self)
    }
}

extension String {
    func leftPad(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
