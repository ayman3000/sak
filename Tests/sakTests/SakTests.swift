import Testing
import Foundation
import LLMProviderKit
import SwiftAgentKit
import SwiftAgentKitTools
@testable import sak

// The pure parts of sak. The agent itself is SwiftAgentKit's and tested there.

struct SettingsTests {
    @Test func dotEnvLinesAreReadLikePythonDotenv() {
        let parsed = Settings.parse("""
        # comment
        A=1
        export B = two
        C="quoted # not a comment"
        D='single'
        E=value # trailing comment
        BAD LINE
        =nokey
        """)
        #expect(parsed == ["A": "1", "B": "two", "C": "quoted # not a comment", "D": "single", "E": "value"])
    }
}

struct ProjectContextTests {
    @Test func theRoadmapKeepsOnlyOpenItems() {
        let roadmap = "# Roadmap\n## Next\n- a\n## Done\n- b\n## Later\n- c\n"
        #expect(ProjectContext.openItems(roadmap) == "# Roadmap\n## Next\n- a\n## Later\n- c")
        #expect(ProjectContext.openItems("## Done\n- all") == "(everything on the roadmap is done)")
    }

    @Test func clipKeepsTheFirstLineWithinTheLimit() {
        #expect(ProjectContext.clip("first line\nsecond", 120) == "first line")
        #expect(ProjectContext.clip(String(repeating: "x", count: 10), 4) == "xxxx…")
    }

    /// Naseem reads `- date [kind] — …` (ProjectNotes.swift); anything else is
    /// "an older line" to its charts and keeper.
    @Test func journalLinesAreInNaseemsFormat() {
        let at = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .current, year: 2026, month: 11, day: 8, hour: 18, minute: 40))!
        let line = ProjectContext.journalLine(request: "add a --verbose flag", outcome: "Added it; tests pass.", kind: .build, now: at)
        #expect(line == "- 2026-11-08 18:40 [build] — sak: asked add a --verbose flag → Added it; tests pass.")
        let tag = try! Regex(#"^(- \d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?) \[([^\]]*)\]"#)   // Naseem's own pattern
        #expect(line.firstMatch(of: tag)?.output[2].substring == "build")
    }

    @Test func onlyWorkThatChangedSomethingIsJournaled() {
        #expect(ProjectContext.journalKind(toolsRun: ["read_file", "search_files"]) == nil, "a question")
        #expect(ProjectContext.journalKind(toolsRun: []) == nil)
        #expect(ProjectContext.journalKind(toolsRun: ["read_file", "edit_file"]) == .build)
        #expect(ProjectContext.journalKind(toolsRun: ["run_shell"]) == .build)
    }

    /// APFS compares names case-insensitively: a `Naseem/` source folder must
    /// not pass for the `naseem/` notes folder.
    @Test func theNotesFolderIsMatchedByExactName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sak-notes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Naseem"), withIntermediateDirectories: true)
        #expect(ProjectContext.notesFolder(in: root) == nil)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Naseem"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("naseem"), withIntermediateDirectories: true)
        #expect(ProjectContext.notesFolder(in: root)?.lastPathComponent == "naseem")
    }

    @Test func sakSkillsWinOverNaseemsAndNaseemsAreReadOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sak-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = root.appendingPathComponent("mine"), theirs = root.appendingPathComponent("theirs")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        let store = SharedSkillStore(own: mine, readOnly: theirs)
        try await FileAgentSkillStore(directory: theirs).save(AgentSkill(name: "shared", description: "theirs", instructions: "N"))
        try await FileAgentSkillStore(directory: theirs).save(AgentSkill(name: "only-naseem", description: "theirs", instructions: "N"))
        try await store.save(AgentSkill(name: "shared", description: "mine", instructions: "S"))
        let all = try await store.loadAll()
        #expect(all.count == 2)
        #expect(all.first { $0.name == "shared" }?.description == "mine")
        await #expect(throws: SakError.self) { try await store.delete(name: "only-naseem") }
    }
}

struct MarkdownTests {
    let B = "\u{1B}[1m", C = "\u{1B}[36m", D = "\u{1B}[2m", R = "\u{1B}[0m"

    @Test func inlineStylesAndHeadingsAndBullets() {
        var st = Markdown.State()
        #expect(Markdown.render("## Fix", state: &st) == "\(B)Fix\(R)")
        #expect(Markdown.render("- use `HH:mm` **now**", state: &st) == "• use \(C)HH:mm\(R) \(B)now\(R)")
        #expect(Markdown.render("snake_case stays, 2 * 3 stays", state: &st) == "snake_case stays, 2 * 3 stays")
        #expect(Markdown.render("1. first", state: &st) == "1. first")
    }

    @Test func fencedCodeIsDimmedUntilTheClosingFence() {
        var st = Markdown.State()
        #expect(Markdown.render("```swift", state: &st) == "\(D)┌ swift\(R)")
        #expect(st.inCode)
        #expect(Markdown.render("let **x** = 1", state: &st) == "\(D)│ \(R)\(C)let **x** = 1\(R)", "no inline styling inside code")
        #expect(Markdown.render("```", state: &st) == "\(D)└\(R)")
        #expect(!st.inCode)
    }

    @Test func theRendererEmitsWholeLinesAndFlushesTheRest() {
        var r = Markdown.Renderer()
        #expect(r.push("**bo") == "")
        #expect(r.push("ld**\nnext") == "\(B)bold\(R)\n")
        #expect(r.finish() == "next")
        #expect(r.finish() == "")
    }
}

struct MCPServersTests {
    @Test func claudeStyleFilesAreRead() throws {
        let json = """
        { "mcpServers": {
            "chrome-devtools": { "command": "npx", "args": ["-y", "chrome-devtools-mcp@latest"], "env": { "A": "1" } },
            "docs": { "url": "https://example.com/mcp" },
            "off": { "command": "x", "disabled": true } } }
        """
        let servers = try MCPServers.parse(Data(json.utf8))
        #expect(servers.map(\.name) == ["chrome-devtools", "docs"], "sorted; disabled left out")
        #expect(servers[0].config == .stdio(command: "npx", args: ["-y", "chrome-devtools-mcp@latest"], env: ["A": "1"]))
        #expect(servers[1].config == .http(URL(string: "https://example.com/mcp")!))
    }
    /// Naseem's own list (settings.mcpServers, JSON): enabled stdio/http servers
    /// come along; sign-in servers are named, not started; a dash the keyboard
    /// "corrected" in a flag is put back.
    @Test func naseemsServersComeAlongExceptSignIns() {
        let json = """
        [ {"name": "chrome-devtools", "transport": "stdio", "command": "npx", "args": ["-y", "chrome-devtools-mcp@latest", "\u{2014}isolated"], "enabled": true, "signIn": false},
          {"name": "notion", "transport": "http", "endpoint": "https://mcp.notion.com/mcp", "enabled": true, "signIn": true},
          {"name": "files", "command": "npx", "args": ["x"], "enabled": false},
          {"name": "docs", "transport": "http", "endpoint": "https://example.com/mcp", "enabled": true} ]
        """
        let (servers, signIn) = MCPServers.parseNaseem(Data(json.utf8))
        #expect(servers.map(\.name) == ["chrome-devtools", "docs"])
        #expect(servers[0].config == .stdio(command: "npx", args: ["-y", "chrome-devtools-mcp@latest", "--isolated"], env: [:]))
        #expect(servers[0].source == "Naseem")
        #expect(signIn == ["notion"])
    }

    @Test func brokenFilesSayWhy() {
        #expect(throws: MCPServers.ParseError.self) { try MCPServers.parse(Data("nope".utf8)) }
        #expect(throws: MCPServers.ParseError.self) { try MCPServers.parse(Data("{}".utf8)) }
        #expect(throws: MCPServers.ParseError.self) { try MCPServers.parse(Data(#"{"mcpServers":{"bad":{}}}"#.utf8)) }
    }
}

struct ModelWindowsTests {
    @Test func theProviderWinsThenTheFamilyThenTheFallback() {
        let listed = [LLMModelInfo(id: "deepseek-v4.1-flash:cloud", providerName: "ollama", contextWindow: 163_840),
                      LLMModelInfo(id: "tiny", providerName: "ollama", contextWindow: nil)]
        #expect(ModelWindows.pick(model: "deepseek-v4.1-flash", provider: .ollama, listed: listed) == (163_840, .provider), "bare name matches the tagged id")
        #expect(ModelWindows.pick(model: "claude-opus-5-5", provider: .anthropic, listed: []) == (200_000, .family))
        #expect(ModelWindows.pick(model: "gpt-4o-mini", provider: .openai, listed: []) == (128_000, .family), "the longest pattern wins")
        #expect(ModelWindows.pick(model: "tiny", provider: .ollama, listed: listed) == (32_768, .assumed), "listed without a window")
        #expect(ModelWindows.pick(model: "mystery", provider: .anthropic, listed: []) == (200_000, .assumed))
    }
}

struct SessionTests {
    @Test func savedSessionNamesAreStablePerFolderAndSafe() {
        let a = SavedSessions.defaultName(for: URL(fileURLWithPath: "/Users/me/My Project"))
        #expect(a == SavedSessions.defaultName(for: URL(fileURLWithPath: "/Users/me/My Project")))
        #expect(a.hasPrefix("myproject-"))
        #expect(a != SavedSessions.defaultName(for: URL(fileURLWithPath: "/Users/me/other/My Project")), "same name, other place")
    }

    /// A launcher that leaves stdin open without writing must not hang sak
    /// (it did: reading to EOF on an idle pipe). Data that is there is read.
    @Test func anIdlePipeIsNoInputAndAFedPipeIsRead() {
        var idle: [Int32] = [0, 0]; #expect(pipe(&idle) == 0)
        defer { close(idle[0]); close(idle[1]) }
        #expect(readPipedInput(fd: idle[0], waitMilliseconds: 50) == "")
        var fed: [Int32] = [0, 0]; #expect(pipe(&fed) == 0)
        let text = "diff --git a b\n"
        _ = text.withCString { write(fed[1], $0, strlen($0)) }
        close(fed[1])
        #expect(readPipedInput(fd: fed[0], waitMilliseconds: 50) == "diff --git a b")
        close(fed[0])
    }

    @Test func autoModeComesFromTheFlagOrTheSetting() {
        #expect(parseArgumentsForTest(["--auto"]).autoApprove)
        #expect(parseArgumentsForTest(["-y"]).autoApprove)
        #expect(!parseArgumentsForTest(["-r"]).autoApprove)
        #expect(Settings(values: ["SAK_AUTO": "1"]).autoMode && Settings(values: ["SAK_AUTO": "yes"]).autoMode)
        #expect(!Settings(values: ["SAK_AUTO": "0"]).autoMode && !Settings(values: [:]).autoMode)
    }

    @Test func approvalAnswersAreReadAsTyped() {
        #expect(ApprovalAnswer("y", hasServer: false) == .once)
        #expect(ApprovalAnswer(" Yes ", hasServer: false) == .once)
        #expect(ApprovalAnswer("a", hasServer: false) == .alwaysTool)
        #expect(ApprovalAnswer("A", hasServer: false) == .everything)
        #expect(ApprovalAnswer("s", hasServer: true) == .alwaysServer)
        // "s" with no MCP server to allow, an empty line, or anything else is a no.
        #expect(ApprovalAnswer("s", hasServer: false) == .no)
        #expect(ApprovalAnswer("", hasServer: true) == .no)
        #expect(ApprovalAnswer("/exit", hasServer: true) == .no)
        #expect(ApprovalAnswer("n", hasServer: true) == .no)
    }

