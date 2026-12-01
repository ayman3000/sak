// Light Markdown for the terminal: the model answers in Markdown whatever
// the prompt says, so the chat shows it instead of the asterisks. Rendered
// line by line while streaming, and only when stdout is a terminal — pipes,
// files, --json and -q get the raw text.

import Foundation

enum Markdown {
    /// Streaming state: inside a ``` block, lines are dimmed as code.
    struct State { var inCode = false }

    /// Pure — unit-tested. One source line → one styled line (ANSI).
    static func render(_ line: String, state: inout State) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            state.inCode.toggle()
            let label = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
            return Style.dim.apply(state.inCode ? (label.isEmpty ? "┌ code" : "┌ \(label)") : "└")
        }
        if state.inCode { return Style.dim.apply("│ ") + Style.code.apply(line) }

        // Headings: bold, without the hashes.
        if let m = line.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
            return Style.bold.apply(inline(String(m.output.2)))
        }
        // Bullets: a real bullet, same indent.
        if let m = line.firstMatch(of: /^(\s*)[-*]\s+(.*)$/) {
            return String(m.output.1) + "• " + inline(String(m.output.2))
        }
        // Numbered lists and plain lines: inline styles only.
        return inline(line)
    }

    /// `**bold**`, `` `code` `` (and `*emphasis*` between spaces; underscores
    /// are left alone — snake_case is everywhere in code talk).
    static func inline(_ text: String) -> String {
        var out = text
        // `$\rightarrow$` → "→". Code spans match first and stay as written.
        out = out.replacing(/`[^`]+`|\$([^$\n]{1,38})\$/) { m in
            guard let inner = m.output.1, let symbols = math(String(inner)) else { return String(m.output.0) }
            return symbols
        }
        out = out.replacing(/`([^`]+)`/) { Style.code.apply(String($0.output.1)) }
        out = out.replacing(/\*\*([^*]+)\*\*/) { Style.bold.apply(String($0.output.1)) }
        // Emphasis only when the stars sit at word edges: "2 * 3" and "a*b" stay.
        out = out.replacing(/(^|\s)\*([^*\s][^*]*?)\*(?=$|\s|[.,;:!?)])/) { String($0.output.1) + Style.italic.apply(String($0.output.2)) }
        return out
    }

    /// Pure — unit-tested. A short LaTeX formula (what is between `$…$`) as
    /// plain characters, when every command in it is a known symbol:
    /// `\rightarrow` → `→`, `x \times y` → `x × y`, `90^\circ` → `90°`. Nil
    /// otherwise (prices like "$5 and $10", `\frac{1}{2}`), so it stays as
    /// written. Models answer "Start $\rightarrow$ finish" whatever the prompt
    /// says; the terminal showed the backslashes (from rak, 2026-11-16).
    static func math(_ inner: String) -> String? {
        guard inner.contains("\\") else { return nil }
        let text = inner.replacingOccurrences(of: "^{\\circ}", with: "°").replacingOccurrences(of: "^\\circ", with: "°")
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            switch chars[i] {
            case "\\":
                let name = String(chars[(i + 1)...].prefix { $0.isASCII && $0.isLetter })
                if name.isEmpty {
                    // `\,` `\;` `\:` `\ ` are spaces; anything else is not ours to draw.
                    guard i + 1 < chars.count, [",", ";", ":", " "].contains(chars[i + 1]) else { return nil }
                    out.append(" ")
                    i += 2
                    continue
                }
                guard let symbol = symbols[name] else { return nil }
                out += symbol
                i += 1 + name.count
            case "{", "}":
                i += 1
            default:
                out.append(chars[i])
                i += 1
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static let symbols: [String: String] = [
        "rightarrow": "→", "to": "→", "leftarrow": "←", "gets": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔",
        "uparrow": "↑", "downarrow": "↓", "mapsto": "↦",
        "times": "×", "cdot": "·", "div": "÷", "pm": "±",
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠",
        "approx": "≈", "equiv": "≡", "sim": "∼", "infty": "∞",
        "in": "∈", "notin": "∉", "subset": "⊂", "cup": "∪", "cap": "∩",
        "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨",
        "sum": "∑", "prod": "∏", "sqrt": "√", "partial": "∂", "nabla": "∇",
        "ldots": "…", "dots": "…", "cdots": "⋯", "checkmark": "✓", "circ": "∘", "degree": "°",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "epsilon": "ε",
        "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ", "Sigma": "Σ",
        "tau": "τ", "phi": "φ", "omega": "ω", "Omega": "Ω",
    ]

    /// Feeds streamed chunks and emits rendered text: whole lines as they
    /// complete, the rest at `finish()`.
    struct Renderer {
        private var buffer = ""
        private var state = State()

        mutating func push(_ chunk: String) -> String {
            buffer += chunk
            var out = ""
            while let nl = buffer.firstIndex(of: "\n") {
                let line = String(buffer[..<nl])
                buffer = String(buffer[buffer.index(after: nl)...])
                out += Markdown.render(line, state: &state) + "\n"
            }
            return out
        }

        mutating func finish() -> String {
            guard !buffer.isEmpty else { return "" }
            defer { buffer = "" }
            return Markdown.render(buffer, state: &state)
        }
    }
}
