// A list to pick from with the arrow keys (from rak, sak's Rust sibling):
// ↑/↓ move, Enter picks, Esc cancels, and typing narrows the list. Used for
// /provider and /model. The parts that decide what is shown are pure and
// tested; `pick` draws them and reads the keys.

import Foundation

enum Picker {
    /// One row: the name picked, and a note shown after it.
    struct Choice: Equatable {
        var name: String
        var note: String = ""
        /// Shown dim: there, but not usable as things stand (a provider with no key).
        var dim = false
    }

    enum Picked: Equatable {
        /// The row at this index of the choices.
        case item(Int)
        /// A name typed that matches no row (only when `allowTyped`).
        case typed(String)
        case cancelled
    }

    // MARK: - Pure (unit-tested)

    /// The rows whose name or note contains the filter, ignoring case; all of
    /// them for an empty filter.
    static func filtered(_ choices: [Choice], _ filter: String) -> [Int] {
        let needle = filter.lowercased()
        return choices.indices.filter {
            needle.isEmpty || choices[$0].name.lowercased().contains(needle) || choices[$0].note.lowercased().contains(needle)
        }
    }

    /// Where the visible window starts so `selected` is in it.
    static func scrolled(_ selected: Int, offset: Int, height: Int) -> Int {
        if selected < offset { return selected }
        if selected >= offset + height { return selected + 1 - height }
        return offset
    }

    /// The selection after an arrow key, wrapping at both ends.
    static func moved(_ selected: Int, by step: Int, count: Int) -> Int {
        count > 0 ? ((selected + step) % count + count) % count : 0
    }

    /// The lines to draw: a hint, then the visible rows.
    static func lines(_ choices: [Choice], shown: [Int], selected: Int, offset: Int, height: Int, current: Int?,
                      filter: String, allowTyped: Bool, columns: Int, color: Bool) -> [String] {
        // One column short of the edge, so a full row never wraps; shorter rows as they are.
        func fit(_ line: Line) -> String { (line.width > columns - 1 ? line.fitted(to: columns - 1) : line).rendered(color: color) }
        func dim(_ text: String) -> String { fit([Span(text, .dim)]) }
        let hint = filter.isEmpty
            ? "↑/↓ move · Enter picks · Esc cancels · type to narrow"
            : "↑/↓ move · Enter picks · Esc cancels · showing \"\(filter)\" (\(shown.count) of \(choices.count))"
        var out = [dim(hint)]
        if shown.isEmpty {
            out.append(dim(allowTyped ? "  nothing matches — Enter uses \"\(filter)\" as typed" : "  nothing matches"))
            return out
        }
        let nameWidth = min(shown.map { choices[$0].name.count }.max() ?? 0, 32)
        for (position, index) in shown.enumerated().dropFirst(offset).prefix(height) {
            let choice = choices[index]
            let name = choice.name.padding(toLength: max(nameWidth, choice.name.count), withPad: " ", startingAt: 0)
            let mark = current == index ? "  ← current" : ""
            let text = "\(name)  \(choice.note)\(mark)"
            let line: Line = position == selected
                ? [Span("❯ ", .c45, .bold), Span(text, .bold)]
                : [Span("  "), choice.dim ? Span(text, .dim) : Span(text)]
            out.append(fit(line))
        }
        let below = max(0, shown.count - offset - height)
        if offset > 0 || below > 0 {
            out.append(dim("  (\(offset) more above, \(below) more below)"))
        }
        return out
    }

    enum Key: Equatable { case up, down, home, end, enter, escape, backspace, character(Character), other }

    /// Pure — unit-tested. The key at the start of `bytes`, and how many bytes
    /// it took. Arrows come as ESC [ A or ESC O A; a lone ESC is Esc.
    static func key(from bytes: [UInt8]) -> (Key, Int) {
        guard let first = bytes.first else { return (.other, 0) }
        switch first {
        case 27:
            guard bytes.count >= 3, bytes[1] == 91 || bytes[1] == 79 else { return (bytes.count == 1 ? .escape : .other, bytes.count) }
            switch bytes[2] {
            case 65: return (.up, 3)
            case 66: return (.down, 3)
            case 72: return (.home, 3)
            case 70: return (.end, 3)
            default: return (.other, bytes.count)   // ESC [ 3 ~ and the like: skip the lot
            }
        case 13, 10: return (.enter, 1)
        case 127, 8: return (.backspace, 1)
        case 3, 4: return (.escape, 1)              // Ctrl-C, Ctrl-D cancel
        case 16: return (.up, 1)                    // Ctrl-P
        case 14: return (.down, 1)                  // Ctrl-N
        default:
            let extra = first & 0xE0 == 0xC0 ? 1 : first & 0xF0 == 0xE0 ? 2 : first & 0xF8 == 0xF0 ? 3 : 0
            guard bytes.count > extra else { return (.other, bytes.count) }
            let text = String(decoding: bytes.prefix(extra + 1), as: UTF8.self)
            guard first >= 32, let c = text.first else { return (.other, extra + 1) }
            return (.character(c), extra + 1)
        }
    }

