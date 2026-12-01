// todo — the agent's task list for work with several steps (from rak, sak's
// Rust sibling). The model keeps the plan here instead of in its head, the
// person sees it update, and when the model says it is done with steps still
// open, sak sends it back once to finish them or say why not (`openNote`,
// used by Session.run).
//
// SwiftAgentKit's schema can describe an array of strings but not of
// objects, so a step is a line with a status mark: "[x] Read the code",
// "[>] Fix the bug", "[ ] Run the tests". rak's {text, status} objects are
// taken too, since models send what they know.

import Foundation
import SwiftAgentKit

struct TodoStep: Equatable, Sendable {
    enum Status: String, Sendable { case pending, inProgress = "in_progress", done }
    var text: String
    var status: Status
}

/// The list, shared by the tool and the session's finish check.
final class TodoList: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [TodoStep] = []
    /// Updated during the current request.
    private var touched = false

    var steps: [TodoStep] { lock.withLock { _steps } }

    func set(_ steps: [TodoStep]) { lock.withLock { _steps = steps; touched = true } }

    /// A new request starts: the finish check only looks at a list it updates.
    func beginRequest() { lock.withLock { touched = false } }

    /// What to tell a model that finished with steps open, once per request;
    /// nil when there is nothing to say.
    func openNote() -> String? {
        lock.withLock {
            guard touched else { return nil }
            touched = false   // once
            let open = _steps.filter { $0.status != .done }.map { "- \($0.text)" }
            guard !open.isEmpty else { return nil }
            return "[task list] These steps are not marked done:\n\(open.joined(separator: "\n"))\n"
                + "Finish them now, or mark them done in `todo` if they are, or say plainly which you are leaving "
                + "and why. Then give your final summary."
        }
    }

    /// Pure — unit-tested. The list as the model and the person see it.
    static func render(_ steps: [TodoStep]) -> String {
        let done = steps.filter { $0.status == .done }.count
        let lines = steps.map { step in
            let mark = switch step.status { case .done: "[x]"; case .inProgress: "[>]"; case .pending: "[ ]" }
            return "\(mark) \(step.text)"
        }
        return "Task list (\(done)/\(steps.count) done):\n" + lines.joined(separator: "\n")
    }

    /// Pure — unit-tested. One step as the model sent it: a marked line, or an
    /// object with the text under one of the names models use.
    static func parse(_ item: Any) -> TodoStep? {
        if let object = item as? [String: Any] {
            let text = ["text", "name", "step", "content", "title", "description"]
                .lazy.compactMap { object[$0] as? String }.first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !text.isEmpty else { return nil }
            return TodoStep(text: text, status: status(object["status"] as? String ?? "pending"))
        }
        guard let line = (item as? String)?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }
        let marks: [(String, TodoStep.Status)] = [
            ("[x]", .done), ("[X]", .done), ("[✓]", .done), ("[>]", .inProgress), ("[~]", .inProgress),
            ("[-]", .inProgress), ("[ ]", .pending), ("[]", .pending),
        ]
        for (mark, status) in marks where line.hasPrefix(mark) {
            let text = line.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : TodoStep(text: text, status: status)
        }
        // "done: Fix the bug", or no mark at all (pending).
        if let colon = line.firstIndex(of: ":") {
            let word = line[..<colon].lowercased()
            if ["done", "completed", "in_progress", "doing", "active", "pending", "todo"].contains(word) {
                let text = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : TodoStep(text: text, status: status(word))
            }
        }
        return TodoStep(text: line, status: .pending)
    }

    private static func status(_ word: String) -> TodoStep.Status {
        switch word.lowercased() {
        case "done", "completed", "complete": .done
        case "in_progress", "in progress", "doing", "active": .inProgress
        default: .pending
        }
    }
}

struct TodoTool: AgentTool {
    let list: TodoList

    let name = "todo"
    let description = """
    Your plan, for work with three or more steps: 3-7 steps, each naming something the request asks for that \
    can be checked ("output sorted newest first", not "write the code"). Send the whole list each time: at the \
    start, and when steps start or finish, in the same reply as your other tool calls, not on its own. \
    Mark each step: "[ ] pending", "[>] in progress", "[x] done". One step in progress at a time. \
    Skip it for small tasks.
    """
    let parameters = ToolParameters(
        properties: [
            "steps": ToolParameterProperty(
                type: "array",
                description: #"The whole list, in order, each step a line with its mark, e.g. ["[x] Read the parser", "[>] Fix the 24-hour format", "[ ] Run the tests"]."#,
                itemsType: "string"),
        ],
        required: ["steps"]
    )

    var inputExamples: [String] { [
        #"{"steps": ["[>] Find why the date test fails", "[ ] Fix the format string", "[ ] swift test passes"]}"#,
    ] }

    // Touches nothing outside sak: it runs alongside other calls and never asks.
    var isReadOnly: Bool { true }

    func execute(parameters: [String: Any]) async throws -> AgentToolResult {
        guard let items = parameters["steps"] as? [Any] else {
            return .error(toolCallId: "", toolName: name,
                          message: #"todo requires `steps`: the whole list, each a line like "[ ] Run the tests"."#)
        }
        let steps = items.compactMap(TodoList.parse)
        guard !steps.isEmpty else {
            return .error(toolCallId: "", toolName: name, message: #"The list is empty: send each step as a line like "[ ] Run the tests"."#)
        }
        list.set(steps)
        return .success(toolCallId: "", toolName: name, result: TodoList.render(steps))
    }
}
