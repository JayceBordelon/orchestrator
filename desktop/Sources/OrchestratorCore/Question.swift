import Foundation

/// A question an agent is waiting on, as it stands on its screen. The app reads it
/// itself: the terminal view that read it in Rust is gone.
public struct Question: Equatable, Sendable {
    /// The exact lines of the dialog, without its frame.
    public var text: [String]
    /// Options of the menu. Empty when the dialog has none.
    public var options: [String]
    /// Whether a digit picks an option. A menu without numbers, as the one Claude
    /// Code shows for macOS permissions, takes the arrows and Return instead.
    public var numbered = true
    /// The option the menu's marker stands on, from 0, when it is seen.
    public var selected: Int?

    public init(text: [String], options: [String], numbered: Bool = true, selected: Int? = nil) {
        self.text = text
        self.options = options
        self.numbered = numbered
        self.selected = selected
    }

    /// The keys that pick an option (from 1) the way the menu takes it.
    public func keys(for option: Int) -> [String] {
        if numbered { return [String(option)] }
        let from = selected ?? 0
        let step = option - 1 - from
        let arrow = step > 0 ? "\u{1b}[B" : "\u{1b}[A"
        return Array(repeating: arrow, count: abs(step)) + ["\r"]
    }

    /// Two reads with the same fingerprint show the same question. A clock that counts
    /// down in it ("will automatically block this request in 1:56") is no other question
    /// each second, or a card would forget its answer and offer its buttons again.
    public var fingerprint: String { (text.map(Self.withoutClock) + ["\u{0}"] + options).joined(separator: "\n") }

    private nonisolated(unsafe) static let clock = try! NSRegularExpression(pattern: #"\b(in|after) (\d+:\d{2}\b|\d+ ?(s|sec|secs|seconds?)\b)"#, options: .caseInsensitive)

    static func withoutClock(_ line: String) -> String {
        clock.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "$1 #")
    }


    /// What is asked, without the name of the tool above it and without the
    /// question every one of them ends with.
    public var matter: [String] {
        var blocks = Self.blocks(text)
        if blocks.count > 1, let first = blocks.first, first.count == 1, first[0].split(separator: " ").count <= 3,
            !first[0].hasSuffix("?")
        {
            blocks.removeFirst()
        }
        if blocks.count > 1, let last = blocks.last, last.count == 1, last[0].hasPrefix("Do you want to proceed") {
            blocks.removeLast()
        }
        // A title of a few words over what is asked ('Bash command') says less than it.
        if var first = blocks.first, first.count > 1, Self.isTitle(first[0]) {
            first.removeFirst()
            blocks[0] = first
        }
        let lines = blocks.flatMap { $0 }.map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.isEmpty ? text.filter { !$0.isEmpty } : lines
    }