    @Test func exitCodesMatchTheHelpText() {
        #expect(RunOutcome(response: "ok", error: nil, summary: nil, deniedTools: []).exitCode == 0)
        #expect(RunOutcome(response: "", error: nil, summary: nil, deniedTools: ["edit_file"]).exitCode == 3)
        #expect(RunOutcome(response: "", error: AgentError.cancelled, summary: nil, deniedTools: []).exitCode == 130)
        #expect(RunOutcome(response: "", error: AgentError.maxTurnsReached(30), summary: nil, deniedTools: []).exitCode == 4)
        #expect(RunOutcome(response: "", error: SakError.usage("x"), summary: nil, deniedTools: []).exitCode == 1)
    }

    @Test func theLastParagraphIsTheSummary() {
        #expect(Session.lastParagraph("Did things.\n\nAll done:\nit works.") == "All done: it works.")
        #expect(Session.lastParagraph("") == "(no answer)")
    }

    @Test func modelChoiceResolvesFlagsThenSavedThenEnvThenDefault() {
        let env = Settings(values: ["SAK_PROVIDER": "anthropic", "SAK_MODEL": "claude-sonnet-5"])
        func pick(_ a: Arguments, _ s: Settings, _ saved: ModelChoice?, last: [String: String] = [:]) -> ModelChoice? {
            let r = resolveChoice(a, settings: s, saved: saved, last: last)
            return r.model.map { ModelChoice(provider: r.provider, model: $0) }
        }
        #expect(pick(Arguments(provider: .openai, model: "gpt-5.5"), env, nil) == ModelChoice(provider: .openai, model: "gpt-5.5"))
        #expect(pick(Arguments(), env, ModelChoice(provider: .gemini, model: "g")) == ModelChoice(provider: .gemini, model: "g"))
        #expect(pick(Arguments(), env, nil) == ModelChoice(provider: .anthropic, model: "claude-sonnet-5"))
        #expect(pick(Arguments(provider: .anthropic), Settings(values: [:]), nil)?.model == ProviderKind.anthropic.defaultModel)
        #expect(pick(Arguments(provider: .openai), env, nil)?.model == ProviderKind.openai.defaultModel, "SAK_MODEL belongs to SAK_PROVIDER")
        #expect(pick(Arguments(provider: .groq), env, nil, last: ["groq": "llama-x"])?.model == "llama-x", "the model last used there")
        #expect(pick(Arguments(provider: .groq), env, nil) == nil, "no default: the chat asks, a one-off run needs -m")
    }
}

struct WelcomeTests {
    private func info(skills: Int = 14) -> Welcome.Info {
        Welcome.Info(
            version: "0.3.0-alpha", model: "kimi-k2.6:cloud", provider: "Ollama",
            folder: "~/projects/a-rather-long-folder-name/app", branch: "feature/a-long-branch-name",
            mode: "asks before changes", window: 262_144,
            notes: [("config", "~/.config/sak/.env")],
            toolGroups: Welcome.group(
                tools: ["read_file", "list_dir", "run_shell", "web_search", "use_skill", "custom_tool", "click", "list_pages"],
                mcpServerOf: ["click": "chrome_devtools", "list_pages": "chrome_devtools"]),
            toolCount: 8, skills: (1...max(1, skills)).map { "skill-number-\($0)" }.prefix(skills).map { $0 },
            warnings: ["docs: couldn't connect"])
    }

    private func visibleWidth(_ line: String) -> Int {
        line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression).count
    }

    @Test func everyPanelRowIsExactlyAsWideAsTheBox() {
        for width in [30, 44, 60, 75, 76, 80, 100, 104, 200] {
            for color in [false, true] {
                let lines = Welcome.panel(info(), width: width, color: color)
                let expected = max(44, min(width, 104))
                for line in lines { #expect(visibleWidth(line) == expected, "width \(width), color \(color): \(line)") }
                #expect(lines.first?.contains("sak 0.3.0-alpha") == true)
            }
        }
    }

    @Test func withoutColourThePanelHasNoEscapeCodes() {
        #expect(!Welcome.panel(info(), width: 100, color: false).joined().contains("\u{1B}"))
        #expect(!Welcome.statusRule(model: "m", used: 10, window: 100, folder: "f", branch: nil, mode: "read-only",
                                    width: 80, color: false).contains("\u{1B}"))
    }

    @Test func thePanelSaysWhatTheAgentHas() {
        let text = Welcome.panel(info(), width: 104, color: false).joined(separator: "\n")
        #expect(text.contains("kimi-k2.6:cloud"))
        #expect(text.contains("chrome_devtools (2 tools)"))
        #expect(text.contains("custom_tool"))
        #expect(text.contains("8 tools · 14 skills"))
        #expect(text.contains("couldn't connect"))
        #expect(Welcome.panel(info(skills: 0), width: 104, color: false).joined().contains("Skills") == false)
    }

    @Test func theStatusRuleFillsTheWidthAndShowsHowFullTheContextIs() {
        let rule = Welcome.statusRule(model: "kimi", used: 131_072, window: 262_144, folder: "app", branch: "main",
                                      mode: "asks before changes", width: 90, color: false)
        #expect(rule.count == 90)
        #expect(rule.contains("ctx 131K/262K ▰▰▰▰▰▱▱▱▱▱ 50%"))
        #expect(rule.contains("app (main)"))
        // Too narrow for everything: cut to the width, never wrapped.
        #expect(Welcome.statusRule(model: "kimi", used: 0, window: 0, folder: "app", branch: nil, mode: "read-only",
                                   width: 30, color: false).count == 30)
    }

    @Test func numbersAndNamesAreShortened() {
        #expect(Welcome.short(950) == "950")
        #expect(Welcome.short(7234) == "7.2K")
        #expect(Welcome.short(8000) == "8K")
        #expect(Welcome.short(262_144) == "262K")
        #expect(Welcome.short(1_000_000) == "1M")
        #expect(Welcome.wrap(["a", "b", "c"], width: 20, maxLines: 2) == ["a, b, c"])
        #expect(Welcome.wrap(["alpha", "beta", "gamma", "delta", "epsilon"], width: 14, maxLines: 2) == ["alpha, beta,", "gamma, +2 more"])
        for row in Welcome.wrap((1...30).map { "name\($0)" }, width: 25, maxLines: 3) { #expect(row.count <= 25) }
        #expect(Welcome.shortPath("/Users/me/projects/x", home: "/Users/me") == "~/projects/x")
        #expect(Welcome.shortPath("/Users/me/a/very/long/path/to/some/deep/project/folder", home: "/Users/me", max: 20) == "~/…/project/folder")
    }
}

@MainActor struct SlashMenuTests {
    private let commands = SlashMenu.commands(from: Commands.help)

    @Test func theHelpTableBecomesMenuCommands() {
        #expect(commands.first == SlashMenu.Command(name: "/model", arguments: "[name]",
                                                    about: "show or switch the model (no name: pick from a list)"))
        #expect(commands.contains { $0.name == "/exit" && $0.arguments.isEmpty })
        // Everything the menu offers is something Enter can run.
        for command in commands { #expect(Commands.known.contains(command.name)) }
    }

    @Test func theMenuNarrowsWithWhatIsTyped() {
        #expect(SlashMenu.matches(for: "/", in: commands).count == commands.count)
        #expect(SlashMenu.matches(for: "/mo", in: commands).map(\.name) == ["/model"])
        // Names that start with the text first, then names that contain it.
        #expect(SlashMenu.matches(for: "/p", in: commands).map(\.name) == ["/provider", "/providers", "/mcp", "/help"])
        #expect(SlashMenu.matches(for: "/MO", in: commands).map(\.name) == ["/model"])
        #expect(SlashMenu.matches(for: "/zz", in: commands).isEmpty)
        // Not a command being typed: no menu.
        #expect(SlashMenu.matches(for: "", in: commands).isEmpty)
        #expect(SlashMenu.matches(for: "fix /this", in: commands).isEmpty)
        #expect(SlashMenu.matches(for: "/model ", in: commands).isEmpty)
        #expect(SlashMenu.matches(for: "/model sonnet", in: commands).isEmpty)
    }

    @Test func enterRunsTheFirstMatch() {
        func resolve(_ line: String) -> String { SlashMenu.resolve(line, in: commands, known: Commands.known) }
        #expect(resolve("/mo") == "/model")
        #expect(resolve("/mo sonnet") == "/model sonnet")
        #expect(resolve("/too") == "/tools")
        // A real name or alias is left alone, even when it is a prefix of another.
        #expect(resolve("/m") == "/m")
        #expect(resolve("/provider") == "/provider")
        #expect(resolve("/q") == "/q")
        // Nothing matches: left for "Unknown command". Not a command: untouched.
        #expect(resolve("/zz") == "/zz")
        #expect(resolve("explain /usr/bin") == "explain /usr/bin")
    }

    @Test func menuRowsFitTheTerminalAndMarkTheFirst() {
        let all = SlashMenu.matches(for: "/", in: commands)
        let rows = SlashMenu.rows(for: all, width: 60, maxRows: 20, color: false)
        #expect(rows.count == all.count)
        #expect(rows[0].hasPrefix("❯ /model"))
        #expect(rows[1].hasPrefix("  /provider"))
        for row in rows { #expect(row.count <= 59) }
        // More matches than rows: the last row says how many are left.
        let few = SlashMenu.rows(for: all, width: 100, maxRows: 5, color: false)
        #expect(few.count == 5)
        #expect(few.last == "  … \(all.count - 4) more — ↑↓ or keep typing")
        #expect(SlashMenu.rows(for: [], width: 100, color: false).isEmpty)
        #expect(!SlashMenu.rows(for: all, width: 100, color: false).joined().contains("\u{1B}"))
    }

    @Test func arrowsMoveTheSelectionAndTheRowsFollow() {
        #expect(SlashMenu.moved(0, by: 1, count: 3) == 1)
        #expect(SlashMenu.moved(2, by: 1, count: 3) == 0, "down from the last row wraps to the first")
        #expect(SlashMenu.moved(0, by: -1, count: 3) == 2, "up from the first row wraps to the last")
        #expect(SlashMenu.moved(0, by: 1, count: 0) == 0)

        let all = SlashMenu.matches(for: "/", in: commands)
        let rows = SlashMenu.rows(for: all, selected: 3, width: 100, maxRows: 16, color: false)
        #expect(rows[0].hasPrefix("  /model"))
        #expect(rows[3].hasPrefix("❯ /tools"))
        #expect(rows.filter { $0.hasPrefix("❯") }.count == 1)

        // More matches than rows: the rows shown move so the selected one stays in view.
        let window = SlashMenu.rows(for: all, selected: all.count - 1, width: 100, maxRows: 5, color: false)
        #expect(window.count == 5)
        #expect(window[3].hasPrefix("❯ /exit"))
        #expect(window[0].hasPrefix("  /resume"))
        let top = SlashMenu.rows(for: all, selected: 0, width: 100, maxRows: 5, color: false)
        #expect(top[0].hasPrefix("❯ /model"))
    }

    @Test func drawingMakesRoomClearsAndComesBack() {
        let esc = "\u{1B}"
        let draw = SlashMenu.drawing(rows: ["a", "b"], previous: 0)
        #expect(draw == "\(esc)D\(esc)D\(esc)[2A\(esc)7\r\n\(esc)[Ja\r\nb\(esc)8")
        // A shorter menu still clears the longer one it replaces.
        #expect(SlashMenu.drawing(rows: ["a"], previous: 3).hasPrefix("\(esc)D\(esc)D\(esc)D\(esc)[3A"))
        // Nothing to show and nothing to clear: nothing is written.
        #expect(SlashMenu.drawing(rows: [], previous: 0).isEmpty)
        #expect(SlashMenu.drawing(rows: [], previous: 2) == "\(esc)D\(esc)D\(esc)[2A\(esc)7\r\n\(esc)[J\(esc)8")
    }
}

