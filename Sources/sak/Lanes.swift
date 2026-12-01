// Writing helpers' lanes (from rak, sak's Rust sibling, alpha.48). A
// `delegate` call with `writes` gets a helper that may change files, but only
// inside the paths it owns: its file tools refuse anything else, and its shell
// commands run under macOS's sandbox-exec with the project locked except those
// paths. Writing helpers running at the same time must own separate paths, so
// two of them never overwrite each other.

import Foundation
import SwiftAgentKit
import SwiftAgentKitTools

enum Lanes {
    /// Pure — unit-tested. The paths from a call's `writes`: trimmed, no
    /// trailing slash, never the whole project ("." or empty).
    static func paths(_ value: Any?) -> [String] {
        let raw: [String] = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
        var out: [String] = []
        for item in raw {
            var p = item.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.count > 1, p.hasSuffix("/") { p.removeLast() }
            if p.hasPrefix("./") { p.removeFirst(2) }
            guard !p.isEmpty, p != ".", p != "./", !out.contains(p) else { continue }
            out.append(p)
        }
        return out
    }

    /// A lane as an absolute path, resolved the way the file tools resolve it.
    static func resolve(_ path: String, in cwd: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// The path as the kernel sees it, for the sandbox profile. Foundation's
    /// resolvingSymlinksInPath turns /private/var into /var, but the sandbox
    /// matches /private/var, so a lock on the /var spelling locked nothing
    /// (seen in a test under the temporary folder). A path that doesn't exist
    /// yet keeps its new part after its existing folder's real path.
    static func real(_ url: URL) -> URL {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.path != "/" {
            if let resolved = realpath(existing.path, nil) {
                defer { free(resolved) }
                var out = URL(fileURLWithPath: String(cString: resolved))
                for part in rest.reversed() { out.appendPathComponent(part) }
                return out
            }
            rest.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        return url.standardizedFileURL
    }

    /// Pure — unit-tested. Whether two lanes may be one folder: one inside
    /// the other, ignoring case (as macOS disks usually do).
    static func overlap(_ a: URL, _ b: URL) -> Bool {
        let x = a.path.lowercased(), y = b.path.lowercased()
        return x == y || x.hasPrefix(y.hasSuffix("/") ? y : y + "/") || y.hasPrefix(x.hasSuffix("/") ? x : x + "/")
    }

    /// Pure — unit-tested. Why the lanes can't be used: outside the project,
    /// or the whole project. Nil when they're fine.
    static func problem(_ lanes: [URL], project: URL) -> String? {
        let root = project.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        for lane in lanes {
            let path = lane.path.lowercased()
            if path == root {
                return "`writes` must name folders or files inside the project, not the whole project. Do whole-project work yourself."
            }
            if !path.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                return "`writes` path \(lane.path) is outside the project folder \(project.path)."
            }
        }
        return nil
    }
}

/// The lanes of the writing helpers running now. A new writer whose paths
/// overlap a running one's is refused rather than let them overwrite each other.
final class ActiveLanes: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [Int: [URL]] = [:]
    private var next = 0
    /// Most writing helpers at once.
    static let maxWriters = 4

    /// A ticket for these lanes, or why not.
    func claim(_ lanes: [URL]) -> Result<Int, LaneRefusal> {
        lock.withLock {
            if held.count >= Self.maxWriters { return .failure(LaneRefusal(message: "\(Self.maxWriters) writing helpers are already running; wait for one to finish.")) }
            for (_, other) in held {
                for a in lanes {
                    for b in other where Lanes.overlap(a, b) {
                        return .failure(LaneRefusal(message: "Writing helpers running at the same time must own separate paths, but \(a.lastPathComponent) "
                            + "overlaps \(b.lastPathComponent), which another helper owns. Give each helper its own folder or files, or do the "
                            + "overlapping work in one helper."))
                    }
                }
            }
            next += 1
            held[next] = lanes
            return .success(next)
        }
    }

    func release(_ ticket: Int) { _ = lock.withLock { held.removeValue(forKey: ticket) } }
}

struct LaneRefusal: Error { let message: String }

enum Sandbox {
    static let executable = "/usr/bin/sandbox-exec"

    /// Pure — unit-tested. A profile that allows everything except writes
    /// inside `locked`, then allows writes in `open` again (later rules win),
    /// and in the build caches tools keep beside the code.
    static func profile(locked: [URL], open: [URL]) -> String {
        func quoted(_ url: URL) -> String {
            "(subpath \"" + url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\")"
        }
        var out = "(version 1)\n(allow default)\n(deny file-write* \(locked.map(quoted).joined(separator: " ")))\n"
        if !open.isEmpty { out += "(allow file-write* \(open.map(quoted).joined(separator: " ")))\n" }
        // Build and test caches (swift's .build, Python's __pycache__ …): a
        // test run writes them wherever the code is.
        out += "(allow file-write* (regex #\"/(\\.build|__pycache__|\\.pytest_cache|\\.mypy_cache|\\.ruff_cache)(/|$)\"))\n"
        return out
    }

    /// Pure — unit-tested. `command` run by zsh under the profile, as one
    /// line for run_shell (which runs it with zsh itself).
    static func wrap(_ command: String, profile: String) -> String {
        "\(executable) -p \(quote(profile)) /bin/zsh -c \(quote(command))"
    }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Whether sandbox-exec can apply a profile here; inside another sandbox
    /// (some CI) macOS refuses a second one and every command would fail.
    static let works: Bool = {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-p", profile(locked: [FileManager.default.temporaryDirectory], open: []), "/usr/bin/true"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }()
}

/// run_shell for a writing helper: the same tool, each command under the
/// sandbox, so a write in the project outside the helper's paths fails with
/// "Operation not permitted".
struct LaneShellTool: AgentTool {
    let inner: ShellTool
    let profile: String
    /// False in check-only mode: commands run to completion, no servers.
    var allowBackground = true
    var name: String { inner.name }
    var description: String {
        inner.description + " Commands run in a sandbox: they can write only inside your assigned paths (and build caches)."
    }
    var parameters: ToolParameters { inner.parameters }
    var requiresConfirmation: Bool { inner.requiresConfirmation }
    var inputExamples: [String] { inner.inputExamples }

    func execute(parameters: [String: Any]) async throws -> AgentToolResult {
        guard let command = parameters["command"] as? String else { return try await inner.execute(parameters: parameters) }
        var wrapped = parameters
        if !allowBackground {
            if parameters["background"] as? Bool == true {
                return .error(toolCallId: "", toolName: name, message: "Check-only mode runs commands to completion; background servers are not available.")
            }
            wrapped["background"] = false
        }
        wrapped["command"] = Sandbox.wrap(command, profile: profile)
        return try await inner.execute(parameters: wrapped)
    }
}
