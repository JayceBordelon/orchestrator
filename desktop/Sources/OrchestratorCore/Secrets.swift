import Foundation

/// Text without the secrets in it. What stands in their place can be edited
/// around, and they are put back when it is saved.
public struct Masked: Equatable, Sendable {
    public let shown: String
    private let hidden: [(mark: String, secret: String)]

    public static func == (a: Masked, b: Masked) -> Bool { a.shown == b.shown && a.hidden.map(\.secret) == b.hidden.map(\.secret) }

    public var count: Int { hidden.count }

    public init(_ text: String) {
        var text = text
        text.makeContiguousUTF8()
        let merged = text.utf8.withContiguousStorageIfAvailable { SecretScan.found($0) } ?? []
        // A mark that is not in the text by itself.
        let word = "secret" + String(repeating: "*", count: Self.stars(text))
        var out = "", at = text.startIndex
        var hidden: [(String, String)] = []
        for range in merged {
            let from = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
            let to = text.utf8.index(text.startIndex, offsetBy: range.upperBound)
            let mark = "⟦\(word) \(hidden.count + 1)⟧"
            out += text[at..<from]
            out += mark
            hidden.append((mark, String(text[from..<to])))
            at = to
        }
        shown = out + text[at...]
        self.hidden = hidden
    }

    /// One more star than any mark in the text has, none where there is no mark.
    private static func stars(_ text: String) -> Int {
        var most = 0, rest = text.utf8[...]
        let open = Array("⟦secret".utf8)
        while let start = rest.firstIndex(of: open[0]) {
            rest = rest[start...]
            guard rest.starts(with: open) else {
                rest = rest.dropFirst()
                continue
            }
            rest = rest.dropFirst(open.count)
            let run = rest.prefix { $0 == 0x2A }.count
            rest = rest.dropFirst(run)
            if rest.first == 0x20 { most = max(most, run + 1) }
        }
        return most
    }

    /// What is saved for what was edited. One pass over the text, however many
    /// there are.
    public func restore(_ edited: String) -> String {
        guard let first = hidden.first?.mark, let end = first.lastIndex(of: " ") else { return edited }
        let start = String(first[..<end]) + " "
        var out = "", rest = edited[...]
        while let found = rest.range(of: start) {
            out += rest[..<found.lowerBound]
            let digits = rest[found.upperBound...].prefix { $0.isASCII && $0.isNumber }
            let after = digits.endIndex
            if after < rest.endIndex, rest[after] == "⟧", let number = Int(digits), number > 0, number <= hidden.count, hidden[number - 1].mark == start + digits + "⟧" {
                out += hidden[number - 1].secret
                rest = rest[rest.index(after: after)...]
            } else {
                out += rest[found]
                rest = rest[found.upperBound...]
            }
        }
        return out + rest
    }

    public static func text(_ text: String) -> String { Masked(text).shown }

    /// The same for what is drawn again and again, like a screen or a name. Whatever an
    /// agent writes is shown larger and longer than its terminal does, so it goes
    /// through this. Hiding is a help and no guarantee.
    public static func seen(_ text: String) -> String {
        kept.lock.withLock {
            if let known = kept.texts[text] { return known }
            let shown = Masked(text).shown
            // The oldest half goes, not all: a full clear made every resting agent's
            // screen be scanned again each minute while others worked.
            if kept.texts.count > 400 {
                for old in kept.order.prefix(200) { kept.texts[old] = nil }
                kept.order.removeFirst(min(200, kept.order.count))
            }
            kept.order.append(text)
            kept.texts[text] = shown
            return shown
        }
    }

    private final class Kept: @unchecked Sendable {
        let lock = NSLock()
        var texts: [String: String] = [:]
        var order: [String] = []
    }
    private static let kept = Kept()
}
