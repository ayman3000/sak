// Switching a skill off without deleting it (from rak, sak's Rust sibling,
// alpha.46). An off skill keeps its file and is left out of everything the
// agent sees: the skills index of later chats, and use_skill from the moment
// it is switched off. The names are kept in one small file,
// ~/.config/sak/skills-off, so the choice holds for every chat until the
// skill is switched back on. Naseem's skills can be switched off too: only
// sak stops using them.

import Foundation
import SwiftAgentKit

enum SkillsOff {
    static var file: URL { Settings.configDirectory.appendingPathComponent("skills-off") }

    /// The names in the file, one a line.
    static func read(_ file: URL = file) -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: - Pure (unit-tested)

    /// The skills that are on, and the ones named in `off` (any capitals).
    static func split(_ skills: [AgentSkill], off: [String]) -> (on: [AgentSkill], off: [AgentSkill]) {
        let names = Set(off.map { $0.lowercased() })
        return (skills.filter { !names.contains($0.name.lowercased()) }, skills.filter { names.contains($0.name.lowercased()) })
    }

    /// "Write a Skill" → "write-a-skill": how a name is typed as one word.
    static func slug(_ name: String) -> String {
        name.lowercased().split { !($0.isLetter || $0.isNumber) }.joined(separator: "-")
    }

    /// The skill the person means: its name, whatever the capitals, or the
    /// name written as one word ("write-a-skill").
    static func find(_ wanted: String, in skills: [AgentSkill]) -> AgentSkill? {
        let wanted = wanted.trimmingCharacters(in: .whitespaces).drop { $0 == "/" }
        return skills.first { $0.name.lowercased() == wanted.lowercased() }
            ?? skills.first { slug($0.name) == slug(String(wanted)) }
    }

    /// Switches `wanted` off or on in `file`, given every skill there is.
    /// The skill's name; an error says which skills are on and which off.
    static func change(_ wanted: String, on turnOn: Bool, all: [AgentSkill], file: URL = file) -> Result<AgentSkill, SkillSwitchError> {
        var names = read(file)
        let (on, off) = split(all, off: names)
        guard let skill = find(wanted, in: turnOn ? off : on) else {
            if let already = find(wanted, in: turnOn ? on : off) {
                return .failure(SkillSwitchError("The skill \"\(already.name)\" is \(turnOn ? "on" : "off") already."))
            }
            func list(_ skills: [AgentSkill]) -> String { skills.isEmpty ? "none" : skills.map(\.name).sorted().joined(separator: ", ") }
            return .failure(SkillSwitchError("No skill named \"\(wanted.trimmingCharacters(in: .whitespaces))\". On: \(list(on)). Off: \(list(off))."))
        }
        names.removeAll { $0.lowercased() == skill.name.lowercased() }
        if !turnOn { names.append(skill.name) }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try names.sorted { $0.lowercased() < $1.lowercased() }.map { $0 + "\n" }.joined()
                .write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return .failure(SkillSwitchError("can't write \(file.path): \(error.localizedDescription)"))
        }
        return .success(skill)
    }
}

struct SkillSwitchError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// set_skill: the agent switches a skill off or on when the person asks in words.
struct SetSkillTool: AgentTool {
    let store: SharedSkillStore
    let ref: AgentRef

    var name: String { "set_skill" }
    var description: String {
        "Switch a skill off (you stop seeing and using it, in this and later sessions; its file is kept) or back on. "
            + "Only when the user asks. A name that matches nothing gets the lists of skills that are on and off."
    }
    var parameters: ToolParameters {
        ToolParameters(properties: [
            "name": ToolParameterProperty(type: "string", description: "The skill's name."),
            "on": ToolParameterProperty(type: "boolean", description: "false: switch it off. true: switch it back on."),
        ], required: ["name", "on"])
    }
    var requiresConfirmation: Bool { true }
    var isReadOnly: Bool { false }

    func execute(parameters: [String: Any]) async throws -> AgentToolResult {
        guard let wanted = (parameters["name"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty,
              let turnOn = parameters["on"] as? Bool else {
            return .error(toolCallId: "", toolName: name, message: "set_skill requires `name` and `on` (true or false).")
        }
        switch await store.switchSkill(wanted, on: turnOn, registry: ref.agent?.skillRegistry) {
        case .success(let skill) where turnOn:
            return .success(toolCallId: "", toolName: name, result: "The skill \"\(skill.name)\" is on again: use_skill loads it now, and it is in the skills index from the next session.")
        case .success(let skill):
            return .success(toolCallId: "", toolName: name, result: "The skill \"\(skill.name)\" is off: use_skill no longer loads it, and later sessions will not list it. Its file is kept; it can be switched on again.")
        case .failure(let why):
            return .error(toolCallId: "", toolName: name, message: why.description)
        }
    }
}

extension SharedSkillStore {
    /// Switches a skill off or on for later chats, and in `registry` (the
    /// running agent's) at once.
    func switchSkill(_ wanted: String, on turnOn: Bool, registry: SkillRegistry?) async -> Result<AgentSkill, SkillSwitchError> {
        let all = (try? await loadEverything()) ?? []
        let result = SkillsOff.change(wanted, on: turnOn, all: all, file: offFile)
        if case .success(let skill) = result, let registry {
            if turnOn { await registry.register(skill) } else { await registry.unregister(named: skill.name) }
        }
        return result
    }
}