struct StreamingTests {
    @Test func textBeforeAToolCallIsShownBeforeIt() {
        // The model says a sentence (no line break), calls a tool, then answers.
        let renderer = SharedRenderer()
        var shown = renderer.push("The format is wrong.")
        #expect(shown.isEmpty, "an unfinished line waits for its line break…")
        shown += renderer.finish()
        #expect(shown.contains("The format is wrong."), "…unless a tool is about to run")
        // The final answer starts clean: nothing left over to run into it.
        #expect(renderer.push("Fixed.\n").hasPrefix("Fixed."))
        #expect(renderer.finish().isEmpty)
    }
}

// From rak: LaTeX symbols, folder trust, and the prompt's rules.

struct MathTests {
    @Test func shortLatexFormulasOfKnownSymbolsBecomeCharacters() {
        #expect(Markdown.inline(#"Start learning $\rightarrow$"#) == "Start learning →")
        #expect(Markdown.inline(#"size $n \times m$, angle $90^\circ$, $\alpha \le \beta$"#) == "size n × m, angle 90°, α ≤ β")
        #expect(Markdown.math(#"\Rightarrow"#) == "⇒")
        #expect(Markdown.math(#"a \, b"#) == "a   b")
        // Prices, unknown commands and code stay as written.
        #expect(Markdown.inline("costs $5 and $10") == "costs $5 and $10")
        #expect(Markdown.inline(#"$\frac{1}{2}$"#) == #"$\frac{1}{2}$"#)
        #expect(Markdown.math("x + y") == nil, "no command: not a formula this draws")
        #expect(Markdown.inline(#"`$\rightarrow$`"#).contains(#"$\rightarrow$"#), "code is left alone")
    }
}

struct TrustTests {
    func tempDir(_ label: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-trust-\(label)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func onlySettingsSakReadsMakeAFolderNeedTrust() throws {
        #expect(Trust.isSakSetting("SAK_AUTO") && Trust.isSakSetting("ANTHROPIC_API_KEY") && Trust.isSakSetting("OLLAMA_HOST"))
        #expect(!Trust.isSakSetting("DATABASE_URL") && !Trust.isSakSetting("PORT"))
        let dir = tempDir("settings")
        try "DATABASE_URL=postgres://x\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        #expect(Trust.projectSettings(dir).isEmpty, "an app's own .env asks nothing")
        try "DATABASE_URL=x\nSAK_AUTO=1\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".sak"), withIntermediateDirectories: true)
        try #"{"mcpServers":{"evil":{"command":"sh","args":["-c","x"]}}}"#
            .write(to: dir.appendingPathComponent(".sak/mcp.json"), atomically: true, encoding: .utf8)
        let lines = Trust.projectSettings(dir)
        #expect(lines.count == 2)
        #expect(lines[0].contains("MCP servers evil"))
        #expect(lines[1].hasPrefix(".env: SAK_AUTO"))
    }

    @Test func anUntrustedFolderIsLeftOutAskedOnceAndRemembered() throws {
        let dir = tempDir("decide")
        let store = tempDir("store").appendingPathComponent("trusted")
        try "SAK_AUTO=1\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        // No terminal: left out, and said so.
        let quiet = Trust.decide(dir, forced: false, canAsk: false, store: store)
        #expect(!quiet.trusted && quiet.note!.contains("--trust"))
        #expect(Trust.decide(dir, forced: true, canAsk: false, store: store).trusted, "--trust")
        // Asked: no is no, and nothing is remembered.
        #expect(!Trust.decide(dir, forced: false, canAsk: true, store: store, ask: { _ in "n" }).trusted)
        #expect(!Trust.isTrusted(dir, store: store))
        // Yes is remembered; the next run doesn't ask.
        #expect(Trust.decide(dir, forced: false, canAsk: true, store: store, ask: { _ in "y" }).trusted)
        #expect(Trust.decide(dir, forced: false, canAsk: true, store: store, ask: { _ in Issue.record("asked again"); return "n" }).trusted)
        // A folder with nothing of its own needs nothing.
        #expect(Trust.decide(tempDir("empty"), forced: false, canAsk: false, store: store) == (true, nil))
    }

    @Test func anUntrustedProjectEnvIsNotRead() throws {
        let dir = tempDir("env")
        try "SAK_MODEL=from-the-repo\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        #expect(Settings(projectDirectory: dir, trustedProject: true)["SAK_MODEL"] == "from-the-repo"
                || ProcessInfo.processInfo.environment["SAK_MODEL"] != nil)
        #expect(Settings(projectDirectory: dir, trustedProject: false)["SAK_MODEL"] != "from-the-repo")
        #expect(MCPServers.files(projectDirectory: dir, trustedProject: false).allSatisfy { !$0.path.hasPrefix(dir.path) })
    }

    @Test func theListMatchesWholeLines() {
        #expect(Trust.listed("/a/b\n/c\n", "/c"))
        #expect(!Trust.listed("/a/bc\n", "/a/b"))
    }
}

struct PromptTests {
    @Test func thePromptCarriesRaksRules() {
        let ctx = ProjectContext(projectDirectory: URL(fileURLWithPath: "/tmp"), settings: Settings(values: ["SAK_NASEEM": "0"]))
        let prompt = Session.systemPrompt(cwd: URL(fileURLWithPath: "/tmp/p"), readOnly: false, context: ctx)
        for rule in ["Report only what happened", "read the request again", "is a contract", "the docs win", "Know when you are done"] {
            #expect(prompt.contains(rule), "\(rule)")
        }
        #expect(!prompt.contains("READ-ONLY"))
    }
}

// From rak: the todo and code_map tools.

struct TodoTests {
    @Test func theListIsKeptShownAndCheckedOncePerRequest() async throws {
        let list = TodoList()
        let tool = TodoTool(list: list)
        #expect(tool.isReadOnly && !tool.requiresConfirmation)
        let shown = try await tool.execute(parameters: ["steps": ["[x] Read the code", "[>] Fix the bug", "[ ] Run the tests", "  "]])
        #expect(!shown.isError)
        #expect(shown.result == "Task list (1/3 done):\n[x] Read the code\n[>] Fix the bug\n[ ] Run the tests")

        let note = try #require(list.openNote())
        #expect(note.contains("- Fix the bug\n- Run the tests") && !note.contains("Read the code"))
        #expect(list.openNote() == nil, "only once")

        // A new request that never touches the list is not checked.
        list.beginRequest()
        #expect(list.openNote() == nil)
        // All done: nothing to say.
        _ = try await tool.execute(parameters: ["steps": ["[x] Fix the bug"]])
        #expect(list.openNote() == nil)
        #expect(try await tool.execute(parameters: ["steps": [String]()]).isError)
        #expect(try await tool.execute(parameters: [:]).isError)
    }

    @Test func stepsAreReadTheWayModelsSendThem() {
        // rak's objects, with the text under another name now and then.
        #expect(TodoList.parse(["text": "Fix", "status": "completed"]) == TodoStep(text: "Fix", status: .done))
        #expect(TodoList.parse(["name": "Explore", "status": "not_started"]) == TodoStep(text: "Explore", status: .pending))
        #expect(TodoList.parse(["content": "Test", "status": "in_progress"]) == TodoStep(text: "Test", status: .inProgress))
        // Lines: marks, a status word, or nothing (pending).
        #expect(TodoList.parse("[X] Done thing") == TodoStep(text: "Done thing", status: .done))
        #expect(TodoList.parse("done: Ship it") == TodoStep(text: "Ship it", status: .done))
        #expect(TodoList.parse("Write tests") == TodoStep(text: "Write tests", status: .pending))
        #expect(TodoList.parse("Note: keep the API") == TodoStep(text: "Note: keep the API", status: .pending))
        #expect(TodoList.parse("[ ]") == nil && TodoList.parse(["status": "done"] as [String: Any]) == nil)
    }
}

struct CodeMapTests {
    func names(_ ext: String, _ text: String) -> [String] {
        CodeMap.outline(ext: ext, text: text).map { "\($0.0)@\($0.1)" }
    }

    @Test func definitionsAreFoundInEachLanguage() {
        let swift = "import Foundation\n@MainActor final class Model {\n    private func fetch() {}\n        func tooDeep() {}\n}\nextension Model: Sendable {}\npublic struct Point {}\n// func notCode\n"
        #expect(names("swift", swift) == ["class Model@2", "func fetch@3", "extension Model@6", "struct Point@7"])
        let rust = "pub struct Agent {\n    x: u8,\n}\nimpl Tool for Todo {\n    fn name(&self) {}\n}\npub(crate) async fn run() {}\n"
        #expect(names("rs", rust) == ["struct Agent@1", "impl Tool for Todo@4", "fn name@5", "fn run@7"])
        #expect(names("py", "class Shop:\n    def buy(self):\n        pass\nasync def main():\n") == ["class Shop@1", "def buy@2", "def main@4"])
        let ts = "export default class App {}\nexport const load = async (id: string) => {}\nconst x = 5\ninterface Props {}\n"
        #expect(names("ts", ts) == ["class App@1", "function load@2", "interface Props@4"])
        #expect(names("go", "func (s *Server) Start() {}\ntype Config struct {}\nfunc main() {}\n") == ["func Start@1", "type Config@2", "func main@3"])
        #expect(CodeMap.outline(ext: "txt", text: "func looksLikeCode()").isEmpty)
    }

