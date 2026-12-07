// /undo (from rak): the files a request wrote, as they were before it. Each
// request is a step; before write_file or edit_file first changes a file in
// that step the file is kept, and after each write what the tool left is
// noted. /undo puts back the last step's files, newest step first. A file
// changed since by someone else is left alone and named. Shell commands are
// not tracked: what they changed stays, and /undo says so.

import Foundation
import SwiftAgentKit

final class UndoJournal: @unchecked Sendable {
    /// Steps kept; older ones are dropped.
    static let maxSteps = 20
    /// A file bigger than this is not copied: its change can't be undone.
    static let largest = 8 * 1024 * 1024
    /// The tools whose writes are kept. Both take `path`.
    static let fileTools: Set<String> = ["write_file", "edit_file"]

    enum Before: Equatable {
        /// The file did not exist: undo removes it.
        case missing
        case bytes(Data)
        /// Too big to keep.
        case tooBig
    }

    struct Change {
        let path: URL
        let before: Before
        /// What the tool's last write left; nil when unknown.
        var after: Data?
    }

    struct Step {
        /// The request, shortened, for /undo's answer.
        var label = ""
        var changes: [Change] = []
        var commands = 0
        var isEmpty: Bool { changes.isEmpty && commands == 0 }
    }

    /// What one /undo did.
    struct Report: Equatable {
        var label = ""
        /// Put back as they were.
        var restored: [URL] = []
        /// Made by the request, so removed.
        var removed: [URL] = []
        /// Changed since the request wrote them: left alone.
        var skipped: [URL] = []
        /// Too big to have been kept, or could not be written.
        var failed: [Failure] = []
        /// Commands the request ran, whose changes stay.
        var commands = 0
        var touchedNoFile: Bool { restored.isEmpty && removed.isEmpty && skipped.isEmpty && failed.isEmpty }
    }

    struct Failure: Equatable {
        let path: URL
        let why: String
    }

    let cwd: URL
    private let lock = NSLock()
    private var steps: [Step] = []
    /// What /undo put back, told to the model with the next request.
    private var pendingNote: String?

    init(cwd: URL) { self.cwd = cwd }

    // MARK: - Recording

    /// A request starts: its changes are a step of their own.
    func begin(_ request: String) {
        lock.withLock {
            if steps.last?.isEmpty == true { steps.removeLast() }
            steps.append(Step(label: oneLine(request.trimmingCharacters(in: .whitespacesAndNewlines), max: 60)))
            if steps.count > Self.maxSteps { steps.removeFirst() }
        }
    }

    /// Before a call runs: a file tool's file is kept, the first time in
    /// this step.
    func before(_ call: AgentToolCall) {
        guard let path = path(of: call) else { return }
        beforeWrite(path)
    }

    /// After a call ran without an error.
    func after(_ call: AgentToolCall) {
        if call.name == "run_shell" { commandRan(); return }
        guard let path = path(of: call) else { return }
        afterWrite(path)
    }

    func beforeWrite(_ path: URL) {
        lock.withLock {
            ensureStep()
            guard !steps[steps.count - 1].changes.contains(where: { $0.path == path }) else { return }
            steps[steps.count - 1].changes.append(Change(path: path, before: Self.snapshot(path), after: nil))
        }
    }

    func afterWrite(_ path: URL) {
        let now = try? Data(contentsOf: path)
        lock.withLock {
            ensureStep()
            guard let i = steps[steps.count - 1].changes.firstIndex(where: { $0.path == path }) else { return }
            steps[steps.count - 1].changes[i].after = now
        }
    }

    /// A command ran in this step; what it changed is not tracked.
    func commandRan() {
        lock.withLock { ensureStep(); steps[steps.count - 1].commands += 1 }
    }

    var isEmpty: Bool { lock.withLock { steps.allSatisfy(\.isEmpty) } }

    private func ensureStep() {
        if steps.isEmpty { steps.append(Step()) }
    }

    private func path(of call: AgentToolCall) -> URL? {
        guard Self.fileTools.contains(call.name),
              let raw = call.parameters["path"].map({ String(describing: $0.value) }), !raw.isEmpty else { return nil }
        return Self.resolve(raw, cwd: cwd)
    }

