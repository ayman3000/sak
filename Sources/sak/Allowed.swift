// What the person allowed without asking, kept with the chat (from rak,
// sak's Rust sibling, alpha.43). `a` allows one tool, `s` one MCP server's
// tools, `A` everything. They're saved beside the chat, so `sak -c` and
// /resume don't ask for the same things again, for SAK_ALLOW_HOURS (24 by
// default) counted from the first one given. A continued chat says so in one
// line; after that time it asks again. A new chat always starts by asking.
//
// SwiftAgentKit's session store owns the chat file, so this is a file of its
// own: ~/.config/sak/allowed/<chat name>.json.

import Foundation

struct Granted: Equatable {
    var everything = false
    var tools: Set<String> = []
    var servers: Set<String> = []
    /// When the first of these was given (seconds since 1970).
    var since = 0

    static let defaultHours = 24

    var holdsAnything: Bool { everything || !tools.isEmpty || !servers.isEmpty }

    // MARK: - Pure (unit-tested)

    /// SAK_ALLOW_HOURS as hours: 0 means a continued chat always asks again;
    /// empty or not a number: the default.
    static func hours(_ setting: String?) -> Int {
        setting.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 >= 0 ? $0 : nil } ?? defaultHours
    }

    /// Hours left before a continued chat asks again; nil when the time is up
    /// or `limit` is 0.
    func hoursLeft(now: Int, limit: Int) -> Int? {
        let end = since + limit * 3600
        guard limit > 0, now < end else { return nil }
        return (end - now + 3599) / 3600
    }

    /// What a continued chat does with the approvals it was saved with:
    /// keeps them and says so, or drops them and says why. No line when
    /// there were none.
    func onContinue(now: Int, limit: Int) -> (kept: Granted, line: String?) {
        guard holdsAnything else { return (Granted(), nil) }
        func plural(_ n: Int) -> String { "\(n) hour\(n == 1 ? "" : "s")" }
        if let left = hoursLeft(now: now, limit: limit) {
            return (self, notice.map { "\($0) This lasts \(plural(left)) more." })
        }
        return (Granted(), limit == 0
            ? "What you allowed in this chat is not kept when it is continued (SAK_ALLOW_HOURS=0): sak asks again."
            : "What you allowed in this chat was given more than \(plural(limit)) ago: sak asks again.")
    }

    /// One line said when a chat is continued with approvals still in force,
    /// so nothing runs unasked as a surprise.
    var notice: String? {
        let how = "/yes off turns asking back on."
        if everything { return "You allowed everything in this chat (A): edits and commands run without asking. \(how)" }
        let allowed = tools.sorted() + servers.sorted().map { "all of \($0)'s tools" }
        return allowed.isEmpty ? nil : "Still allowed without asking in this chat: \(allowed.joined(separator: ", ")). \(how)"
    }

    var json: [String: Any] {
        ["everything": everything, "tools": tools.sorted(), "servers": servers.sorted(), "since": since]
    }

    /// From a saved file; anything missing or odd is "not allowed".
    init(json: [String: Any]) {
        everything = json["everything"] as? Bool ?? false
        tools = Set(json["tools"] as? [String] ?? [])
        servers = Set(json["servers"] as? [String] ?? [])
        since = json["since"] as? Int ?? 0
    }

    init(everything: Bool = false, tools: Set<String> = [], servers: Set<String> = [], since: Int = 0) {
        (self.everything, self.tools, self.servers, self.since) = (everything, tools, servers, since)
    }
}

enum AllowedStore {
    static var directory: URL { Settings.configDirectory.appendingPathComponent("allowed", isDirectory: true) }

    static func file(_ name: String) -> URL {
        directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    /// Kept with the chat; nothing allowed, nothing kept.
    static func save(_ granted: Granted, name: String) {
        let url = file(name)
        guard granted.holdsAnything else { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: granted.json, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
            // Only you: it says what runs without asking.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func load(name: String) -> Granted {
        guard let data = try? Data(contentsOf: file(name)),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return Granted() }
        return Granted(json: json)
    }
}