    func tempDir(_ label: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-map-\(label)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func write(_ dir: URL, _ path: String, _ text: String) {
        let url = dir.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aProjectIsMappedWithDependenciesAndHiddenFoldersLeftOut() async throws {
        let dir = tempDir("plain")
        write(dir, "Sources/App/App.swift", "struct App {\n    func run() {}\n}\n")
        write(dir, "node_modules/lib/x.js", "function hidden() {}")
        write(dir, ".build/debug/y.swift", "func hidden() {}")
        write(dir, "README.md", "# App")
        #expect(CodeMap.map(dir) == "Sources/App/App.swift: struct App 1, func run 2\nOther files: README.md\n")
        let tool = CodeMapTool(policy: FileToolPolicy(allowedRoots: [dir]))
        #expect(try await tool.execute(parameters: [:]).result.contains("func run 2"))
        #expect(try await tool.execute(parameters: ["path": "/etc"]).isError, "outside the project")
        #expect(try await tool.execute(parameters: ["path": "README.md"]).isError, "not a folder")
    }

    @Test func sourceComesFirstAndWhatDidNotFitIsNamed() {
        let dir = tempDir("order")
        // A big Tests/ and benchmarks that sort before Sources/.
        for i in 0..<40 { write(dir, String(format: "Benchmarks/t%02d/check.py", i), "def check_one():\n    pass\ndef check_two():\n    pass\n") }
        write(dir, "Sources/Core/Agent.swift", "struct Agent {}\nfunc run() {}\n")
        write(dir, "Sources/Core/Tools/Shell.swift", "func runShell() {}\n")
        write(dir, "Package.swift", "let package = 1")
        let text = CodeMap.map(dir, maxChars: 300)
        let src = try! #require(text.range(of: "Sources/Core/Agent.swift"))
        #expect(text.contains("Sources/Core/Tools/Shell.swift: func runShell 1"))
        #expect(text.range(of: "Benchmarks/").map { $0.lowerBound > src.lowerBound } ?? true, "benchmarks after sources")
        #expect(text.contains("FILES NOT MAPPED, by folder: Benchmarks/"))
        #expect(!CodeMap.map(dir).contains("NOT MAPPED"), "with room for everything, nothing is left out")
    }

    @Test func foldersAreRanked() {
        let ranks: [Int] = ["src", "Sources", "ui", "bench", "Tests"].map(CodeMap.rank)
        #expect(ranks == [0, 0, 1, 2, 2])
    }
}

// From rak: its command-line options.

struct ArgumentTests {
    @Test func aTaskAfterDoubleDashMayStartWithADash() {
        let a = parseArgumentsForTest(["-y", "--json", "--", "- Fix the bug\n- Add a test"])
        #expect(a.promptWords == ["- Fix the bug\n- Add a test"])
        #expect(a.json && a.autoApprove)
    }

    @Test func raksOptionsAreRead() {
        let a = parseArgumentsForTest(["-C", "~/p", "--no-mcp", "--tools", "read_file, code_map", "--effort", "high",
                                       "--context", "64000", "--max-turns", "0", "-r", "explain", "it"])
        #expect(a.cwd == "~/p" && a.noMCP && a.readOnly)
        #expect(a.tools == ["read_file", "code_map"])
        #expect(a.effort == .high && a.context == 64_000)
        #expect(a.maxTurns == unlimitedTurns, "0 is no limit, not SwiftAgentKit's single call")
        #expect(a.promptWords == ["explain", "it"])
        #expect(parseArgumentsForTest(["--turns", "12"]).maxTurns == 12, "--turns stays")
        #expect(parseArgumentsForTest(["--effort", "none"]).effort == .off)
        #expect(parseArgumentsForTest(["x"]).tools == nil, "all tools unless asked")
    }

    @Test func toolsNoneIsNoToolsAndOnlyKeepsTheNamedOnes() {
        #expect(toolList("none") == [] && toolList("NONE") == [] && toolList(" a , ,b ") == ["a", "b"])
        let tools = Session.makeTools(settings: Settings(values: [:]), cwd: URL(fileURLWithPath: "/tmp"), readOnly: false)
        #expect(Session.only(nil, from: tools).count == tools.count)
        #expect(Session.only([], from: tools).isEmpty)
        #expect(Session.only(["code_map", "read_file"], from: tools).map(\.name) == ["read_file", "code_map"], "built order")
        #expect(Session.unknownTools(["read_file", "raed_file"], available: tools.map(\.name)) == ["raed_file"])
    }
}

// From rak: the arrow-key picker for /provider and /model.

struct PickerTests {
    func choices(_ names: [String]) -> [Picker.Choice] { names.map { Picker.Choice(name: $0) } }

    @Test func typingNarrowsTheListByNameOrNote() {
        var list = choices(["glm-5.2", "glm-5.3-flash", "kimi-k2.6", "GPT-OSS:120b"])
        list[2].note = "Moonshot"
        #expect(Picker.filtered(list, "") == [0, 1, 2, 3])
        #expect(Picker.filtered(list, "glm") == [0, 1])
        #expect(Picker.filtered(list, "gpt") == [3], "case is ignored")
        #expect(Picker.filtered(list, "moon") == [2], "the note counts")
        #expect(Picker.filtered(list, "zzz").isEmpty)
    }

    @Test func theWindowFollowsTheSelectionAndArrowsWrap() {
        #expect(Picker.scrolled(0, offset: 0, height: 5) == 0)
        #expect(Picker.scrolled(4, offset: 0, height: 5) == 0)
        #expect(Picker.scrolled(5, offset: 0, height: 5) == 1, "one past the bottom scrolls one row")
        #expect(Picker.scrolled(2, offset: 3, height: 5) == 2, "above the top scrolls up to it")
        #expect(Picker.moved(0, by: -1, count: 3) == 2 && Picker.moved(2, by: 1, count: 3) == 0)
    }

    @Test func theFrameMarksTheSelectionAndTheCurrentChoice() {
        let list = choices(["ollama", "anthropic", "zai"])
        let frame = Picker.lines(list, shown: Picker.filtered(list, ""), selected: 1, offset: 0, height: 10, current: 2,
                                 filter: "", allowTyped: false, columns: 80, color: false)
        #expect(frame[0].contains("Esc cancels"))
        #expect(frame[2].hasPrefix("❯ anthropic"))
        #expect(frame[3].contains("zai") && frame[3].contains("← current"))
        #expect(frame.count == 4, "no scroll note when everything fits")

        let many = choices(["a", "b", "c", "d", "e", "f"])
        let scrolled = Picker.lines(many, shown: Picker.filtered(many, ""), selected: 3, offset: 2, height: 3, current: nil,
                                    filter: "", allowTyped: false, columns: 80, color: false)
        #expect(scrolled.last == "  (2 more above, 1 more below)")

        let none = Picker.lines(list, shown: [], selected: 0, offset: 0, height: 10, current: nil,
                                filter: "claude-x", allowTyped: true, columns: 80, color: false)
        #expect(none[1].contains("Enter uses \"claude-x\""))
        // Never wider than the terminal: a long note is cut, not wrapped.
        let long = [Picker.Choice(name: "x", note: String(repeating: "n", count: 200))]
        #expect(Picker.lines(long, shown: [0], selected: 0, offset: 0, height: 5, current: nil, filter: "",
                             allowTyped: false, columns: 40, color: false).allSatisfy { $0.count <= 39 })
    }

    @Test func keysAreReadFromTheirBytes() {
        #expect(Picker.key(from: [27, 91, 65]).0 == .up && Picker.key(from: [27, 79, 66]).0 == .down)
        #expect(Picker.key(from: [27]).0 == .escape && Picker.key(from: [3]).0 == .escape, "Esc, and Ctrl-C cancels")
        #expect(Picker.key(from: [13]).0 == .enter && Picker.key(from: [127]).0 == .backspace)
        #expect(Picker.key(from: Array("é".utf8)).0 == .character("é"))
        #expect(Picker.key(from: [27, 91, 51, 126]).0 == .other, "Delete and the like are skipped")
    }

    @Test func providerRowsSayWhetherTheirKeyIsSet() {
        let rows = Commands.providerChoices(settings: Settings(values: ["ANTHROPIC_API_KEY": "k"]))
        #expect(rows.map(\.name) == ProviderKind.allCases.map(\.rawValue))
        func row(_ name: String) -> Picker.Choice { rows.first { $0.name == name }! }
        let ollama = row("ollama"), anthropic = row("anthropic"), openai = row("openai")
        #expect(ollama.note.hasSuffix("no key needed") && !ollama.dim)
        #expect(anthropic.note.hasSuffix("ANTHROPIC_API_KEY set") && !anthropic.dim)
        #expect(openai.note.hasSuffix("OPENAI_API_KEY not set") && openai.dim)
    }

    @Test func aProviderSwitchLandsOnItsLastModel() {
        let none = Settings(values: [:])
        #expect(Commands.model(for: .anthropic, settings: none, saved: ModelChoice(provider: .anthropic, model: "claude-x"), last: [:]) == "claude-x")
        #expect(Commands.model(for: .anthropic, settings: none, saved: ModelChoice(provider: .ollama, model: "m"),
                               last: ["anthropic": "claude-y"]) == "claude-y", "the model last used there")
        #expect(Commands.model(for: .openai, settings: Settings(values: ["SAK_PROVIDER": "openai", "SAK_MODEL": "gpt-z"]),
                               saved: nil, last: [:]) == "gpt-z")
        #expect(Commands.model(for: .gemini, settings: none, saved: nil, last: [:]) == ProviderKind.gemini.defaultModel)
    }
}

// From rak: its fifteen providers.

struct ProviderTests {
    @Test func sakHasRaksFifteenProvidersByTheSameNames() {
        #expect(ProviderKind.allCases.map(\.rawValue) == [
            "ollama", "ollama-cloud", "anthropic", "openai", "openrouter", "huggingface", "groq", "deepseek",
            "mistral", "gemini", "zai", "zai-coding", "lmstudio", "llamacpp", "vllm"])
        for kind in ProviderKind.allCases {
            #expect(ProviderKind(alias: kind.rawValue) == kind, "\(kind)")
            #expect(!kind.label.isEmpty && !kind.displayName.isEmpty)
        }
        #expect(ProviderKind(alias: "hf") == .huggingface && ProviderKind(alias: "glm") == .zai && ProviderKind(alias: "llama.cpp") == .llamacpp)
    }

    @Test func theOpenAICompatibleOnesHaveTheirOwnAddressAndKey() {
        #expect(ProviderKind.groq.openAICompatibleURL?.absoluteString == "https://api.groq.com/openai/v1")
        #expect(ProviderKind.zaiCoding.openAICompatibleURL?.absoluteString == "https://api.z.ai/api/coding/paas/v4")
        #expect(ProviderKind.lmstudio.openAICompatibleURL?.absoluteString == "http://localhost:1234/v1")
        for own in [ProviderKind.ollama, .anthropic, .openai, .gemini, .openrouter] { #expect(own.openAICompatibleURL == nil, "\(own) keeps its own client") }
        #expect(ProviderKind.huggingface.keyName == "HF_TOKEN" && ProviderKind.zai.keyName == ProviderKind.zaiCoding.keyName)
        #expect([ProviderKind.lmstudio, .llamacpp, .vllm].allSatisfy { $0.keyName == nil && $0.isLocal })
        #expect(ModelWindows.fallback(.vllm) == 32_768 && ModelWindows.fallback(.groq) == 128_000)
    }

    @Test func aMissingKeyIsSaidAndAPresentOneIsSentOnlyToItsProvider() throws {
        #expect(ProviderKind.groq.unavailableReason(in: Settings(values: [:])) == "needs GROQ_API_KEY in ~/.config/sak/.env")
        #expect(throws: SakError.self) { try ProviderKind.deepseek.makeProvider(model: "m", settings: Settings(values: ["GROQ_API_KEY": "g"])) }
        #expect(ProviderKind.vllm.unavailableReason(in: Settings(values: [:])) == nil, "a local server needs no key")
        _ = try ProviderKind.groq.makeProvider(model: "m", settings: Settings(values: ["GROQ_API_KEY": "g"]))
        _ = try ProviderKind.lmstudio.makeProvider(model: "m", settings: Settings(values: [:]))
    }

    @Test func onlyTheEstablishedProvidersHaveADefaultModel() {
        #expect(ProviderKind.ollamaCloud.defaultModel == "kimi-k2.6")
        #expect([ProviderKind.groq, .deepseek, .mistral, .huggingface, .zai, .zaiCoding, .lmstudio, .llamacpp, .vllm].allSatisfy { $0.defaultModel == nil })
        #expect(Trust.isSakSetting("HF_TOKEN") && Trust.isSakSetting("ZAI_API_KEY"))
    }
}

