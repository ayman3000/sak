// Folder trust (from rak, sak's Rust sibling, which took it from maki): what
// a project folder brings of its own is used only once the person has said
// they trust that folder. A cloned repository can ship
//
//   • ./.sak/mcp.json — MCP servers are programs sak starts, at launch;
//   • ./.env with sak's own settings — SAK_AUTO=1 turns on auto mode (edits
//     and shell commands without asking), OLLAMA_HOST sends the requests
//     elsewhere, SAK_PROVIDER / SAK_MODEL / a key pick what runs.
//
// Opening a repository must not run or follow any of that unasked. Asked
// once per folder, in a terminal; "yes" is remembered in
// ~/.config/sak/trusted (one folder per line). Without a terminal (a
// script, CI, an unattended -y run) a folder is trusted only if it already
// was, or with --trust for that run. The rest of a project's .env (an app's
// DATABASE_URL, say) is nothing sak reads, so it asks nothing. The naseem/
// notes are read as before: they are instructions, like a README, and start
// nothing.

import Foundation

enum Trust {
    /// Pure — unit-tested. A .env name sak reads: its own settings, a
    /// provider's key, the web search key, where Ollama is.
    static func isSakSetting(_ name: String) -> Bool {
        name.hasPrefix("SAK_") || name.hasSuffix("_API_KEY") || name == "OLLAMA_HOST" || name == "HF_TOKEN"
    }

    /// What a project folder brings of its own, one line each, for the
    /// question. Empty: nothing to trust.
    static func projectSettings(_ project: URL) -> [String] {
        var out: [String] = []
        let mcp = project.appendingPathComponent(".sak/mcp.json")
        if let data = try? Data(contentsOf: mcp) {
            let names = ((try? MCPServers.parse(data)) ?? []).map(\.name)
            out.append(names.isEmpty
                ? ".sak/mcp.json (MCP servers, which are programs sak starts)"
                : ".sak/mcp.json: MCP servers \(names.joined(separator: ", ")) (programs sak starts)")
        }
        if let text = try? String(contentsOf: project.appendingPathComponent(".env"), encoding: .utf8) {
            let names = Settings.parse(text).keys.filter(isSakSetting).sorted()
            if !names.isEmpty {
                out.append(".env: \(names.joined(separator: ", ")) (how sak runs, where it sends requests, and with which key)")
            }
        }
        return out
    }

    static var store: URL { Settings.configDirectory.appendingPathComponent("trusted") }

    static func canonical(_ project: URL) -> String {
        project.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Pure — unit-tested. Whether `folder` is a whole line of the list.
    static func listed(_ list: String, _ folder: String) -> Bool {
        list.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == folder }
    }

    static func isTrusted(_ project: URL, store: URL = store) -> Bool {
        guard let list = try? String(contentsOf: store, encoding: .utf8) else { return false }
        return listed(list, canonical(project))
    }

    static func remember(_ project: URL, store: URL = store) {
        let folder = canonical(project)
        let list = (try? String(contentsOf: store, encoding: .utf8)) ?? ""
        guard !listed(list, folder) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        let joined = list.isEmpty || list.hasSuffix("\n") ? list : list + "\n"
        try? (joined + folder + "\n").write(to: store, atomically: true, encoding: .utf8)
    }

    /// Whether to use what the project folder brings, and a note to show when
    /// it is left out. Asks on the terminal when the folder is new.
    static func decide(_ project: URL, forced: Bool, canAsk: Bool, store: URL = store,
                       ask: (String) -> String? = { question in
                           FileHandle.standardError.write(Data((Console.stderrColor ? Style.yellow.apply(question) : question).utf8))
                           return Swift.readLine()
                       }) -> (trusted: Bool, note: String?) {
        let brings = projectSettings(project)
        if brings.isEmpty || forced || isTrusted(project, store: store) { return (true, nil) }
        if canAsk {
            let question = "This folder has sak settings of its own:\n"
                + brings.map { "  \($0)\n" }.joined()
                + "Trust this folder and use them? [y/N] › "
            let typed = (ask(question) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            if typed == "y" || typed == "yes" {
                remember(project, store: store)
                return (true, nil)
            }
        }
        let what = brings.map { String($0.prefix { $0 != ":" && $0 != " " }) }.joined(separator: ", ")
        return (false, "Not using this folder's own sak settings (\(what)): it is not trusted. "
                + "Start sak here in a terminal to be asked, or pass --trust.")
    }
}
