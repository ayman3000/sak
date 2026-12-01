// code_map — the project at a glance (from rak, sak's Rust sibling): every
// source file with the functions, types and classes it defines and their
// lines. On a large codebase the model finds where things are in one call
// instead of a dozen searches and reads, and reads only the lines it needs.
//
// Definitions are found line by line, by the words that start them in each
// language (`func`, `def`, `class`, `fn`…), at the top level and one level
// in. No parser: it can miss a definition written oddly, never invent one.

import Foundation
import SwiftAgentKit
import SwiftAgentKitTools

enum CodeMap {
    /// The map stops growing here; a folder narrows it.
    static let maxChars = 14_000
    static let maxFiles = 5_000
    static let maxFileBytes = 1_000_000
    /// Per file, after which "…" says there are more.
    static let maxDefs = 40
    /// Dependency, build and environment folders.
    static let skipped: Set<String> = [
        "node_modules", "target", "__pycache__", "build", "dist", "DerivedData", "venv", "Pods", "Carthage",
    ]

    /// Words that start a definition, per file extension.
    static func keywords(_ ext: String) -> [String] {
        switch ext {
        case "swift": ["func", "class", "struct", "enum", "protocol", "extension", "actor"]
        case "rs": ["fn", "struct", "enum", "trait", "impl", "mod", "type", "macro_rules!"]
        case "py": ["def", "class"]
        case "js", "jsx", "ts", "tsx", "mjs", "cjs": ["function", "class", "interface", "type", "enum"]
        case "go": ["func", "type"]
        case "kt", "kts": ["fun", "class", "interface", "object", "enum class", "data class"]
        case "java", "cs": ["class", "interface", "enum", "record"]
        case "dart": ["class", "enum", "mixin", "extension"]
        case "rb": ["def", "class", "module"]
        case "php": ["function", "class", "interface", "trait"]
        default: []
        }
    }

    /// Words that may come before the defining word.
    static let modifiers = [
        "pub(crate)", "pub(super)", "pub", "export", "default", "async", "public", "private", "protected",
        "internal", "static", "final", "open", "override", "fileprivate", "abstract", "unsafe", "sealed",
        "declare", "@MainActor", "nonisolated", "indirect", "package", "mutating", "convenience", "required",
    ]

    static let jsExtensions: Set<String> = ["js", "jsx", "ts", "tsx", "mjs", "cjs"]