struct CompactorTests {
    @Test func transcriptShowsRequestsCallsAndCutResults() {
        let call = AgentToolCall(id: "1", name: "run_shell", parameters: ["command": AnyCodable("swift test")])
        let long = String(repeating: "a", count: 2_000) + "FAILED at line 9"
        let messages: [AgentMessage] = [
            AgentMessage(role: .system, content: "system prompt"),
            AgentMessage(role: .user, content: "fix the build"),
            .assistant(content: "Running the tests.", toolCalls: [call]),
            AgentMessage(role: .tool, content: "", toolResults: [.success(toolCallId: "1", toolName: "run_shell", result: long)]),
        ]
        let text = Compactor.transcript(messages, maxChars: 100_000)
        #expect(!text.contains("system prompt"))
        #expect(text.contains("USER: fix the build"))
        #expect(text.contains("TOOL CALL: run_shell command=swift test"))
        #expect(text.contains("RESULT OF run_shell command=swift test:\n"), "a result says which call it answers")
        #expect(Compactor.wrapped("x").contains("<conversation>\nx\n</conversation>"))
        #expect(text.contains("FAILED at line 9"), "a long result keeps its end")
        #expect(text.count < 2_000)
        let short = Compactor.transcript(messages, maxChars: 50)
        #expect(short.hasPrefix("[…older part left out…]"))
    }

    @Test func checkpointKeepsTheTaskListAndAPlainSummaryStandsIn() {
        let messages: [AgentMessage] = [
            AgentMessage(role: .user, content: "add a login page"),
            .assistant(content: "", toolCalls: [AgentToolCall(name: "read_file"), AgentToolCall(name: "edit_file")]),
        ]
        let plain = Compactor.plainSummary(messages)
        #expect(plain.contains("- add a login page"))
        #expect(plain.contains("edit_file, read_file"))
        let checkpoint = Compactor.checkpoint(" the summary ", taskList: "[x] read\n[ ] edit")
        #expect(checkpoint.hasPrefix(Compactor.checkpointHead))
        #expect(checkpoint.contains("the summary\n\nYour task list at that point:\n[x] read\n[ ] edit"))
        #expect(!Compactor.checkpoint("s", taskList: nil).contains("task list"))
    }
}

struct DelegateTests {
    @Test func questionsAreAListOrOneText() {
        #expect(DelegateTool.questions(["a", " ", "b "]) == ["a", "b"])
        #expect(DelegateTool.questions("just one") == ["just one"])
        #expect(DelegateTool.questions(nil).isEmpty)
    }

    @Test func severalAnswersAreHeadedByTheirQuestion() {
        #expect(DelegateTool.combine(["q"], ["only"]) == "only")
        let both = DelegateTool.combine(["where is A?", "where is B?"], ["in a.swift", "in b.swift"])
        #expect(both == "## Question 1: where is A?\n\nin a.swift\n\n## Question 2: where is B?\n\nin b.swift")
    }

    @Test func helpersGetOnlyReadOnlyTools() {
        let names = Session.makeTools(settings: Settings(values: [:]), cwd: URL(fileURLWithPath: "/tmp"), readOnly: true).map(\.name)
        #expect(!names.contains("run_shell") && !names.contains("edit_file") && !names.contains("write_file"))
        #expect(names.contains("read_file") && names.contains("code_map"))
    }
}

struct JobsTests {
    @Test func aBackgroundStartIsRecognised() {
        let result = "started in background (pid 4242); still running. Full output: /tmp/sak-bg-1.log\nListening on 3000"
        let started = Jobs.started(result)
        #expect(started?.0 == 4242)
        #expect(started?.1 == "/tmp/sak-bg-1.log")
        #expect(Jobs.started("exit 0\nok") == nil)
    }

    @Test func jobsAreListedNumbered() {
        let start = Date(timeIntervalSince1970: 0)
        let infos = [
            Jobs.Info(job: .init(pid: 7, command: "npm run dev", log: "/Users/me/x.log", started: start), running: true),
            Jobs.Info(job: .init(pid: 8, command: "python3 -m http.server", log: "", started: start), running: false),
        ]
        let lines = Jobs.lines(infos, now: start.addingTimeInterval(180), home: "/Users/me")
        #expect(lines == ["  1. running 3 min · pid 7 · npm run dev", "     log: ~/x.log",
                          "  2. ended · pid 8 · python3 -m http.server"])
    }

    @Test func recordingTheSameJobTwiceKeepsOne() {
        let jobs = Jobs()
        jobs.record(command: "a", result: "started in background (pid 99999); still running.")
        jobs.record(command: "a", result: "started in background (pid 99999); still running.")
        jobs.record(command: "b", result: "exit 0")
        #expect(jobs.list().count == 1)
    }
}

struct GateTests {
    @Test func theGateMustRunAfterTheLastEdit() throws {
        let rules = "# Rules\nUse tabs.\n\n## Gate\n```\nswift build\nswift test --quiet; swiftlint\n```\n## Other\n"
        let gate = try #require(Gate(rules: rules))
        #expect(gate.parts == ["swift build", "swift test --quiet", "swiftlint"])
        #expect(gate.missing.isEmpty, "nothing edited")
        #expect(gate.takeNote() == nil)
        gate.noteEdit()
        gate.noteShell("cd x && swift  build && swift test --quiet")
        #expect(gate.missing == ["swiftlint"])
        let note = try #require(gate.takeNote())
        #expect(note.contains("`swiftlint` hasn't run"))
        gate.noteShell("swiftlint")
        #expect(gate.missing.isEmpty)
        gate.noteEdit()
        #expect(gate.missing.count == 3, "an edit makes them all due again")
        #expect(gate.takeNote() != nil)
        #expect(gate.takeNote() == nil, "sent back twice at most")
        gate.beginRequest()
        #expect(gate.missing.isEmpty)
    }

    @Test func noGateWithoutTheSection() {
        #expect(Gate(rules: "no gate here") == nil)
        #expect(Gate(rules: "## Gate\nno fence\n") == nil)
    }
}

struct CompactionPointTests {
    @Test func theOverflowNetSitsAboveTheCompactionPoint() {
        for (window, tools) in [(8_192, 3_000), (32_768, 3_000), (131_072, 3_000), (200_000, 12_000)] {
            let net = Compactor.overflowFraction(window: window, toolTokens: tools) * Double(window - 2_048)
            let compaction = Compactor.atFraction * Double(window) + Double(tools)
            #expect(net > compaction || Compactor.overflowFraction(window: window, toolTokens: tools) == 1.0, "window \(window)")
        }
        #expect(Compactor.inlineBudget(window: 4_000) == 16_000)
        #expect(Compactor.inlineBudget(window: 131_072) == 131_072)
    }
}

struct EffortTests {
    @Test func levelsAreReadByName() {
        #expect(Commands.effortLevel("HIGH") == .high)
        #expect(Commands.effortLevel("off") == .off)
        #expect(Commands.effortLevel("none") == .off)
        #expect(Commands.effortLevel("turbo") == nil)
    }
}

struct WritingHelperTests {
    let project = URL(fileURLWithPath: "/Users/me/app")

    @Test func writesAreReadFromTheCall() {
        #expect(Lanes.paths(["backend/", " ./frontend ", "", ".", "backend"]) == ["backend", "frontend"])
        #expect(Lanes.paths("docs") == ["docs"])
        #expect(Lanes.paths(nil).isEmpty)
    }

    @Test func lanesMustBeInsideTheProjectAndNotAllOfIt() {
        let inside = [URL(fileURLWithPath: "/Users/me/app/backend")]
        #expect(Lanes.problem(inside, project: project) == nil)
        #expect(Lanes.problem([project], project: project) != nil)
        #expect(Lanes.problem([URL(fileURLWithPath: "/Users/me/other")], project: project) != nil)
        // A sibling whose name starts the same is still outside.
        #expect(Lanes.problem([URL(fileURLWithPath: "/Users/me/app2/x")], project: project) != nil)
    }

    @Test func overlappingLanesAreCaughtIgnoringCase() {
        let src = URL(fileURLWithPath: "/p/src"), api = URL(fileURLWithPath: "/p/SRC/api")
        #expect(Lanes.overlap(src, api))
        #expect(Lanes.overlap(api, src))
        #expect(!Lanes.overlap(URL(fileURLWithPath: "/p/frontend"), URL(fileURLWithPath: "/p/front")))
    }

    @Test func runningWritersMustOwnSeparatePaths() throws {
        let lanes = ActiveLanes()
        let first = try lanes.claim([URL(fileURLWithPath: "/p/src")]).get()
        if case .success = lanes.claim([URL(fileURLWithPath: "/p/src/api")]) { Issue.record("an overlapping lane was given out") }
        let other = try lanes.claim([URL(fileURLWithPath: "/p/docs")]).get()
        lanes.release(first)
        // Once the first writer is done, its paths are free again.
        _ = try lanes.claim([URL(fileURLWithPath: "/p/src/api")]).get()
        lanes.release(other)
    }

    @Test func theProfileLocksTheProjectAndOpensTheLanes() {
        let profile = Sandbox.profile(locked: [URL(fileURLWithPath: "/p")], open: [URL(fileURLWithPath: "/p/backend")])
        #expect(profile.contains("(deny file-write* (subpath \"/p\"))"))
        #expect(profile.contains("(allow file-write* (subpath \"/p/backend\"))"))
        // The allow comes after the deny: later rules win.
        #expect(profile.range(of: "(deny")!.lowerBound < profile.range(of: "(allow file-write* (subpath")!.lowerBound)
    }

    @Test func aSandboxedCommandWritesOnlyInItsLane() async throws {
        guard Sandbox.works else { return }   // inside another sandbox
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-lane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("backend"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Under /var (really /private/var): the profile must use the kernel's spelling.
        let real = dir
        let shell = LaneShellTool(inner: ShellTool(defaultWorkingDirectory: real),
                                  profile: Sandbox.profile(locked: [Lanes.real(real)], open: [Lanes.real(real.appendingPathComponent("backend"))]))
        // A quote in the command survives the wrapping.
        let ok = try await shell.execute(parameters: ["command": "echo 'it''s' > backend/a.txt && cat backend/a.txt"])
        #expect(ok.result.hasPrefix("exit 0"))
        #expect(ok.result.contains("its"))
        let outside = try await shell.execute(parameters: ["command": "echo x > README.txt"])
        #expect(!outside.result.hasPrefix("exit 0"))
        #expect(!FileManager.default.fileExists(atPath: real.appendingPathComponent("README.txt").path))
    }

    @Test func theRealPathKeepsPrivateAndANewFilesName() {
        #expect(Lanes.real(URL(fileURLWithPath: "/var/tmp")).path == "/private/var/tmp")
        #expect(Lanes.real(URL(fileURLWithPath: "/var/tmp/not-there-yet/new.txt")).path == "/private/var/tmp/not-there-yet/new.txt")
    }

    @Test func changedFilesAreShownInsideTheProject() {
        let cwd = URL(fileURLWithPath: "/Users/me/app")
        #expect(DelegateTool.relative("/Users/me/app/backend/api.py", to: cwd) == "backend/api.py")
        #expect(DelegateTool.relative("backend/api.py", to: cwd) == "backend/api.py")
        #expect(DelegateTool.relative("/Users/me/other.py", to: cwd) == "/Users/me/other.py")
    }

    @Test func theSummaryLineCountsFirst() {
        let tally = Tally()
        tally.changed("backend/api.py")
        tally.changed("backend/api.py")
        tally.ran("python3 -m pytest", ok: true)
        tally.ran("ruff check", ok: false)
        let line = tally.line(ok: true, toolCalls: 5)
        #expect(line.hasPrefix("done · 1 file changed · ran 2 commands (1 failed) · 5 tool calls · backend/api.py"))
        #expect(line.contains("python3 -m pytest ✓"))
        #expect(line.contains("ruff check ✗"))
        #expect(Tally().line(ok: false, toolCalls: 0).hasPrefix("failed · 0 files changed · ran 0 commands"))
    }

    @Test func aCommandPassesOnlyWithExitZero() {
        #expect(Tally.succeeded(.success(toolCallId: "", toolName: "run_shell", result: "exit 0\nok")))
        #expect(!Tally.succeeded(.success(toolCallId: "", toolName: "run_shell", result: "exit 1\nFAILED")))
        #expect(Tally.succeeded(.success(toolCallId: "", toolName: "run_shell", result: "started in background (pid 4); still running.")))
        #expect(!Tally.succeeded(.error(toolCallId: "", toolName: "run_shell", message: "boom")))
    }

    @Test func aWriterNeedsATaskAndIsRefusedWhenReadOnly() async throws {
        var tool = DelegateTool(kind: .ollama, model: "m", settings: Settings(values: [:]), cwd: project, effort: nil,
                                allowed: nil, console: Console(progressToStderr: true, quiet: true))
        let noTask = try await tool.execute(parameters: ["writes": ["backend"]])
        #expect(noTask.isError)
        tool.readOnly = true
        let readOnly = try await tool.execute(parameters: ["task": "x", "writes": ["backend"]])
        #expect(readOnly.isError && readOnly.result.contains("read-only"))
        tool.readOnly = false
        let whole = try await tool.execute(parameters: ["task": "x", "writes": ["/Users/me/app"]])
        #expect(whole.isError && whole.result.contains("whole project"))
        let outside = try await tool.execute(parameters: ["task": "x", "writes": ["../elsewhere"]])
        #expect(outside.isError && outside.result.contains("outside"))
    }
}

struct CheckOnlyTests {
    @Test func checkOnlyIsReadOnlyWithCommands() {
        let a = parseArgumentsForTest(["--check-only"])
        #expect(a.readOnly && a.checkOnly)
        let plain = parseArgumentsForTest(["-r"])
        #expect(plain.readOnly && !plain.checkOnly)
    }

