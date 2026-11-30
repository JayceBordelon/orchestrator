import Foundation

/// A question an agent is waiting on, as it stands on its screen. The same
/// reading as `src/client/shell/board/screen.rs`.
public struct Question: Equatable, Sendable {
    /// The exact lines of the dialog, without its frame.
    public var text: [String]
    /// Options that a digit answers. Empty when the dialog has none.
    public var options: [String]

    /// Two reads with the same fingerprint show the same question.
    public var fingerprint: String { (text + ["\u{0}"] + options).joined(separator: "\n") }

    static let maxOptions = 9
    static let maxLines = 24

    public static func detect(screen: String) -> Question? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { Text.clean(String($0)) }
        guard let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return nil }

        var run: [(row: Int, number: Int, text: String)] = []
        for row in stride(from: last, through: 0, by: -1) {
            guard let (number, text) = option(lines[row]) else { continue }
            if let previous = run.last {
                guard number == previous.number - 1 else { break }
            }
            run.append((row, number, text))
            if number == 1 { break }
        }
        run.reverse()
        let isMenu = run.count >= 2 && run[0].number == 1
        let first = isMenu ? run[0].row : last
        let end = isMenu ? run[run.count - 1].row : last

        var start = first
        while start > 0 && first - start < maxLines && !isRule(lines[start - 1]) { start -= 1 }
        let body = lines[start...end].map(unframed)
        let optionRows = Set(run.map(\.row))
        var text: [String] = []
        for (offset, line) in body.enumerated() where !(isMenu && optionRows.contains(start + offset)) {
            if start + offset > first && isMenu { continue }
            text.append(line)
        }
        while text.first?.isEmpty == true { text.removeFirst() }
        while text.last?.isEmpty == true { text.removeLast() }
        if text.isEmpty && !isMenu { return nil }
        return Question(text: text, options: isMenu ? run.map(\.text) : [])
    }

    static func option(_ line: String) -> (Int, String)? {
        let trimmed = unframed(line).drop { " ❯>›".contains($0) }
        guard let dot = trimmed.firstIndex(of: "."), let number = Int(trimmed[..<dot]),
            (1...maxOptions).contains(number)
        else { return nil }
        let rest = trimmed[trimmed.index(after: dot)...]
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (number, text)
    }

    private static func isRule(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.count >= 3 && text.allSatisfy { "─━═╭╮╰╯┌┐└┘-".contains($0) }
    }

    private static func unframed(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃| \t"))
    }
}

public enum Activity {
    private static let actions: Set<Character> = ["⏺", "●", "•"]
    private static let spinners: Set<Character> = ["✻", "✳", "✶", "✢", "✽", "✺", "·", "*"]

    /// One line saying what an agent does, or the last thing it said.
    public static func line(screen: String, state: AgentState) -> String? {
        let lines = screen.split(separator: "\n").map {
            Text.clean(String($0)).trimmingCharacters(in: .whitespaces)
        }
        if state == .working,
            let live = lines.last(where: {
                $0.first.map(spinners.contains) == true && $0.contains("…")
            })
        {
            return strip(live, spinners)
        }
        if let action = lines.last(where: { $0.first.map(actions.contains) == true }) {
            let text = strip(action, actions)
            if !text.isEmpty { return text }
        }
        return lines.last(where: { !isNoise($0) })
    }

    private static func strip(_ line: String, _ glyphs: Set<Character>) -> String {
        let text = line.drop { glyphs.contains($0) || $0 == " " }
        let cut = text.contains("esc to interrupt") || text.contains("…")
            ? text.components(separatedBy: " (")[0] : String(text)
        return cut.trimmingCharacters(in: .whitespaces)
    }

    static func isNoise(_ line: String) -> Bool {
        !line.contains(where: \.isLetter) || line.contains("esc to interrupt")
            || line.hasPrefix("⏵⏵") || line.hasPrefix("? for shortcuts") || line.hasPrefix(">")
            || line.hasPrefix("❯") || line.hasPrefix("│ >")
    }
}

public enum Text {
    /// Untrusted text for the interface: no control, format or bidi override
    /// characters, which could reorder or hide what a person is agreeing to.
    public static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control: if scalar == "\t" { out.append(" ") }
            case .format: if scalar.value == 0x200D { out.append(scalar) }
            case .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: break
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// The first plain sentence of a prompt.
    public static func sentence(_ prompt: String, limit: Int = 140) -> String {
        let line = prompt.split(whereSeparator: \.isNewline)
            .map { clean(String($0)).trimmingCharacters(in: .whitespaces) }
            .first { $0.contains(where: \.isLetter) } ?? ""
        let text = line.drop { "#-*> ".contains($0) }
        var end = text.endIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if ".!?".contains(text[index]), next < text.endIndex, text[next] == " ",
                text.distance(from: text.startIndex, to: index) > 20
            {
                end = next
                break
            }
            index = next
        }
        let first = String(text[..<end])
        return first.count <= limit ? first : String(first.prefix(limit - 1)) + "…"
    }
}
