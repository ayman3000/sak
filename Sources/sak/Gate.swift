// The project's gate (from rak, sak's Rust sibling, which took it from
// Naseem): a `## Gate` section in naseem/rules.md with a fenced command. A
// request that edited files isn't done until every part of that command has
// run after the last edit; if the model says it's done before then, sak sends
// it back (twice at most) to run it and report the real output. Naseem added
// it after "all green" was claimed while the linter never ran.
//
//   ## Gate
//   ```
//   swift build
//   swift test
//   ```

import Foundation

final class Gate: @unchecked Sendable {
    let command: String
    let parts: [String]
    private let lock = NSLock()
    private var ran: [Bool]
    private var edited = false
    private var asks = 0

    /// Most times one request is sent back to run the gate.
    static let maxAsks = 2

    init?(rules: String) {
        guard let parts = Self.parts(rules), !parts.isEmpty else { return nil }
        self.parts = parts
        self.command = parts.joined(separator: " && ")
        self.ran = Array(repeating: false, count: parts.count)
    }

    /// The project's gate, when its naseem/rules.md has one.
    static func load(projectDirectory: URL) -> Gate? {
        guard let dir = ProjectContext.notesFolder(in: projectDirectory),
              let text = try? String(contentsOf: dir.appendingPathComponent("rules.md"), encoding: .utf8) else { return nil }
        return Gate(rules: text)
    }

    func beginRequest() { lock.withLock { edited = false; asks = 0; ran = ran.map { _ in false } } }

    func noteEdit() { lock.withLock { edited = true; ran = ran.map { _ in false } } }

    func noteShell(_ command: String) {
        let typed = Self.squeeze(command)
        lock.withLock {
            for (i, part) in parts.enumerated() where typed.contains(Self.squeeze(part)) { ran[i] = true }
        }
    }

    /// The parts not run since the last edit; empty when nothing was edited.
    var missing: [String] {
        lock.withLock { edited ? zip(parts, ran).filter { !$0.1 }.map(\.0) : [] }
    }

    /// What the model is sent when it stopped with the gate due — nil when
    /// it isn't, or after `maxAsks` this request.
    func takeNote() -> String? {
        let missing = self.missing
        return lock.withLock {
            guard !missing.isEmpty, asks < Self.maxAsks else { return nil }
            asks += 1
            return "[sak] This project's rules (## Gate) say to run `\(command)` before handing over, and "
                + missing.map { "`\($0)`" }.joined(separator: ", ")
                + " hasn't run since your last edit. Run it now and report its real output — pass or fail."
        }
    }

    // MARK: - Pure (unit-tested)

    /// The commands in the first fenced block under `## Gate`, split at && and ;.
    static func parts(_ rules: String) -> [String]? {
        let lines = rules.components(separatedBy: .newlines)
        guard let heading = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "## gate" }) else {
            return nil
        }
        var body: [String] = []
        var inFence = false
        for line in lines[(heading + 1)...] {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !inFence, t.hasPrefix("## ") { break }
            if t.hasPrefix("```") {
                if inFence { break }
                inFence = true
                continue
            }
            if inFence, !t.isEmpty, !t.hasPrefix("#") { body.append(t) }
        }
        return body.joined(separator: " && ")
            .components(separatedBy: "&&").flatMap { $0.components(separatedBy: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func squeeze(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