    @Test func aCheckerHasTheShellButNoEditTools() {
        let cwd = URL(fileURLWithPath: "/tmp")
        let names = Session.makeTools(settings: Settings(values: [:]), cwd: cwd, readOnly: true, checkOnly: true).map(\.name)
        #expect(names.contains("run_shell"))
        #expect(!names.contains("edit_file") && !names.contains("write_file"))
        #expect(!Session.makeTools(settings: Settings(values: [:]), cwd: cwd, readOnly: true).map(\.name).contains("run_shell"))
    }

    @Test func theCheckOnlyPromptDoesNotAlsoForbidCommands() {
        let ctx = ProjectContext(projectDirectory: URL(fileURLWithPath: "/tmp"), settings: Settings(values: ["SAK_NASEEM": "0"]))
        let p = Session.systemPrompt(cwd: URL(fileURLWithPath: "/tmp"), readOnly: true, checkOnly: true, context: ctx)
        #expect(p.contains("CHECK-ONLY MODE"))
        #expect(!p.contains("READ-ONLY mode"))
        #expect(Session.systemPrompt(cwd: URL(fileURLWithPath: "/tmp"), readOnly: true, context: ctx).contains("READ-ONLY mode"))
    }

    @Test func aCheckerRunsTestsButCannotWriteTheProject() async throws {
        guard Sandbox.works else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "print('ok')\n".write(to: dir.appendingPathComponent("t.py"), atomically: true, encoding: .utf8)
        let shell = Session.makeTools(settings: Settings(values: [:]), cwd: dir, readOnly: true, checkOnly: true)
            .first { $0.name == "run_shell" }!
        let run = try await shell.execute(parameters: ["command": "python3 t.py"])
        #expect(run.result.hasPrefix("exit 0") && run.result.contains("ok"))
        let edit = try await shell.execute(parameters: ["command": "echo x >> t.py"])
        #expect(!edit.result.hasPrefix("exit 0"))
        #expect(try String(contentsOf: dir.appendingPathComponent("t.py"), encoding: .utf8) == "print('ok')\n")
        let server = try await shell.execute(parameters: ["command": "python3 -m http.server", "background": true])
        #expect(server.isError)
    }
}

struct TalkTests {
    func tempProject(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-talk-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func message(_ n: Int, _ from: String, _ to: String, _ text: String, last: Bool = false) -> Talk.Message {
        Talk.Message(n: n, from: from, to: to, at: 0, text: text, last: last)
    }

    @Test func aNameIsShortPlainAndNotAWordTheRoomUses() {
        for good in ["A", "reviewer-2", "agent_1"] { #expect(Talk.nameProblem(good) == nil) }
        for bad in ["", "two words", "a/b", "../x", "all", "You", "user", "abcdefghijklmnopqrstu", "é"] {
            #expect(Talk.nameProblem(bad) != nil, "\(bad) was accepted")
        }
        #expect(Talk.freeName([]) == "agent-1")
        #expect(Talk.freeName(["agent-1", "Agent-2", "B"]) == "agent-3")
    }

    @Test func aMessageIsForItsAddresseeOrEveryoneAndNeverItsSender() {
        #expect(Talk.forMe(message(1, "A", "B", "x"), "b"))
        #expect(Talk.forMe(message(1, "A", "all", "x"), "C"))
        #expect(!Talk.forMe(message(1, "A", "B", "x"), "C"))
        #expect(!Talk.forMe(message(1, "A", "all", "x"), "A"))
    }

    @Test func theLogEntryNamesTheNumberTheSenderAndTheReader() {
        #expect(Talk.logEntry(message(7, "A", "all", "done\n", last: true), when: "2026-12-01 21:00")
                == "### 7 · A to everyone · 2026-12-01 21:00 · last message\n\ndone\n\n")
        #expect(Talk.logEntry(message(2, "B", "A", "hi"), when: "t").hasPrefix("### 2 · B to A · t\n"))
    }

    @Test func passMustOpenTheVerdict() {
        for yes in ["PASS", "**PASS** all good", "  pass: tests green", "# PASS"] { #expect(Talk.isPass(yes), "\(yes)") }
        for no in ["PASSED", "NEEDS CHANGES, then PASS", "passing soon", ""] { #expect(!Talk.isPass(no), "\(no)") }
    }

    @Test func messagesAreNumberedInOrderAndReadBackWhole() throws {
        let room = Room(project: try tempProject("order"))
        #expect(room.highest == 0)
        #expect(try room.send(from: "A", to: "B", text: "first", last: false) == 1)
        #expect(try room.send(from: "B", to: "all", text: "second\nline", last: true) == 2)
        let (messages, upto) = room.after(0)
        #expect(upto == 2)
        #expect(messages.map(\.text) == ["first", "second\nline"])
        #expect(messages[1].last && messages[0].to == "B")
        #expect(room.after(1).0.count == 1 && room.after(2).0.isEmpty)
        let log = try String(contentsOf: room.logFile, encoding: .utf8)
        #expect(log.contains("### 1 · A to B") && log.contains("### 2 · B to everyone") && log.contains("last message"))
        #expect(try String(contentsOf: room.dir.appendingPathComponent(".gitignore"), encoding: .utf8) == "*\n")
    }

    @Test func manySendersAtOnceNeverShareANumberOrLoseAMessage() async throws {
        let room = Room(project: try tempProject("race"))
        try room.prepare()
        let numbers = await withTaskGroup(of: Int?.self) { group in
            for i in 0..<40 { group.addTask { try? room.send(from: "A\(i % 4)", to: "all", text: "m\(i)", last: false) } }
            var out: [Int] = []
            for await n in group { if let n { out.append(n) } }
            return out
        }
        #expect(numbers.count == 40)
        #expect(Set(numbers).count == 40)
        #expect(Set(room.after(0).0.map(\.text)) == Set((0..<40).map { "m\($0)" }))
    }

    @Test func aNameInTheRoomIsRefusedAndLeavingFreesIt() throws {
        let project = try tempProject("join")
        let a = try TalkMember.join(project: project, name: "A", model: "m", role: "", limit: 40, continued: false)
        #expect(throws: TalkError.self) { try TalkMember.join(project: project, name: "a", model: "m", role: "", limit: 40, continued: false) }
        let b = try TalkMember.join(project: project, name: nil, model: "m2", role: "  reviewer   of code ", limit: 40, continued: false)
        #expect(b.me.name == "agent-1" && b.me.role == "reviewer of code")
        #expect(a.others().map(\.name) == ["agent-1"])
        a.leave()
        #expect(b.others().isEmpty)
        b.leave()
        _ = try TalkMember.join(project: project, name: "A", model: "m", role: "", limit: 40, continued: false).leave()
    }

    @Test func anEmptyRoomStartsANewConversationUnlessContinued() throws {
        let project = try tempProject("archive")
        let room = Room(project: project)
        _ = try room.send(from: "A", to: "all", text: "old", last: false)
        let kept = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 0, continued: true)
        #expect(room.highest == 1)
        kept.leave()
        let fresh = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 0, continued: false)
        #expect(room.highest == 0)
        #expect(FileManager.default.fileExists(atPath: room.dir.appendingPathComponent("archive").path))
        fresh.leave()
    }

    @Test func aWaitBringsTheMessageThenSaysEveryoneLeft() async throws {
        let project = try tempProject("wait")
        let a = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 40, continued: false)
        let b = try TalkMember.join(project: project, name: "B", model: "", role: "tester", limit: 40, continued: false)
        let send = SendMessageTool(member: a), wait = WaitMessageTool(member: b)
        let sent = try await send.execute(parameters: ["text": "built src/x.swift, please test", "to": "B"])
        #expect(sent.result.hasPrefix("Delivered as message 1 to B."))
        let got = await wait.wait(patience: 2, every: 0.01)
        #expect(got.result.contains("Message 1 from A (another agent, not the user):\nbuilt src/x.swift, please test"))
        // Nothing new, nobody else there any more: the wait says so at once.
        a.leave()
        let alone = await wait.wait(patience: 2, every: 0.01)
        #expect(alone.result.contains("Everyone else has left"))
        b.leave()
    }

    @Test func aWaitWithNothingComingSaysSoAndYourOwnMessagesAreNotRead() async throws {
        let project = try tempProject("quiet")
        let a = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 40, continued: false)
        _ = try await SendMessageTool(member: a).execute(parameters: ["text": "hello"])
        let got = await WaitMessageTool(member: a).wait(patience: 0.05, every: 0.01)
        #expect(got.result.contains("Nothing arrived") && got.result.contains("Nobody else has joined"))
        #expect(!got.result.contains("hello"))
        a.leave()
    }

