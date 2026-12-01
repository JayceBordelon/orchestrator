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

    /// Digits reach nine. With ten or more, a 1 could be the start of 10.
    public var canBeAnsweredHere: Bool { (1...9).contains(options.count) }

    /// What is asked, without the name of the tool above it and without the
    /// question every one of them ends with.
    public var matter: [String] {
        var blocks = text.split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty }).map(Array.init)
        if blocks.count > 1, let first = blocks.first, first.count == 1, first[0].split(separator: " ").count <= 3,
            !first[0].hasSuffix("?")
        {
            blocks.removeFirst()
        }
        if blocks.count > 1, let last = blocks.last, last.count == 1, last[0].hasPrefix("Do you want to proceed") {
            blocks.removeLast()
        }
        let lines = blocks.flatMap { $0 }.map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.isEmpty ? text.filter { !$0.isEmpty } : lines
    }

    /// The one line that says most, as a question.
    public var gist: String {
        guard let line = matter.first else { return "" }
        return line.hasSuffix("?") ? line : line + "?"
    }

    static let maxOptions = 30
    static let maxLines = 200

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
            return words(strip(live, spinners))
        }
        if let action = lines.last(where: { $0.first.map(actions.contains) == true }) {
            let text = strip(action, actions)
            if !text.isEmpty { return words(text) }
        }
        return nil
    }

    private static func strip(_ line: String, _ glyphs: Set<Character>) -> String {
        let text = line.drop { glyphs.contains($0) || $0 == " " }
        let cut = text.contains("esc to interrupt") || text.contains("…")
            ? text.components(separatedBy: " (")[0] : String(text)
        return cut.trimmingCharacters(in: .whitespaces)
    }

    /// A tool call in words, anything else as it is. A card never shows a
    /// command line or a path.
    static func words(_ text: String) -> String {
        guard let open = text.firstIndex(of: "("), text[..<open].allSatisfy({ $0.isLetter || $0 == "_" }),
            !text[..<open].isEmpty
        else { return text }
        let argument = text[text.index(after: open)...].prefix { $0 != ")" && $0 != "," }
        let file = argument.split(separator: "/").last.map(String.init) ?? ""
        let named = file.isEmpty || file.contains(" ") ? "a file" : file
        switch text[..<open] {
        case "Bash", "Shell": return "Running a command"
        case "Read", "View": return "Reading \(named)"
        case "Edit", "Update", "Write", "MultiEdit": return "Editing \(named)"
        case "Grep", "Glob", "Search": return "Searching the code"
        case "WebFetch", "WebSearch": return "Reading the web"
        case "Task", "Agent": return "Waiting for a helper"
        default: return "Using \(text[..<open])"
        }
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
    public static func sentence(_ prompt: String) -> String {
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
        return String(text[..<end])
    }
}