    // MARK: - On the terminal

    /// Lets the person pick one of `choices`, starting on `start`. Without a
    /// terminal to draw on, a numbered list and a typed answer.
    static func pick(_ choices: [Choice], start: Int?, allowTyped: Bool, color: Bool = Console.stdoutColor) -> Picked {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0, var saved = rawMode() else {
            return pickPlain(choices, allowTyped: allowTyped)
        }
        defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved) }
        func write(_ text: String) { FileHandle.standardOutput.write(Data(text.utf8)) }
        write("\u{1B}[?25l")                       // no cursor blinking over the list
        defer { write("\u{1B}[?25h") }
        var filter = ""
        var selected = start ?? 0
        var offset = 0
        var drawn = 0
        var result: Picked?
        while result == nil {
            let shown = filtered(choices, filter)
            selected = min(selected, max(0, shown.count - 1))
            let height = max(3, min(15, Console.height - 5))
            offset = scrolled(selected, offset: offset, height: height)
            let frame = lines(choices, shown: shown, selected: selected, offset: offset, height: height,
                              current: start, filter: filter, allowTyped: allowTyped, columns: Console.width, color: color)
            // Back to where the last frame began, then draw over it.
            write((drawn > 0 ? "\r\u{1B}[\(drawn)A\u{1B}[J" : "\r\u{1B}[J") + frame.joined(separator: "\r\n") + "\r\n")
            drawn = frame.count

            switch readKey() {
            case .up: selected = moved(selected, by: -1, count: shown.count)
            case .down: selected = moved(selected, by: 1, count: shown.count)
            case .home: selected = 0
            case .end: selected = max(0, shown.count - 1)
            case .enter:
                let typed = filter.trimmingCharacters(in: .whitespaces)
                if shown.indices.contains(selected) { result = .item(shown[selected]) }
                else if allowTyped, !typed.isEmpty { result = .typed(typed) }
            case .escape: result = .cancelled
            case .backspace: if !filter.isEmpty { filter.removeLast(); selected = 0 }
            case .character(let c): filter.append(c); selected = 0
            case .other: break
            }
        }
        // The list goes; what was picked is said by whoever asked.
        write("\r\u{1B}[\(drawn)A\u{1B}[J")
        return result ?? .cancelled
    }

    /// Waits for Enter or Esc (Ctrl-C and Ctrl-D count as Esc); other keys
    /// are ignored. For /mic.
    static func waitForEnterOrEscape() -> Key {
        guard var saved = rawMode() else { return .escape }
        defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved) }
        while true {
            let key = readKey()
            if key == .enter || key == .escape { return key }
        }
    }

    /// Keys one at a time, echo off, no signals (Ctrl-C is a key: cancel).
    /// Returns the settings to put back.
    private static func rawMode() -> termios? {
        var saved = termios()
        guard tcgetattr(STDIN_FILENO, &saved) == 0 else { return nil }
        var raw = saved
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) == 0 else { return nil }
        return saved
    }

    /// One key press. After an ESC the rest of an arrow's bytes arrive at
    /// once; nothing within 50 ms means Esc on its own.
    private static func readKey() -> Key {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        guard read(STDIN_FILENO, &byte, 1) == 1 else { return .escape }
        bytes.append(byte)
        let more = byte == 27 ? 8 : byte & 0xE0 == 0xC0 ? 1 : byte & 0xF0 == 0xE0 ? 2 : byte & 0xF8 == 0xF0 ? 3 : 0
        while bytes.count <= more {
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)]
            guard poll(&fds, 1, 50) > 0, read(STDIN_FILENO, &byte, 1) == 1 else { break }
            bytes.append(byte)
            // An arrow is three bytes; the longer ones end in a letter or ~.
            if bytes[0] == 27, bytes.count >= 3, (64...126).contains(bytes.last!) { break }
        }
        return key(from: bytes).0
    }

    /// No terminal to draw on (input from a pipe): a numbered list.
    private static func pickPlain(_ choices: [Choice], allowTyped: Bool) -> Picked {
        for (i, choice) in choices.enumerated() {
            print("  \(String(i + 1).leftPad(3)). \(choice.name)  \(choice.note)")
        }
        print("Pick a number\(allowTyped ? " or type a name" : "") (empty: cancel): ", terminator: "")
        fflush(stdout)
        guard let answer = Swift.readLine()?.trimmingCharacters(in: .whitespaces), !answer.isEmpty else { return .cancelled }
        if let n = Int(answer), (1...choices.count).contains(n) { return .item(n - 1) }
        if let i = choices.firstIndex(where: { $0.name == answer }) { return .item(i) }
        return allowTyped ? .typed(answer) : .cancelled
    }
}