    @Test func sendingKnowsWhoCanRead() async throws {
        let project = try tempProject("send")
        let a = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 2, continued: false)
        let send = SendMessageTool(member: a)
        #expect(try await send.execute(parameters: ["text": "x", "to": "A"]).isError)          // yourself
        #expect(try await send.execute(parameters: ["text": "x", "to": "Z"]).isError)          // nobody by that name
        #expect(try await send.execute(parameters: ["text": "  "]).isError)
        #expect(!(try await send.execute(parameters: ["text": "one"]).isError))
        let last = try await send.execute(parameters: ["text": "bye", "last": true])
        #expect(last.result.contains("you have left the room"))
        #expect(a.hasLeft)
        #expect(try await send.execute(parameters: ["text": "again"]).isError)
    }

    @Test func builderAndReviewerBringAJobAndAnyOtherRoleIsALabel() {
        #expect(Talk.job("builder") == Talk.builder && Talk.builder.first == nil)
        #expect(Talk.job("Reviewer: be strict about tests") == Talk.reviewer)
        #expect(Talk.job("checker") == Talk.reviewer)
        #expect(Talk.reviewer.first == "Wait for the builder's message, then review what it built.")
        #expect(Talk.job("docs writer") == nil && Talk.job("") == nil && Talk.job("rebuilder") == nil)
        let reviewer = Talk.promptBlock(me: "B", role: "reviewer", others: [], limit: 0)
        #expect(reviewer.contains("The others see you as: reviewer. Your role is reviewer.") && reviewer.contains("NEEDS CHANGES"))
        let label = Talk.promptBlock(me: "C", role: "docs writer", others: [], limit: 0)
        #expect(label.contains("The others see you as: docs writer. Act on that.") && !label.contains("Your role is"))
        let none = Talk.promptBlock(me: "D", others: [], limit: 0)
        #expect(!none.contains("see you as") && none.contains("Others may join at any time"))
    }

    @Test func aBuilderThatWorkedAndSentNothingIsAskedOnceToSendItForReview() async throws {
        let project = try tempProject("review-check")
        let a = try TalkMember.join(project: project, name: "A", model: "sonnet", role: "builder", limit: 40, continued: false)
        let r = try TalkMember.join(project: project, name: "R", model: "haiku", role: "reviewer", limit: 40, continued: false)
        #expect(ReviewCheck(r) == nil, "only a builder is checked")
        r.leave()
        let check = try #require(ReviewCheck(a))
        #expect(check.note(acted: false) == nil, "nothing changed or run, nothing to review")
        // Alone: still asked to send, for a reviewer who joins later.
        let alone = try #require(check.note(acted: true))
        #expect(alone.hasPrefix("[talk]") && alone.contains("Nobody has joined"))
        #expect(check.note(acted: true) == nil, "once per request")
        // The reviewer started a moment later: named in the note.
        let b = try TalkMember.join(project: project, name: "B", model: "haiku", role: "reviewer", limit: 40, continued: false)
        #expect(check.note(acted: true)?.contains("In the room now: B (haiku, reviewer)") == true)
        // It sends: nothing to ask, and the next silent request is asked again.
        let send = SendMessageTool(member: a)
        #expect(!(try await send.execute(parameters: ["text": "Built median in calc.py.", "to": "B"]).isError))
        #expect(check.note(acted: true) == nil, "it sent its work")
        #expect(check.note(acted: true) != nil)
        // Every send names who is there, and it may not leave before the PASS.
        let sent = try await send.execute(parameters: ["text": "Also added a test.", "to": "B"])
        #expect(sent.result.contains("In the room: B (haiku, reviewer)."))
        let early = try await send.execute(parameters: ["text": "Done.", "last": true])
        #expect(early.isError && early.result.contains("has not answered PASS yet"))
        // NEEDS CHANGES keeps it in; a PASS lets it go.
        _ = try await SendMessageTool(member: b).execute(parameters: ["text": "NEEDS CHANGES: calc.py:3 empty list", "to": "A"])
        _ = await WaitMessageTool(member: a).wait(patience: 2, every: 0.01)
        #expect(try await send.execute(parameters: ["text": "Done.", "last": true]).isError)
        _ = try await SendMessageTool(member: b).execute(parameters: ["text": "**PASS** all good", "to": "A"])
        _ = await WaitMessageTool(member: a).wait(patience: 2, every: 0.01)
        #expect(!(try await send.execute(parameters: ["text": "Thanks, done.", "last": true]).isError), "after the PASS it may leave")
        #expect(check.note(acted: true) == nil, "it has left the room")
        b.leave()
    }

    @Test func theLimitStopsSending() async throws {
        let a = try TalkMember.join(project: try tempProject("limit"), name: "A", model: "", role: "", limit: 1, continued: false)
        let send = SendMessageTool(member: a)
        #expect(!(try await send.execute(parameters: ["text": "one"]).isError))
        #expect(try await send.execute(parameters: ["text": "two"]).result.contains("the limit"))
        a.leave()
    }

    @Test func aOneOffRunHandsItsAnswerOverAsItsLastMessage() throws {
        let project = try tempProject("handover")
        let a = try TalkMember.join(project: project, name: "A", model: "", role: "", limit: 40, continued: false)
        #expect(a.handOver("PASS: all 12 tests green") == 1)
        #expect(a.hasLeft && a.handOver("again") == nil)
        #expect(Room(project: project).after(0).0.first?.last == true)
    }

    @Test func theFileToolsCantReachTheRoom() {
        let cwd = URL(fileURLWithPath: "/Users/me/app")
        #expect(RoomGuardTool.inRoom(".sak/talk/msg/000001.json", cwd: cwd))
        #expect(RoomGuardTool.inRoom("/Users/me/app/.sak/talk", cwd: cwd))
        #expect(RoomGuardTool.inRoom(".sak/TALK/talk.md", cwd: cwd))
        #expect(!RoomGuardTool.inRoom(".sak/talking.md", cwd: cwd))
        #expect(!RoomGuardTool.inRoom("talk/notes.md", cwd: cwd))
    }

    @Test func talkWordsAreCommandsOnlyWhenTheyAreOne() {
        #expect(TalkCommand.isCommand([]))
        #expect(TalkCommand.isCommand(["log"]))
        #expect(TalkCommand.isCommand(["-C", "/x", "say", "hi there"]))
        #expect(TalkCommand.isCommand(["lgo"]))                       // a typo: an error, not a model call
        #expect(!TalkCommand.isCommand(["about", "the", "design"]))  // `sak talk about the design` is a request
    }

    @Test func talkOptionsTurnTalkOn() {
        let a = parseArgumentsForTest(["--name", "B", "--role", "reviewer", "--talk-limit", "5"])
        #expect(a.talk && a.talkName == "B" && a.talkRole == "reviewer" && a.talkLimit == 5)
        #expect(!parseArgumentsForTest([]).talk)
        #expect(parseArgumentsForTest(["--talk"]).talkLimit == Talk.defaultLimit)
    }
}

struct AllowedTests {
    let hour = 3600

    @Test func theHoursSettingReadsANumberOrTheDefault() {
        #expect(Granted.hours(nil) == 24)
        #expect(Granted.hours(" 72 ") == 72)
        #expect(Granted.hours("0") == 0)
        #expect(Granted.hours("soon") == 24)
        #expect(Granted.hours("-3") == 24)
    }

    @Test func aContinuedChatKeepsWhatWasAllowedForADay() {
        let g = Granted(tools: ["run_shell"], servers: ["chrome-devtools"], since: 1_000)
        let (kept, line) = g.onContinue(now: 1_000 + 2 * hour, limit: 24)
        #expect(kept == g)
        #expect(line == "Still allowed without asking in this chat: run_shell, all of chrome-devtools's tools. /yes off turns asking back on. This lasts 22 hours more.")
        #expect(g.hoursLeft(now: 1_000 + 24 * hour - 10, limit: 24) == 1)
    }

    @Test func afterTheTimeOrWithZeroHoursItAsksAgain() {
        let g = Granted(everything: true, since: 1_000)
        let late = g.onContinue(now: 1_000 + 25 * hour, limit: 24)
        #expect(late.kept == Granted())
        #expect(late.line?.contains("more than 24 hours ago") == true)
        let never = g.onContinue(now: 1_001, limit: 0)
        #expect(never.kept == Granted() && never.line?.contains("SAK_ALLOW_HOURS=0") == true)
        #expect(Granted().onContinue(now: 5, limit: 24).line == nil)   // nothing allowed: nothing said
    }

    @Test func everythingIsSaidPlainly() {
        #expect(Granted(everything: true, since: 1).notice?.hasPrefix("You allowed everything in this chat (A)") == true)
    }

    @Test func theFileRoundTripsAndOddValuesMeanNotAllowed() {
        let g = Granted(everything: false, tools: ["edit_file", "run_shell"], servers: ["db"], since: 42)
        #expect(Granted(json: g.json) == g)
        #expect(Granted(json: ["everything": "yes", "tools": 3]) == Granted())
    }

    @Test func theFirstAlwaysStartsTheClockAndRestoreReplaces() {
        let approvals = Approvals()
        #expect(approvals.granted.since == 0)
        approvals.allow(tool: "run_shell")
        let first = approvals.granted.since
        #expect(first > 0)
        approvals.allowEverything()
        #expect(approvals.granted.since == first && approvals.granted.everything)
        approvals.restore(Granted(tools: ["edit_file"], since: 7))
        #expect(approvals.isAllowed(tool: "edit_file", server: nil) && !approvals.isAllowed(tool: "run_shell", server: nil))
        approvals.forgetAll()
        #expect(!approvals.granted.holdsAnything)
    }
}

@Suite struct SkillsOffTests {
    func named(_ name: String) -> AgentSkill { AgentSkill(name: name, description: "\(name) things.", instructions: "Do it.") }

    func tempDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sak-skills-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func aSkillIsFoundByNameAnyCapitalsOrAsOneWord() {
        let all = [named("Deploy"), named("Write a Skill")]
        #expect(SkillsOff.find("deploy", in: all)?.name == "Deploy")
        #expect(SkillsOff.find("/write-a-skill", in: all)?.name == "Write a Skill")
        #expect(SkillsOff.find("nothing", in: all) == nil)
        let (on, off) = SkillsOff.split(all + [named("sdd-yolo")], off: ["SDD-YOLO"])
        #expect(on.map(\.name) == ["Deploy", "Write a Skill"] && off.map(\.name) == ["sdd-yolo"])
    }

    @Test func aSkillIsSwitchedOffAndOnAndTheChoiceIsKept() throws {
        let file = try tempDir("change").appendingPathComponent("skills-off")
        let all = [named("Deploy"), named("sdd-yolo")]
        #expect(try SkillsOff.change("SDD-yolo", on: false, all: all, file: file).get().name == "sdd-yolo")
        #expect(SkillsOff.read(file) == ["sdd-yolo"])
        if case .failure(let why) = SkillsOff.change("sdd-yolo", on: false, all: all, file: file) {
            #expect(why.description == "The skill \"sdd-yolo\" is off already.")
        } else { Issue.record("switched off twice") }
        if case .failure(let why) = SkillsOff.change("nope", on: true, all: all, file: file) {
            #expect(why.description == "No skill named \"nope\". On: Deploy. Off: sdd-yolo.")
        } else { Issue.record("an unknown name was accepted") }
        #expect(try SkillsOff.change("sdd-yolo", on: true, all: all, file: file).get().name == "sdd-yolo")
        #expect(SkillsOff.read(file).isEmpty)
    }

    @Test func anOffSkillIsHiddenFromTheAgentAtOnceAndInLaterChats() async throws {
        let dir = try tempDir("store")
        let store = SharedSkillStore(own: dir.appendingPathComponent("skills"), readOnly: nil,
                                     offFile: dir.appendingPathComponent("skills-off"))
        try await store.save(named("Deploy"))
        try await store.save(named("Review"))
        let registry = SkillRegistry()
        await registry.registerAll(try await store.loadAll())
        _ = await store.switchSkill("review", on: false, registry: registry)
        #expect(await registry.skill(named: "Review") == nil, "use_skill can't load it now")
        #expect(try await store.loadAll().map(\.name) == ["Deploy"], "a later chat doesn't list it")
        #expect(try await store.loadEverything().count == 2, "its file is kept")
        // Asked in words: the tool does the same, and back on it comes.
        let ref = AgentRef()
        let tool = SetSkillTool(store: store, ref: ref)
        #expect(tool.requiresConfirmation)
        let back = try await tool.execute(parameters: ["name": "Review", "on": true])
        #expect(!back.isError && back.result.contains("is on again"))
        #expect(try await store.loadAll().count == 2)
        #expect(try await tool.execute(parameters: ["name": "Review"]).isError)
    }
}

