// What an edit changes, shown before you approve it (from rak, sak's Rust
// sibling, alpha.51): the lines removed (red, -) and added (green, +), with
// two unchanged lines around them, cut at 40 lines. Before, the question
// showed the call on one line, cut at 160 characters: an edit could only be
// judged by its start.

import Foundation
import SwiftAgentKit

enum ChangePreview {
    /// Most lines of a change shown before its approval; the rest are counted.
    static let maxLines = 40
    /// Unchanged lines shown around an edit, on each side.
    static let context = 2
    static let tools: Set<String> = ["edit_file", "write_file", "apply_patch"]

    // MARK: - Pure (unit-tested)

    /// The lines an edit removes and adds, as `    - old` and `    + new`,
    /// with up to two unchanged lines around them: the lines both texts
    /// share at the start and the end are not shown as changed.
    static func editLines(old: String, new: String) -> [String] {
        func lines(_ text: String) -> [Substring] {
            var text = Substring(text)
            while text.hasSuffix("\n") { text = text.dropLast() }
            return text.split(separator: "\n", omittingEmptySubsequences: false)
        }
        let old = lines(old), new = lines(new)
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old[start...].reversed(), new[start...].reversed()).prefix { $0 == $1 }.count
        var shown: [String] = old[max(0, start - context)..<start].map { "      \($0)" }
        shown += old[start..<(old.count - end)].map { "    - \($0)" }
        shown += new[start..<(new.count - end)].map { "    + \($0)" }
        shown += old[(old.count - end)...].prefix(context).map { "      \($0)" }
        return shown
    }

    /// What a file-changing tool will change, line by line, cut at
    /// `maxLines`. Empty for any other tool.
    static func lines(tool: String, _ parameters: [String: Any]) -> [String] {
        func text(_ key: String) -> String { parameters[key] as? String ?? "" }
        var lines: [String]
        switch tool {
        case "edit_file":
            lines = editLines(old: text("old_text"), new: text("new_text"))
        case "write_file":
            var content = Substring(text("content"))
            while content.hasSuffix("\n") { content = content.dropLast() }
            lines = content.split(separator: "\n", omittingEmptySubsequences: false).map { "    + \($0)" }
        case "apply_patch":
            lines = text("patch").split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix("--- ") && !$0.hasPrefix("+++ ") && !$0.isEmpty }
                .map { line in
                    if line.hasPrefix("+") || line.hasPrefix("-") { return "    \(line.prefix(1)) \(line.dropFirst())" }
                    if line.hasPrefix("@@") { return "    \(line)" }
                    return "      \(line.hasPrefix(" ") ? line.dropFirst() : line)"
                }
        default:
            return []
        }
        // The text is the model's: a control character (an escape sequence
        // that could redraw the screen) is shown, never sent to the terminal.
        lines = lines.map(escaped)
        if lines.count > maxLines {
            let more = lines.count - maxLines
            lines = Array(lines.prefix(maxLines)) + ["    … \(more) more line\(more == 1 ? "" : "s")"]
        }
        return lines
    }

    static func escaped(_ line: String) -> String {
        guard line.unicodeScalars.contains(where: isControl) else { return line }
        return line.unicodeScalars.map { isControl($0) ? "\\u{\(String($0.value, radix: 16))}" : String($0) }.joined()
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar != "\t" && scalar.properties.generalCategory == .control
    }

    /// The approval question's text for a call: a file change as its short
    /// line and then what it changes; any other call as before.
    static func question(_ call: AgentToolCall) -> String {
        let lines = lines(tool: call.name, call.parameters.mapValues(\.value))
        return lines.isEmpty ? describe(call) : "\(describe(call, compact: true)):\n" + lines.joined(separator: "\n")
    }

    /// The question in colour: a change's removed lines red, added lines
    /// green, the rest yellow.
    static func painted(_ question: String, tool: String) -> String {
        let edits = tools.contains(tool)
        return question.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let style: Style = edits && line.hasPrefix("    - ") ? .red : edits && line.hasPrefix("    + ") ? .green : .yellow
            return line.isEmpty ? "" : style.apply(String(line))
        }.joined(separator: "\n")
    }
}
