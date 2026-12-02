import Foundation

/// One plain sentence of what an agent does, for a glance. Paths, hashes,
/// versions and who passed it on are left out, and it is short.
public enum Gist {
    /// About two lines of the sidebar.
    public static let most = 110

    public static func clean(_ raw: String, most: Int = Gist.most) -> String {
        var text = Text.clean(raw).replacingOccurrences(of: "\n", with: " ")
        // Who passed it on is no part of what it is.
        if let range = text.range(of: #"^\s*(From|from)\s+[\w.\- ]{1,40}:\s*"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        // A bracket that holds any detail is a note for a log, gone as a whole.
        let brackets = (try? NSRegularExpression(pattern: #"\([^()]*\)"#))?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        for match in brackets.reversed() {
            guard let range = Range(match.range, in: text),
                text[range].split(whereSeparator: \.isWhitespace).contains(where: { Self.isDetail(String($0)) })
            else { continue }
            text.removeSubrange(range)
        }
        let words = text.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            Self.isDetail(String(word)) ? nil : String(word)
        }
        text = words.joined(separator: " ")
        // What is left of brackets that only held a detail.
        for empty in ["()", "( )", "[]", "( ,", "(,", ", )"] { text = text.replacingOccurrences(of: empty, with: "") }
        text = text.replacingOccurrences(of: #"\(\s*[,;:.]?\s*\)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"([,;:])\s*([,;:.])"#, with: "$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        // A bracket whose end went with a detail ends the sentence there.
        if text.filter({ $0 == "(" }).count > text.filter({ $0 == ")" }).count, let open = text.lastIndex(of: "(") {
            text = String(text[..<open])
        }
        text = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:-")))
        guard text.contains(where: \.isLetter) else { return "" }
        // A sentence starts large.
        if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        return short(text, most: most)
    }

    /// Whole sentences while they fit, else whole words and an ellipsis.
    public static func short(_ text: String, most: Int) -> String {
        guard text.count > most else { return text }
        if let whole = Text.sentencePrefixes(text).last(where: { $0.count <= most }), whole.count >= min(most / 4, 24) { return whole }
        var out = ""
        for word in text.split(separator: " ") {
            if out.count + word.count + 1 > most - 1 { break }
            out += out.isEmpty ? String(word) : " " + word
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: ",;:-( ")) + "…"
    }

    /// A word that is a path, a hash, a version, a session id or a log place.
    static func isDetail(_ raw: String) -> Bool {
        let word = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}\"'`,;:.!?"))
        guard !word.isEmpty else { return false }
        if word.hasPrefix("/") || word.hasPrefix("~/") || word.hasPrefix("./") || word.hasPrefix("../") { return true }
        // a/b/c and file.ext:12
        if word.split(separator: "/").count >= 3 { return true }
        if word.range(of: #"^[\w\-]+\.[a-z]{1,5}:\d+"#, options: .regularExpression) != nil { return true }
        if word.contains("/") && word.range(of: #"\.[a-z]{1,5}$"#, options: .regularExpression) != nil { return true }
        // A file by its name, and a time of a log.
        if word.range(of: #"^[\w\-]+\.(log|txt|md|json|jsonl|swift|rs|py|ts|js|sh|toml|ya?ml|plist|app|png|lock)$"#, options: .regularExpression) != nil { return true }
        if word.range(of: #"^\d{1,2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil { return true }
        // Hashes: hex with a digit and a letter, 7 or more.
        if word.count >= 7, word.allSatisfy(\.isHexDigit), word.contains(where: \.isNumber), word.contains(where: \.isLetter) { return true }
        // Versions such as 0.9.5, v1.2 or 0.9.5.93b09f21.
        if word.range(of: #"^v?\d+(\.\d+){1,}([.\-+][0-9A-Za-z]+)*$"#, options: .regularExpression) != nil, word.contains(".") { return true }
        // Ids.
        if UUID(uuidString: word) != nil { return true }
        if word.range(of: #"^w\d+:p\d+$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// What a row of the sidebar says: what it said of itself, its question, what
    /// it does, or its task.
    public static func of(_ row: AgentRow) -> String {
        var candidates: [String] = []
        if row.state == .needsYou, let asked = row.question?.gist { candidates.append(asked) }
        if let now = row.progress?.now { candidates.append(now) }
        candidates += [row.activity, row.task]
        let cleaned = candidates.map { clean($0) }.filter { !$0.isEmpty }
        // One word left of a sentence says too little, the next says more.
        return cleaned.first { $0.contains(" ") } ?? cleaned.first ?? ""
    }
}

/// A model's plain name, as a person says it: "Opus 5.5", never its id.
public enum ModelName {
    public static func plain(_ raw: String?) -> String? {
        guard var id = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, id != "<synthetic>" else { return nil }
        // Brackets of a context size, a provider's prefix and a date.
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        for prefix in ["us.anthropic.", "eu.anthropic.", "anthropic.", "anthropic/"] where id.hasPrefix(prefix) { id = String(id.dropFirst(prefix.count)) }
        if id.hasPrefix("claude-") { id = String(id.dropFirst("claude-".count)) }
        id = id.replacingOccurrences(of: #"[-@]?(\d{8})(-v\d+(:\d+)?)?$"#, with: "", options: .regularExpression)
        let families = ["opus", "sonnet", "haiku", "fable"]
        let parts = id.split(separator: "-").map(String.init)
        guard let family = parts.first(where: families.contains) else { return nil }
        let numbers = parts.filter { $0.allSatisfy(\.isNumber) && $0.count <= 2 }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return numbers.isEmpty ? name : "\(name) \(numbers.prefix(2).joined(separator: "."))"
    }

    /// The model in a `--model` argument of a command line, if it has one.
    public static func fromArguments(_ arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument == "--model", index + 1 < arguments.count { return plain(arguments[index + 1]) }
            if argument.hasPrefix("--model=") { return plain(String(argument.dropFirst("--model=".count))) }
        }
        return nil
    }
}