    /// Pure — unit-tested. A tool's path, relative to the project or
    /// absolute, as one file URL (`~` expanded, `..` folded). Not
    /// `standardizedFileURL`: it drops `/private` only from paths that exist,
    /// so a new file's path changed once it was written.
    static func resolve(_ raw: String, cwd: URL) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)
        return url.standardized
    }

    private static func snapshot(_ path: URL) -> Before {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path.path) else { return .missing }
        if let size = attributes[.size] as? Int, size > largest { return .tooBig }
        return (try? Data(contentsOf: path)).map(Before.bytes) ?? .tooBig
    }

    // MARK: - Undoing

    /// Takes back the last step that changed something; nil when there is
    /// none. Tells the model with the next request.
    func undo() -> Report? {
        let step: Step? = lock.withLock {
            while steps.last?.isEmpty == true { steps.removeLast() }
            return steps.popLast()
        }
        guard let step else { return nil }
        var report = Report(label: step.label, commands: step.commands)
        let files = FileManager.default
        for change in step.changes.reversed() {
            let now = try? Data(contentsOf: change.path)
            if change.after != nil, now != change.after {
                report.skipped.append(change.path)
                continue
            }
            switch change.before {
            case .tooBig:
                report.failed.append(Failure(path: change.path, why: "too big to have been kept"))
            case .missing:
                if now == nil { continue }   // never made: nothing to take back
                do { try files.removeItem(at: change.path); report.removed.append(change.path) }
                catch { report.failed.append(Failure(path: change.path, why: error.localizedDescription)) }
            case .bytes(let data):
                if now == data { continue }   // a write that changed nothing
                do { try data.write(to: change.path); report.restored.append(change.path) }
                catch { report.failed.append(Failure(path: change.path, why: error.localizedDescription)) }
            }
        }
        let note = Self.note(report, cwd: cwd)
        lock.withLock {
            // Two /undo in a row: the model hears of both.
            pendingNote = pendingNote.map { "\($0)\n\(note)" } ?? note
        }
        return report
    }

    /// The request as the model gets it: with what /undo put back first,
    /// since the model wrote those files. Once.
    func told(_ request: String) -> String {
        guard let note = lock.withLock({ () -> String? in defer { pendingNote = nil }; return pendingNote }) else { return request }
        return "\(note)\n\n\(request)"
    }

    /// Pure — unit-tested. A path as the person reads it: relative to the
    /// project when it's inside.
    static func shown(_ path: URL, cwd: URL) -> String {
        let base = cwd.standardized.path
        let full = path.path
        return full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : full
    }

    /// Pure — unit-tested. What the model is told about an /undo.
    static func note(_ r: Report, cwd: URL) -> String {
        func list(_ paths: [URL]) -> String { paths.map { shown($0, cwd: cwd) }.joined(separator: ", ") }
        var note = "(The person ran /undo on the request \"\(r.label)\"."
        if !r.restored.isEmpty { note += " These files are back as they were before it: \(list(r.restored))." }
        if !r.removed.isEmpty { note += " These files it made were removed: \(list(r.removed))." }
        if !r.skipped.isEmpty { note += " Left as they are now: \(list(r.skipped))." }
        return note + " Read files again before changing them.)"
    }

    /// Pure — unit-tested. What /undo prints, with the style of each line.
    static func lines(_ r: Report, cwd: URL) -> [(String, Style?)] {
        func list(_ paths: [URL]) -> String { paths.map { shown($0, cwd: cwd) }.joined(separator: ", ") }
        var lines: [(String, Style?)] = [("Undid \"\(r.label)\":", nil)]
        if !r.restored.isEmpty { lines.append(("  put back: \(list(r.restored))", nil)) }
        if !r.removed.isEmpty { lines.append(("  removed (the request made them): \(list(r.removed))", nil)) }
        if !r.skipped.isEmpty { lines.append(("  left alone, changed since: \(list(r.skipped))", .yellow)) }
        for failure in r.failed { lines.append(("  not undone: \(shown(failure.path, cwd: cwd)) (\(failure.why))", .yellow)) }
        if r.touchedNoFile { lines.append(("  no files were changed by sak's file tools", .dim)) }
        if r.commands > 0 {
            let git = FileManager.default.fileExists(atPath: cwd.appendingPathComponent(".git").path)
                ? " git status shows what changed." : ""
            let s = r.commands == 1 ? "" : "s"
            lines.append(("  It also ran \(r.commands) command\(s): what they changed stays.\(git)", .dim))
        }
        return lines
    }
}