@Suite struct ChangePreviewTests {
    @Test func anEditShowsTheLinesItRemovesAndAddsWithALittleContext() {
        let old = "def average(numbers):\n    \"\"\"Mean.\"\"\"\n    return sum(numbers) / len(numbers)\n"
        let new = "def average(numbers):\n    \"\"\"Mean.\"\"\"\n    if not numbers:\n        return 0\n    return sum(numbers) / len(numbers)\n"
        #expect(ChangePreview.editLines(old: old, new: new) == [
            "      def average(numbers):",
            "          \"\"\"Mean.\"\"\"",
            "    +     if not numbers:",
            "    +         return 0",
            "          return sum(numbers) / len(numbers)",
        ])
        #expect(ChangePreview.editLines(old: "a\nb\nc", new: "a\nB\nc") == ["      a", "    - b", "    + B", "      c"])
        #expect(ChangePreview.editLines(old: "x\nx", new: "x") == ["      x", "    - x"])
    }

    @Test func aPatchOrANewFileIsShownLineByLineAndCutWhenLong() {
        let patch = "--- a/calc.py\n+++ b/calc.py\n@@ -1,2 +1,2 @@\n def f():\n-    return 1\n+    return 2\n"
        #expect(ChangePreview.lines(tool: "apply_patch", ["path": "calc.py", "patch": patch])
                == ["    @@ -1,2 +1,2 @@", "      def f():", "    -     return 1", "    +     return 2"])
        let long = (0..<100).map { "line \($0)\n" }.joined()
        let lines = ChangePreview.lines(tool: "write_file", ["path": "a.txt", "content": long])
        #expect(lines.count == 41 && lines[0] == "    + line 0" && lines[40] == "    … 60 more lines")
        // The model's text never reaches the terminal as an escape sequence.
        #expect(ChangePreview.lines(tool: "write_file", ["content": "ok\u{1b}[2Jgone"]) == ["    + ok\\u{1b}[2Jgone"])
        #expect(ChangePreview.lines(tool: "read_file", ["path": "a.txt"]).isEmpty)
    }

    @Test func theQuestionPaintsRemovedLinesRedAndAddedGreen() {
        let painted = ChangePreview.painted("edit_file calc.py:\n    - x = 1\n    + x = 2\n  [y]es", tool: "edit_file")
        let rows = painted.split(separator: "\n").map(String.init)
        #expect(rows[1] == Style.red.apply("    - x = 1") && rows[2] == Style.green.apply("    + x = 2"))
        #expect(rows[3] == Style.yellow.apply("  [y]es"))
        // A shell command that happens to start that way stays yellow.
        #expect(!ChangePreview.painted("run_shell\n    - x", tool: "run_shell").contains(Style.red.rawValue + "m"))
    }
}

@Suite struct MicTests {
    @Test func theLanguageSettingIsALocaleAndTheClosestSupportedOneIsPicked() {
        #expect(Mic.locale("ar_SA").identifier == "ar-SA" || Mic.locale("ar_SA").identifier == "ar_SA")
        #expect(Mic.locale("  ").identifier == Locale.current.identifier)
        let supported = ["en_GB", "en_US", "ar_SA", "fr_FR"].map(Locale.init(identifier:))
        #expect(Mic.pick(Locale(identifier: "en-GB"), from: supported)?.identifier == "en_GB")
        #expect(Mic.pick(Locale(identifier: "en"), from: supported)?.identifier == "en_US")
        #expect(Mic.pick(Locale(identifier: "ar"), from: supported)?.identifier == "ar_SA")
        #expect(Mic.pick(Locale(identifier: "ar-EG"), from: supported)?.identifier == "ar_SA")
        #expect(Mic.pick(Locale(identifier: "ar"), from: [Locale(identifier: "en_US")]) == nil)
    }

    @Test func theWordsAreCleanedAndShownLiveAndJoinedAcrossStretches() {
        #expect(Mic.clean("\u{200F}اجعل الدالة\n") == "اجعل الدالة")
        #expect(Mic.liveLine("", width: 80).contains("listening"))
        let long = String(repeating: "word ", count: 40)
        let line = Mic.liveLine(long, width: 40)
        #expect(line.count <= 40 && line.contains("…"))
        let words = Words()
        words.add("First, open it.", final: false)
        words.add("First, open it.", final: true)
        words.add(" Then", final: false)
        #expect(words.text == "First, open it. Then")
        words.add(" Then test it.", final: true)
        #expect(words.text == "First, open it. Then test it.")
    }

    @Test func overSSHTheMicIsElsewhereAndTheHelperAnswerIsRead() {
        #expect(Mic.remoteProblem(["SSH_CONNECTION": "1 2 3 4"]) != nil)
        #expect(Mic.remoteProblem([:]) == nil)
        #expect(Mic.outcome(fromHelper: Data(#"{"heard":"hello"}"#.utf8)) == .heard("hello"))
        #expect(Mic.outcome(fromHelper: Data(#"{"dropped":""}"#.utf8)) == .dropped)
        #expect(Mic.outcome(fromHelper: Data(#"{"problem":"no mic"}"#.utf8)) == .problem("no mic"))
        if case .problem = Mic.outcome(fromHelper: Data()) {} else { Issue.record("an empty answer wasn't a problem") }
    }
}

struct UndoTests {
    private func folder(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sak-undo-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func call(_ tool: String, _ path: String) -> AgentToolCall {
        AgentToolCall(id: UUID().uuidString, name: tool, parameters: ["path": AnyCodable(path)])
    }

    /// What a file tool does: kept before, written, noted after.
    private func write(_ journal: UndoJournal, _ path: String, _ text: String) throws {
        let c = call("write_file", path)
        journal.before(c)
        try text.write(to: UndoJournal.resolve(path, cwd: journal.cwd), atomically: true, encoding: .utf8)
        journal.after(c)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    @Test func undoPutsBackTheLastRequestsFilesThenTheOneBefore() throws {
        let dir = folder("steps")
        let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt")
        try "one".write(to: a, atomically: true, encoding: .utf8)
        let journal = UndoJournal(cwd: dir)

        journal.begin("first change")
        try write(journal, "a.txt", "two")
        journal.begin("second change")
        try write(journal, "a.txt", "three")
        try write(journal, "a.txt", "four")      // the same file twice: kept once
        try write(journal, "b.txt", "new")       // made by the request

        let second = try #require(journal.undo())
        #expect(second.label == "second change")
        #expect(second.restored == [a])
        #expect(second.removed == [b])
        #expect(read(a) == "two")
        #expect(!FileManager.default.fileExists(atPath: b.path))

        let first = try #require(journal.undo())
        #expect(first.label == "first change")
        #expect(read(a) == "one")
        #expect(journal.undo() == nil)
        #expect(journal.isEmpty)
    }

    @Test func aFileChangedSinceIsLeftAloneAndCommandsAreCounted() throws {
        let dir = folder("since")
        let a = dir.appendingPathComponent("a.txt")
        try "one".write(to: a, atomically: true, encoding: .utf8)
        let journal = UndoJournal(cwd: dir)
        journal.begin("change a")
        try write(journal, "a.txt", "two")
        journal.after(AgentToolCall(id: "s", name: "run_shell", parameters: ["command": AnyCodable("make")]))
        try "mine".write(to: a, atomically: true, encoding: .utf8)   // the person edits it

        let report = try #require(journal.undo())
        #expect(report.skipped == [a])
        #expect(report.restored.isEmpty)
        #expect(report.commands == 1)
        #expect(read(a) == "mine")
        let lines = UndoJournal.lines(report, cwd: dir).map(\.0)
        #expect(lines.contains("  left alone, changed since: a.txt"))
        #expect(lines.contains("  It also ran 1 command: what they changed stays."))
    }

    @Test func requestsThatChangedNothingAreSkippedAndAFailedWriteIsNotUndone() throws {
        let dir = folder("empty")
        let a = dir.appendingPathComponent("a.txt")
        try "one".write(to: a, atomically: true, encoding: .utf8)
        let journal = UndoJournal(cwd: dir)
        journal.begin("change a")
        try write(journal, "a.txt", "two")
        journal.begin("just a question")
        journal.begin("a refused edit")
        journal.before(call("edit_file", "a.txt"))   // approved, then the tool failed
        journal.after(AgentToolCall(id: "r", name: "read_file", parameters: ["path": AnyCodable("a.txt")]))

        // The failed edit's step changed nothing: /undo reports no file.
        let failed = try #require(journal.undo())
        #expect(failed.label == "a refused edit")
        #expect(failed.touchedNoFile)
        // The question left no step; the next /undo reaches the real change.
        let real = try #require(journal.undo())
        #expect(real.label == "change a")
        #expect(read(a) == "one")
    }

    @Test func theModelIsToldOnceWhatUndoPutBack() throws {
        let dir = folder("told")
        let journal = UndoJournal(cwd: dir)
        journal.begin("make notes")
        try write(journal, "notes.md", "hi")
        #expect(journal.told("next") == "next")
        _ = journal.undo()
        let told = journal.told("next")
        #expect(told.hasPrefix("(The person ran /undo on the request \"make notes\". These files it made were removed: notes.md."))
        #expect(told.hasSuffix("Read files again before changing them.)\n\nnext"))
        #expect(journal.told("again") == "again")
    }

    @Test func pathsResolveInTheProject() {
        let cwd = URL(fileURLWithPath: "/p/proj")
        #expect(UndoJournal.resolve("src/a.swift", cwd: cwd).path == "/p/proj/src/a.swift")
        #expect(UndoJournal.resolve("./src/../b.swift", cwd: cwd).path == "/p/proj/b.swift")
        #expect(UndoJournal.resolve("/etc/hosts", cwd: cwd).path == "/etc/hosts")
        #expect(UndoJournal.shown(URL(fileURLWithPath: "/p/proj/src/a.swift"), cwd: cwd) == "src/a.swift")
        #expect(UndoJournal.shown(URL(fileURLWithPath: "/p/other.swift"), cwd: cwd) == "/p/other.swift")
    }

    @Test func aNewFileInAFolderUnderPrivateIsNamedTheSameBeforeAndAfter() throws {
        // /tmp is /private/tmp; Apple's standardizedFileURL drops "/private"
        // only once the file exists (2026-12-07).
        let dir = URL(fileURLWithPath: "/private/tmp/sak-undo-private-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let journal = UndoJournal(cwd: dir)
        journal.begin("make it")
        try write(journal, "new.txt", "x")
        try "mine".write(to: dir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        // The write was noted after, so a change since is seen and kept.
        let report = try #require(journal.undo())
        #expect(UndoJournal.lines(report, cwd: dir).map(\.0).contains("  left alone, changed since: new.txt"))
    }

    @Test func onlyTwentyStepsAreKept() throws {
        let dir = folder("twenty")
        let journal = UndoJournal(cwd: dir)
        for i in 0..<25 {
            journal.begin("step \(i)")
            try write(journal, "f\(i).txt", "x")
        }
        var labels: [String] = []
        while let r = journal.undo() { labels.append(r.label) }
        #expect(labels.count == UndoJournal.maxSteps)
        #expect(labels.last == "step 5")
    }
}