    /// Paragraphs, which empty lines and rules part. A tip of the program is none of them.
    static func blocks(_ lines: [String]) -> [[String]] {
        lines.split(whereSeparator: { isSeparator($0) }).map(Array.init)
            .map { $0.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("Tip:") } }
            .filter { !$0.isEmpty }
    }

    static func isSeparator(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text.count >= 3 && text.allSatisfy { "\u{2500}\u{2501}\u{2550}\u{254c}\u{2504}-".contains($0) }
    }

    private static func isTitle(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.split(separator: " ").count <= 3 && !text.contains(where: { ".?!:,".contains($0) })
    }

    /// The one line that says most: the sentence that asks, or else what it is
    /// about, as a question.
    public var gist: String {
        if let asked = asking { return asked }
        guard let line = matter.first, let end = line.last else { return "" }
        return ".!?:;,…".contains(end) ? line : line + "?"
    }

    /// The last sentence that ends as a question, over as many rows as it takes.
    private var asking: String? {
        let usual = "Do you want to proceed?"
        for block in Self.blocks(text).reversed() {
            let whole = block.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            guard let end = whole.lastIndex(of: "?"), whole != usual else { continue }
            // It ends a sentence, and is not in the middle of an address.
            let after = whole.index(after: end)
            guard after == whole.endIndex || whole[after] == " " else { continue }
            let sentence = Text.sentences(String(whole[...end])).last ?? ""
            if sentence != usual, sentence.contains(" ") { return sentence }
        }
        return nil
    }

    static let maxOptions = 30
    static let maxLines = 200

    public static func detect(screen: String) -> Question? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { Text.clean(String($0)) }
        guard let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return nil }

        var run: [(row: Int, number: Int, text: String)] = []
        var numbered = true
        for row in stride(from: last, through: 0, by: -1) {
            guard let (number, text) = option(lines[row]) else { continue }
            if let previous = run.last {
                guard number == previous.number - 1 else { break }
            }
            run.append((row, number, text))
            if number == 1 { break }
        }
        run.reverse()
        // A menu without numbers, as Claude Code's folder trust question: the marked row
        // and the rows set in beside it.
        if !(run.count >= 2 && run[0].number == 1), let rows = marked(lines, last: last) {
            run = rows.enumerated().map { (row: $0.element, number: $0.offset + 1, text: unmarked(lines[$0.element])) }
            numbered = false
        }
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
        let selected = isMenu ? run.firstIndex { isMarker(lines[$0.row]) } : nil
        return Question(text: text, options: isMenu ? run.map(\.text) : [], numbered: isMenu ? numbered : true, selected: selected)
    }

    /// The rows of the menu whose row is marked, from the bottom: not the input box, a
    /// marked row between two rules, and not one row alone.
    static func marked(_ lines: [String], last: Int) -> [Int]? {
        func isMarked(_ line: String) -> Bool {
            let text = unframed(line)
            return text.hasPrefix("\u{276f} ") || text.hasPrefix("\u{203a} ")
        }
        func isRule(_ row: Int) -> Bool { lines.indices.contains(row) && isSeparator(lines[row]) && !lines[row].trimmingCharacters(in: .whitespaces).isEmpty }
        guard let at = stride(from: last, through: 0, by: -1).first(where: { isMarked(lines[$0]) && !(isRule($0 - 1) && isRule($0 + 1)) }) else { return nil }
        func isRow(_ row: Int) -> Bool {
            let line = lines[row]
            return !line.trimmingCharacters(in: .whitespaces).isEmpty && line.hasPrefix(" ") && !isSeparator(line)
                && !line.trimmingCharacters(in: .whitespaces).hasPrefix("\u{23bf}")
        }
        var first = at, end = at
        while first > 0, isRow(first - 1) { first -= 1 }
        while end < last, isRow(end + 1) { end += 1 }
        return end > first ? Array(first...end) : nil
    }

    private static func isMarker(_ line: String) -> Bool {
        let text = unframed(line)
        return text.hasPrefix("\u{276f}") || text.hasPrefix("\u{203a}") || text.hasPrefix(">")
    }

    private static func unmarked(_ line: String) -> String {
        unframed(line).drop { " \u{276f}\u{203a}".contains($0) }.trimmingCharacters(in: .whitespaces)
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

    /// The word Claude Code turns while it works, as "Gestating…", without its timer.
    /// Nil when no such line is on the screen.
    public static func live(screen: String) -> String? {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { Text.clean(String($0)).trimmingCharacters(in: .whitespaces) }
        guard let line = rows.last(where: { $0.first.map(spinners.contains) == true && $0.contains("…") }) else { return nil }
        let text = strip(line, spinners)
        guard let end = text.firstIndex(of: "…") else { return nil }
        let word = String(text[...end]).trimmingCharacters(in: .whitespaces)
        // A word or two, never a sentence the program printed with a dot at its start.
        guard !word.isEmpty, word.count <= 40, word.split(separator: " ").count <= 4 else { return nil }
        return word
    }

    /// What an agent does in words, or the last thing it said, as whole sentences.
    public static func line(screen: String, state: AgentState) -> String? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { Text.clean(String($0)) }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        if state == .working,
            let live = trimmed.last(where: { $0.first.map(spinners.contains) == true && $0.contains("…") })
        {
            let text = words(strip(live, spinners))
            // One word turns there to show that it lives, and says nothing.
            if text.contains(" ") || !trimmed.contains(where: { $0.first.map(actions.contains) == true }) { return text }
        }
        guard let row = trimmed.lastIndex(where: {
            $0.first.map(actions.contains) == true && !strip($0, actions).isEmpty
        }) else { return nil }
        let first = strip(trimmed[row], actions)
        let spoken = words(first)
        return spoken == first ? Text.opening(paragraph(first, lines, trimmed, after: row)) : spoken
    }

    /// The program wraps what it says and sets the next rows in.
    private static func paragraph(_ first: String, _ lines: [String], _ trimmed: [String], after row: Int) -> String {
        var parts = [first]
        for next in lines.indices.dropFirst(row + 1) {
            let text = trimmed[next]
            guard lines[next].hasPrefix("  "), let head = text.first, head != "⎿", !actions.contains(head),
                !spinners.contains(head), !isStructure(text)
            else { break }
            parts.append(text)
        }
        return parts.joined(separator: " ")
    }

    /// A list, a table or code is no part of a sentence.
    private static func isStructure(_ text: String) -> Bool {
        if let head = text.first, "│┌└├─╭╰|`#".contains(head) { return true }
        // A list item or a quote has a space after its mark, a rule is all dashes. An
        // option of a command, a sign or a comparison is part of the sentence (B58).
        if let head = text.first, "-+>".contains(head) {
            return text.dropFirst().first == " " || text.allSatisfy { $0 == "-" }
        }
        let word = text.prefix { $0 != " " }
        return word.hasSuffix(".") && word.dropLast().allSatisfy(\.isNumber) && word.count > 1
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
    /// The parts of a sentence between its commas.
    public static func clauses(_ text: String) -> [String] {
        var found: [String] = [], now = ""
        for word in text.split(separator: " ") {
            now += now.isEmpty ? String(word) : " " + word
            if let end = word.last, ",;:".contains(end) {
                found.append(now)
                now = ""
            }
        }
        return now.isEmpty ? found : found + [now]
    }

    /// What ends with a full stop, a question or a shout, and the rest.
    public static func sentences(_ text: String) -> [String] {
        var found: [String] = [], now = ""
        var rest = text[...]
        while let character = rest.popFirst() {
            now.append(character)
            if ".?!".contains(character), rest.first == " " {
                found.append(now.trimmingCharacters(in: .whitespaces))
                now = ""
            }
        }
        let last = now.trimmingCharacters(in: .whitespaces)
        return last.isEmpty ? found : found + [last]
    }

    /// The text up to each end of a sentence in it, the whole of it last. Its own
    /// spaces stay: Japanese has none between its sentences.
    public static func sentencePrefixes(_ text: String) -> [String] { prefixes(text, ".?!", "。！？") }

    /// The text up to each end of a clause or a sentence in it, the whole of it last.
    public static func clausePrefixes(_ text: String) -> [String] { prefixes(text, ".?!,;:", "。！？、") }

    /// A Western mark ends where a space follows, a Japanese one by itself, with the
    /// quotes that close after it.
    private static func prefixes(_ text: String, _ western: String, _ wide: String) -> [String] {
        var found: [String] = [], now = "", rest = text[...]
        while let character = rest.popFirst() {
            now.append(character)
            let isWide = wide.contains(character) || "」』）".contains(character) && now.dropLast().last.map(wide.contains) == true
            if rest.isEmpty { break }
            if isWide ? !"」』）".contains(rest.first!) && !wide.contains(rest.first!) : western.contains(character) && rest.first!.isWhitespace {
                found.append(now.trimmingCharacters(in: .whitespaces))
            }
        }
        let last = now.trimmingCharacters(in: .whitespaces)
        return last.isEmpty ? found : found + [last]
    }

    /// As many whole sentences as are short, and the first in any case.
    static func opening(_ text: String, most: Int = 160) -> String {
        let all = sentencePrefixes(text)
        return all.last { $0.count <= most } ?? all.first ?? ""
    }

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
