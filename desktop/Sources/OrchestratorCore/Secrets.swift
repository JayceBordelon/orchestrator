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
        let merged = text.utf8.withContiguousStorageIfAvailable { SecretScan(bytes: $0).found() } ?? []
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
}

/// Finds what is secret in one pass over the bytes. No input takes longer than its
/// length says: what is far ahead is looked for once and remembered.
struct SecretScan {
    let bytes: UnsafeBufferPointer<UInt8>
    private let count: Int
    /// The end of the run of letters, digits, - and _ that was looked at last.
    private var wordEnd = (from: 0, to: -1)
    private var valueEnd = (from: 0, to: -1)
    private var signAt = (from: 0, to: -1)
    private var braceAt = (from: 0, to: -1)

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
        count = bytes.count
    }

    /// In order, and none touches another.
    func found() -> [Range<Int>] {
        var scan = self
        return scan.run()
    }

    private mutating func run() -> [Range<Int>] {
        var merged: [Range<Int>] = []
        func add(_ range: Range<Int>) { merged.append(range) }
        // Each kind goes on behind what it found.
        var keys = 0, tokens = 0, webs = 0
        for at in 0..<count {
            let byte = bytes[at]
            switch byte {
            case 0x2D where at >= keys:  // -
                if let end = key(at) { add(at..<end); keys = end }
            case 0x3A:  // :
                if let range = address(at) { add(range) }
            default: break
            }
            let lower = byte | 0x20
            guard (lower >= 0x61 && lower <= 0x7A) || byte == 0xC5 || byte == 0xE2 else { continue }
            let starts = at == 0 || !Self.isWord(bytes[at - 1])
            if starts {
                if at >= tokens, let end = token(at) { add(at..<end); tokens = end }
                if at >= webs, let end = web(at) { add(at..<end); webs = end }
                if let range = bearer(at) { add(range) }
            }
            // Also in a value: what is taken for one may be the next name, as in
            // `secret is api_key= abc`.
            if let range = value(at) { add(range) }
        }
        // They were added by where they were found, and a value stands behind its name.
        merged.sort { $0.lowerBound < $1.lowerBound }
        var out: [Range<Int>] = []
        for range in merged {
            if let last = out.last, range.lowerBound < last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    // MARK: Bytes

    private static func isWord(_ byte: UInt8) -> Bool { isAlnum(byte) || byte == 0x5F }
    private static func isAlnum(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }
    private static func isUpperOrDigit(_ byte: UInt8) -> Bool { (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) }
    private static func isQuote(_ byte: UInt8) -> Bool { byte == 0x22 || byte == 0x27 || byte == 0x60 || byte == 0x2A }

    /// How many bytes a space has here, 0 where there is none.
    private func space(_ at: Int) -> Int {
        guard at < count else { return 0 }
        switch bytes[at] {
        case 0x09...0x0D, 0x20, 0x1C...0x1F: return 1
        case 0xC2: return at + 1 < count && (bytes[at + 1] == 0xA0 || bytes[at + 1] == 0x85) ? 2 : 0
        case 0xE1: return at + 2 < count && bytes[at + 1] == 0x9A && bytes[at + 2] == 0x80 ? 3 : 0
        case 0xE2:
            guard at + 2 < count else { return 0 }
            let (b, c) = (bytes[at + 1], bytes[at + 2])
            return b == 0x80 && ((c >= 0x80 && c <= 0x8A) || c == 0xA8 || c == 0xA9 || c == 0xAF) || b == 0x81 && c == 0x9F ? 3 : 0
        case 0xE3: return at + 2 < count && bytes[at + 1] == 0x80 && bytes[at + 2] == 0x80 ? 3 : 0
        default: return 0
        }
    }

    private func has(_ text: StaticString, _ at: Int) -> Bool {
        guard at + text.utf8CodeUnitCount <= count else { return false }
        for index in 0..<text.utf8CodeUnitCount where bytes[at + index] != text.utf8Start[index] { return false }
        return true
    }

    /// Behind the word, in any case. The long s and the Kelvin sign are an s and a k.
    private func word(_ text: StaticString, _ at: Int) -> Int? {
        var at = at
        for index in 0..<text.utf8CodeUnitCount {
            guard at < count else { return nil }
            let wanted = text.utf8Start[index]
            if bytes[at] | 0x20 == wanted, bytes[at] < 0x80 {
                at += 1
            } else if wanted == 0x73, at + 1 < count, bytes[at] == 0xC5, bytes[at + 1] == 0xBF {
                at += 2
            } else if wanted == 0x6B, at + 2 < count, bytes[at] == 0xE2, bytes[at + 1] == 0x84, bytes[at + 2] == 0xAA {
                at += 3
            } else {
                return nil
            }
        }
        return at
    }

    /// Behind a run of at least so many, or nil.
    private func run(_ at: Int, least: Int, most: Int = .max, _ fits: (UInt8) -> Bool) -> Int? {
        var end = at
        while end < count, end - at < most, fits(bytes[end]) { end += 1 }
        return end - at >= least ? end : nil
    }

    /// As `run`, and a long s or a Kelvin sign is a letter too.
    private func folded(_ at: Int, least: Int, _ fits: (UInt8) -> Bool) -> Int? {
        var end = at, length = 0
        while end < count {
            if fits(bytes[end]) {
                end += 1
            } else if end + 1 < count, bytes[end] == 0xC5, bytes[end + 1] == 0xBF {
                end += 2
            } else if end + 2 < count, bytes[end] == 0xE2, bytes[end + 1] == 0x84, bytes[end + 2] == 0xAA {
                end += 3
            } else {
                break
            }
            length += 1
        }
        return length >= least ? end : nil
    }

    // MARK: Kinds

    /// A whole private key, to its end or the text's.
    private mutating func key(_ at: Int) -> Int? {
        guard has("-----BEGIN ", at), let head = titled(at + 11) else { return nil }
        // From here each place is looked at once: what follows is behind it.
        var next = head
        while next < count {
            if bytes[next] == 0x2D, has("-----END ", next), let end = titled(next + 9) { return end }
            next += 1
        }
        return count
    }

    /// Behind capital letters and spaces that end with PRIVATE KEY and five dashes.
    private func titled(_ at: Int) -> Int? {
        var end = at
        while end < count, bytes[end] == 0x20 || (bytes[end] >= 0x41 && bytes[end] <= 0x5A) { end += 1 }
        guard end - at >= 11, has("PRIVATE KEY", end - 11), has("-----", end) else { return nil }
        return end + 5
    }

    /// The known shapes of keys.
    private func token(_ at: Int) -> Int? {
        func dashed(_ byte: UInt8) -> Bool { Self.isWord(byte) || byte == 0x2D }
        switch bytes[at] {
        case 0x73:  // s
            if has("sk-", at) { return run(at + 3, least: 16, dashed) }
            if has("sk_live_", at) || has("sk_test_", at) { return run(at + 8, least: 16, Self.isAlnum) }
        case 0x72:  // r
            if has("rk_live_", at) || has("rk_test_", at) { return run(at + 8, least: 16, Self.isAlnum) }
        case 0x67:  // g
            if has("github_pat_", at) { return run(at + 11, least: 20, Self.isWord) }
            if has("glpat-", at) { return run(at + 6, least: 16, dashed) }
            if at + 3 < count, bytes[at + 1] == 0x68, bytes[at + 3] == 0x5F, "pousr".utf8.contains(bytes[at + 2]) {
                return run(at + 4, least: 20, Self.isAlnum)
            }
        case 0x78:  // x
            if has("xox", at), at + 4 < count, "abeoprs".utf8.contains(bytes[at + 3]), bytes[at + 4] == 0x2D {
                return run(at + 5, least: 10) { Self.isAlnum($0) || $0 == 0x2D }
            }
        case 0x41:  // A
            if has("AKIA", at) || has("ASIA", at) { return run(at + 4, least: 16, most: 16, Self.isUpperOrDigit) }
            if has("AIza", at) { return run(at + 4, least: 30, dashed) }
        case 0x6E: if has("npm_", at) { return run(at + 4, least: 30, Self.isAlnum) }
        case 0x68: if has("hf_", at) { return run(at + 3, least: 20, Self.isAlnum) }
        case 0x76:  // v
            if has("vc", at), at + 3 < count, bytes[at + 2] >= 0x61, bytes[at + 2] <= 0x7A, bytes[at + 3] == 0x5F {
                return run(at + 4, least: 20, Self.isAlnum)
            }
        case 0x79: if has("ya29.", at) { return run(at + 5, least: 20, dashed) }
        default: break
        }
        return nil
    }

    /// The end of the letters, digits, - and _ from here.
    private mutating func dashedEnd(_ at: Int) -> Int {
        if at >= wordEnd.from, at <= wordEnd.to { return wordEnd.to }
        var end = at
        while end < count, Self.isWord(bytes[end]) || bytes[end] == 0x2D { end += 1 }
        wordEnd = (at, end)
        return end
    }

    /// Three parts with dots, as a web token has.
    private mutating func web(_ at: Int) -> Int? {
        guard has("eyJ", at) else { return nil }
        let first = dashedEnd(at + 3)
        guard first - at >= 13, first < count, bytes[first] == 0x2E else { return nil }
        let second = dashedEnd(first + 1)
        guard second - first >= 11 else { return nil }
        guard second < count, bytes[second] == 0x2E else { return second }
        return dashedEnd(second + 1)
    }

    /// The name and password in an address.
    private func address(_ at: Int) -> Range<Int>? {
        guard has("://", at) else { return nil }
        let start = at + 3
        var end = start
        while end < count, bytes[end] != 0x2F, bytes[end] != 0x3A, bytes[end] != 0x40, space(end) == 0 { end += 1 }
        guard end > start, end < count, bytes[end] == 0x3A else { return nil }
        let colon = end
        end += 1
        while end < count, bytes[end] != 0x2F, bytes[end] != 0x40, space(end) == 0 { end += 1 }
        return end > colon + 1 && end < count && bytes[end] == 0x40 ? start..<end : nil
    }

    /// After a word that says so.
    private func bearer(_ at: Int) -> Range<Int>? {
        if let start = word("bearer ", at) {
            return folded(start, least: 8) { Self.isWord($0) || "-.~+/=".utf8.contains($0) }.map { start..<$0 }
        }
        if let start = word("basic ", at) {
            return folded(start, least: 12) { Self.isAlnum($0) || "+/=".utf8.contains($0) }.map { start..<$0 }
        }
        return nil
    }

    /// Behind a name that says secret.
    private func name(_ at: Int) -> Int? {
        func pair(_ first: StaticString) -> Int? {
            guard var next = word(first, at) else { return nil }
            if next < count, bytes[next] == 0x5F || bytes[next] == 0x2D { next += 1 }
            return word("key", next)
        }
        let lower = bytes[at] | 0x20
        var end: Int?
        switch lower {
        case 0x70: end = word("password", at) ?? word("passwd", at) ?? word("passphrase", at) ?? pair("private")
        case 0x73: end = word("secret", at)
        case 0x61: end = pair("api") ?? pair("access")
        case 0x74: end = word("token", at)
        case 0x63: end = word("credential", at)
        default: if bytes[at] == 0xC5 { end = word("secret", at) }
        }
        return end
    }

    /// A value behind such a name, as `token: abc123` or `"password" = 'x'`.
    private mutating func value(_ at: Int) -> Range<Int>? {
        guard let end = name(at) else { return nil }
        if let found = assigned(end) { return found }
        // One more letter makes it more than one.
        guard let more = word("s", end) else { return nil }
        return assigned(more)
    }

    private mutating func assigned(_ from: Int) -> Range<Int>? {
        var at = from
        func skipQuotes() { var n = 0; while n < 3, at < count, Self.isQuote(bytes[at]) { at += 1; n += 1 } }
        func skipSpaces() { var n = 0; while n < 4 { let wide = space(at); if wide == 0 { break }; at += wide; n += 1 } }
        skipQuotes()
        skipSpaces()
        guard at < count else { return nil }
        if bytes[at] == 0x3D || bytes[at] == 0x3A {
            at += 1
        } else if let end = word("is", at), !Self.isWord(bytes[at - 1]), end >= count || !Self.isWord(bytes[end]) {
            at = end
        } else {
            return nil
        }
        skipSpaces()
        skipQuotes()
        let end = self.valueEnd(at)
        guard end > at else { return nil }
        // Six characters, however many bytes each has.
        var length = 0, index = at
        while index < end, length < 6 {
            if bytes[index] & 0xC0 != 0x80 { length += 1 }
            index += 1
        }
        guard length >= 6, isValue(at..<end) else { return nil }
        return at..<end
    }

    private mutating func valueEnd(_ at: Int) -> Int {
        if at >= valueEnd.from, at <= valueEnd.to { return valueEnd.to }
        var end = at
        while end < count, !Self.isQuote(bytes[end]), bytes[end] != 0x2C, bytes[end] != 0x3B, space(end) == 0 { end += 1 }
        valueEnd = (at, end)
        return end
    }

    /// Prose like "token: the one in 1Password" names no secret. A value has a digit
    /// or a sign among its letters.
    private mutating func isValue(_ range: Range<Int>) -> Bool {
        let first = bytes[range.lowerBound]
        if first == 0x24 || first == 0x3C || has("⟦", range.lowerBound) { return false }
        if signAt.to < range.lowerBound || signAt.from > range.lowerBound {
            var at = range.lowerBound
            while at < count, !isSign(at) { at += 1 }
            signAt = (range.lowerBound, at)
        }
        if braceAt.to < range.lowerBound || braceAt.from > range.lowerBound {
            var at = range.lowerBound
            while at < count, bytes[at] != 0x28 { at += 1 }
            braceAt = (range.lowerBound, at)
        }
        return signAt.to < range.upperBound && braceAt.to >= range.upperBound
    }

    private func isSign(_ at: Int) -> Bool {
        let byte = bytes[at]
        if byte < 0x80 { return (byte >= 0x30 && byte <= 0x39) || "!@#$%^&+=_~".utf8.contains(byte) }
        // A digit of another script.
        guard byte >= 0xC2 else { return false }
        let wide = byte < 0xE0 ? 2 : byte < 0xF0 ? 3 : 4
        guard at + wide <= count else { return false }
        var value = UInt32(byte & (wide == 2 ? 0x1F : wide == 3 ? 0x0F : 0x07))
        for index in 1..<wide { value = value << 6 | UInt32(bytes[at + index] & 0x3F) }
        return Unicode.Scalar(value).map { $0.properties.generalCategory == .decimalNumber } ?? false
    }
}
