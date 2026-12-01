import Foundation

/// Text without the secrets in it. What stands in their place can be edited
/// around, and they are put back when it is saved.
public struct Masked: Equatable, Sendable {
    public let shown: String
    private let hidden: [(mark: String, secret: String)]

    public static func == (a: Masked, b: Masked) -> Bool { a.shown == b.shown && a.hidden.map(\.secret) == b.hidden.map(\.secret) }

    public var count: Int { hidden.count }

    private static let patterns: [NSRegularExpression] = [
        // Whole keys.
        "-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\\z)",
        // Known shapes.
        "\\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}"
            + "|xox[abeoprs]-[A-Za-z0-9-]{10,}|A[KS]IA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{30,}|npm_[A-Za-z0-9]{30,}"
            + "|hf_[A-Za-z0-9]{20,}|vc[a-z]_[A-Za-z0-9]{20,}|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|ya29\\.[A-Za-z0-9_-]{20,})",
        "\\beyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}(?:\\.[A-Za-z0-9_-]*)?",
        // The name and password in an address.
        "(?<=://)[^\\s/:@]{1,64}:[^\\s/@]{1,128}(?=@)",
        // After a word that says so.
        "(?i)(?<=\\bbearer )[A-Za-z0-9._~+/=-]{8,}", "(?i)(?<=\\bbasic )[A-Za-z0-9+/=]{12,}",
    ].map { try! NSRegularExpression(pattern: $0) }

    /// A name that says secret, then its value.
    private static let named = try! NSRegularExpression(
        pattern: "(?i)(?:passwords?|passwd|passphrase|secrets?|api[_-]?keys?|access[_-]?keys?|private[_-]?keys?|auth[_-]?token|token|credentials?|client[_-]?secret)"
            + "[\"'`*]{0,3}\\s{0,4}(?:=|:|\\bis\\b)\\s{0,4}[\"'`*]{0,3}([^\\s\"'`,;*]{6,})")

    public init(_ text: String) {
        let whole = NSRange(text.startIndex..., in: text)
        var found: [NSRange] = Self.patterns.flatMap { $0.matches(in: text, range: whole).map(\.range) }
        found += Self.named.matches(in: text, range: whole).compactMap { match in
            let range = match.range(at: 1)
            guard let place = Range(range, in: text), Self.isValue(String(text[place])) else { return nil }
            return range
        }
        found.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in found {
            if let last = merged.last, range.location < NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        // A mark that is not in the text by itself.
        var word = "secret"
        while text.contains("⟦\(word) ") { word += "*" }
        var out = "", at = text.startIndex
        var hidden: [(String, String)] = []
        for range in merged {
            guard let place = Range(range, in: text) else { continue }
            let mark = "⟦\(word) \(hidden.count + 1)⟧"
            out += text[at..<place.lowerBound] + mark
            hidden.append((mark, String(text[place])))
            at = place.upperBound
        }
        shown = out + text[at...]
        self.hidden = hidden
    }

    /// Prose like "token: the one in 1Password" names no secret. A value has a
    /// digit or a sign among its letters.
    private static func isValue(_ text: String) -> Bool {
        let signs = text.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) || "!@#$%^&+=_~".unicodeScalars.contains($0) }
        let reference = text.hasPrefix("$") || text.hasPrefix("<") || text.hasPrefix("⟦") || text.contains("(")
        return signs && !reference
    }

    /// What is saved for what was edited.
    public func restore(_ edited: String) -> String {
        hidden.reversed().reduce(edited) { $0.replacingOccurrences(of: $1.mark, with: $1.secret) }
    }

    public static func text(_ text: String) -> String { Masked(text).shown }
}