    /// Pure — unit-tested. The definitions in a file's text: (what, line).
    static func outline(ext: String, text: String) -> [(String, Int)] {
        let words = keywords(ext)
        guard !words.isEmpty else { return [] }
        var out: [(String, Int)] = []
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            let indent = line.count - trimmed.count
            if indent > 4 || (line.contains("\t") && indent > 1) { continue }
            var rest = String(trimmed).trimmingCharacters(in: .whitespaces)
            // const NAME = (…) => / function expressions count as functions in JS.
            if jsExtensions.contains(ext), indent == 0 {
                var bare = rest
                if bare.hasPrefix("export ") { bare.removeFirst(7) }
                for decl in ["const ", "let "] where bare.hasPrefix(decl) {
                    let body = bare.dropFirst(decl.count)
                    if let eq = body.firstIndex(of: "=") {
                        var value = body[body.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                        if value.hasPrefix("async ") { value.removeFirst(6) }
                        if (value.hasPrefix("(") && value.contains("=>")) || value.hasPrefix("function") {
                            let name = body[..<eq].trimmingCharacters(in: .whitespaces)
                                .prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
                            if !name.isEmpty { out.append(("function \(name)", n + 1)) }
                        }
                    }
                }
                if out.last?.1 == n + 1 { continue }
            }
            // Attributes and modifiers before the defining word.
            var stripped = true
            while stripped {
                stripped = false
                for m in modifiers where rest.hasPrefix(m + " ") {
                    rest = String(rest.dropFirst(m.count + 1)).trimmingCharacters(in: .whitespaces)
                    stripped = true
                }
            }
            guard let word = words.first(where: { rest.hasPrefix($0 + " ") }) else { continue }
            var after = rest.dropFirst(word.count + 1).trimmingCharacters(in: .whitespaces)
            // Go methods: `func (s *Server) Start()` → Start.
            if word == "func", after.hasPrefix("("), let close = after.firstIndex(of: ")") {
                after = after[after.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            let name: String
            if word == "impl" || word == "extension" {
                // `extension Foo: Bar {` → "Foo"; `impl Tool for Todo {` → "Tool for Todo"
                let head = after.split(whereSeparator: { $0 == "{" || $0 == ":" }).first.map(String.init) ?? ""
                name = head.split(separator: " ").joined(separator: " ")
                    .components(separatedBy: " where ").first ?? ""
            } else {
                name = String(after.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "!" })
            }
            if !name.isEmpty { out.append(("\(word) \(name)", n + 1)) }
        }
        return out
    }

    /// Folders mapped first: where a project's own code usually lives.
    static let sourceFirst: Set<String> = ["src", "lib", "app", "sources", "pkg", "cmd", "internal", "crates", "packages"]
    /// Folders mapped last: benchmarks, examples, tests, fixtures, docs.
    static let last: Set<String> = [
        "bench", "benches", "benchmark", "benchmarks", "example", "examples", "sample", "samples", "test", "tests",
        "spec", "specs", "fixtures", "testdata", "docs", "doc", "vendor", "third_party", "e2e",
    ]

    /// Pure — unit-tested. 0 for source folders, 2 for those mapped last, 1 otherwise.
    static func rank(_ folder: String) -> Int {
        let f = folder.lowercased()
        return sourceFirst.contains(f) ? 0 : last.contains(f) ? 2 : 1
    }

    /// The files to map, in the order they are mapped: each folder's own
    /// files, then its subfolders, source folders first and tests last.
    /// Dependency, build and hidden folders are left out. At most maxFiles + 1.
    static func filesInOrder(_ root: URL) -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        var pending = [root]
        while let dir = pending.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            var subdirs: [(Int, URL)] = []
            for name in names.sorted() where !name.hasPrefix(".") {
                let url = dir.appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    // Xcode bundles (.xcodeproj, .xcassets…) are folders, not source.
                    if !skipped.contains(name), !name.hasSuffix(".xcodeproj"), !name.hasSuffix(".xcassets"),
                       !name.hasSuffix(".xcworkspace") {
                        subdirs.append((rank(name), url))
                    }
                } else if values.isRegularFile == true {
                    files.append(url)
                    if files.count > maxFiles { return files }
                }
            }
            // A stack: the first subfolder is mapped next.
            let ordered = subdirs.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
            pending.append(contentsOf: ordered.reversed())
        }
        return files
    }

    static func relative(_ url: URL, to root: URL) -> String {
        let r = root.standardizedFileURL.path, p = url.standardizedFileURL.path
        return p.hasPrefix(r + "/") ? String(p.dropFirst(r.count + 1)) : p
    }

    /// Pure — unit-tested. The folders of files left off the map, with how
    /// many files each holds, nearest the top two levels.
    static func unmappedFolders(_ root: URL, _ left: [URL]) -> [(String, Int)] {
        var folders: [(String, Int)] = []
        for url in left {
            let parts = relative(url, to: root).split(separator: "/").dropLast().prefix(2)
            let folder = parts.isEmpty ? "." : parts.joined(separator: "/")
            if let i = folders.firstIndex(where: { $0.0 == folder }) { folders[i].1 += 1 } else { folders.append((folder, 1)) }
        }
        return folders
    }

    /// Pure but for reading the folder — unit-tested.
    static func map(_ root: URL, maxChars: Int = maxChars) -> String {
        var files = filesInOrder(root)
        let tooMany = files.count > maxFiles
        if tooMany { files = Array(files.prefix(maxFiles)) }
        var out = ""
        var other: [String] = []
        var stoppedAt: Int?
        for (i, url) in files.enumerated() {
            if out.utf8.count > maxChars { stoppedAt = i; break }
            let shown = relative(url, to: root)
            let ext = url.pathExtension.lowercased()
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            var defs: [(String, Int)] = []
            if size <= maxFileBytes, !keywords(ext).isEmpty,
               let data = try? Data(contentsOf: url) {
                defs = outline(ext: ext, text: String(decoding: data, as: UTF8.self))
            }
            if defs.isEmpty { other.append(shown); continue }
            var listed = defs.prefix(maxDefs).map { "\($0.0) \($0.1)" }
            if defs.count > maxDefs { listed.append("… \(defs.count - maxDefs) more") }
            out += "\(shown): \(listed.joined(separator: ", "))\n"
        }
        if !other.isEmpty {
            var list = other.joined(separator: ", ")
            if list.count > 3_000 { list = "\(list.prefix(3_000))… (\(other.count) files)" }
            out += "Other files: \(list)\n"
        }
        if out.isEmpty { return "No files here (dependency, build and hidden folders are skipped)." }
        if let i = stoppedAt {
            // Say exactly what is missing, so it is mapped rather than guessed.
            let folders = unmappedFolders(root, Array(files[i...]))
            var named = folders.prefix(20).map { "\($0.0): \($0.1)" }
            if folders.count > 20 { named.append("and \(folders.count - 20) more folders") }
            out += "[The map stops here: it is long enough. FILES NOT MAPPED, by folder: \(named.joined(separator: ", ")). "
                + "They are not shown above; map a folder with code_map path=FOLDER before saying what is in it.]\n"
        }
        if tooMany { out += "[Over \(maxFiles) files: the rest were not looked at. Map a folder with `path`.]\n" }
        return out
    }
}

struct CodeMapTool: AgentTool {
    let policy: FileToolPolicy

    let name = "code_map"
    let description = """
    Map a codebase: every source file with the functions, types and classes it defines, and their line numbers. \
    Use it first in an unfamiliar or large project, then read only the lines you need.
    """
    let parameters = ToolParameters(
        properties: ["path": ToolParameterProperty(type: "string", description: "Folder to map (default: the project).")],
        required: []
    )

    var isReadOnly: Bool { true }

    func execute(parameters: [String: Any]) async throws -> AgentToolResult {
        let raw = (parameters["path"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "."
        let path = policy.resolve(raw)
        if let reason = policy.blockReason(for: path) {
            return .error(toolCallId: "", toolName: name, message: "Refusing to map \(raw): \(reason).")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .error(toolCallId: "", toolName: name, message: "\(raw) is not a folder.")
        }
        let root = URL(fileURLWithPath: path)
        let text = await Task.detached { CodeMap.map(root) }.value
        return .success(toolCallId: "", toolName: name, result: text)
    }
}
