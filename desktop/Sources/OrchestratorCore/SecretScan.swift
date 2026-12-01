import Foundation

/// Finds what is secret in one pass over the bytes. No input takes longer than its
/// length says: what is far ahead is looked for once and remembered.
struct SecretScan {
    private let bytes: [UInt8]
    private let count: Int
    private var found: [Range<Int>] = []

    /// In order, and none touches another.
    static func found(_ raw: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        let text = SecretText(raw)
        var scan = SecretScan(text.bytes)
        return scan.run().map(text.place)
    }

    private init(_ bytes: [UInt8]) {
        self.bytes = bytes
        count = bytes.count
    }

    private mutating func run() -> [Range<Int>] {
        // Each kind goes on behind what it found.
        var keys = 0, tokens = 0, webs = 0
        for at in 0..<count {
            let byte = bytes[at]
            switch byte {
            case 0x2D where at >= keys:
                if let range = key(at) { found.append(range); keys = range.upperBound }
                login(at)
            case 0x3A: address(at)  // :
            case 0x3F, 0x26, 0x23: query(at)  // ? & #
            default: break
            }
            let lower = byte | 0x20
            guard (lower >= 0x61 && lower <= 0x7A) || byte >= 0x80 || byte == 0x31 else { continue }
            let starts = at == 0 || !Self.isWord(bytes[at - 1])
            if at >= tokens, let end = token(at, starts) { found.append(at..<end); tokens = end }
            if at >= webs, byte == 0x65, let end = web(at) { found.append(at..<end); webs = end }
            switch lower {
            case 0x61: header(at)
            case 0x62: if starts { bearer(at) }
            case 0x68: if let range = hook(at) { found.append(range) }
            case 0x70: putty(at)
            default: break
            }
            if let name = name(at, starts) { value(of: name, at) }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var out: [Range<Int>] = []
        for range in found {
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
    private static func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A }
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    private static func isAlnum(_ byte: UInt8) -> Bool { isDigit(byte) || isLetter(byte) && byte < 0x80 }
    private static func isUpperOrDigit(_ byte: UInt8) -> Bool { isDigit(byte) || (byte >= 0x41 && byte <= 0x5A) }
    private static func isQuote(_ byte: UInt8) -> Bool { byte == 0x22 || byte == 0x27 || byte == 0x60 || byte == 0x2A }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (byte >= 0x09 && byte <= 0x0D) || (byte >= 0x1C && byte <= 0x1F) }
    private static func isSign(_ byte: UInt8) -> Bool {
        isDigit(byte) || byte == 0x21 || (byte >= 0x23 && byte <= 0x26) || byte == 0x2B || byte == 0x3D || byte == 0x40 || byte == 0x5E || byte == 0x5F || byte == 0x7E
    }
    private static func isBase64(_ byte: UInt8) -> Bool { isAlnum(byte) || byte == 0x2B || byte == 0x2F || byte == 0x3D }

    private func at(_ index: Int) -> UInt8 { index >= 0 && index < count ? bytes[index] : 0 }

    private func has(_ text: StaticString, _ at: Int) -> Bool {
        guard at >= 0, at + text.utf8CodeUnitCount <= count else { return false }
        for index in 0..<text.utf8CodeUnitCount where bytes[at + index] != text.utf8Start[index] { return false }
        return true
    }

    /// Behind the word, in any case.
    private func word(_ text: StaticString, _ at: Int) -> Int? {
        guard at >= 0, at + text.utf8CodeUnitCount <= count else { return nil }
        for index in 0..<text.utf8CodeUnitCount {
            let wanted = text.utf8Start[index], byte = bytes[at + index]
            guard byte == wanted || wanted >= 0x61 && wanted <= 0x7A && byte < 0x80 && byte | 0x20 == wanted else { return nil }
        }
        return at + text.utf8CodeUnitCount
    }

    private func run(_ at: Int, least: Int, most: Int = .max, _ fits: (UInt8) -> Bool) -> Int? {
        var end = at
        while end < count, end - at < most, fits(bytes[end]) { end += 1 }
        return end - at >= least ? end : nil
    }

    // MARK: What is ahead, looked for once

    private struct Ahead { var from = 0, to = -1 }
    private var aheads = [Ahead](repeating: Ahead(), count: 20)

    /// The first place from here that fits, or the end.
    private mutating func next(_ kind: Int, _ at: Int, _ fits: (Int) -> Bool) -> Int {
        if at >= aheads[kind].from, at <= aheads[kind].to { return aheads[kind].to }
        var end = at
        while end < count, !fits(end) { end += 1 }
        aheads[kind] = Ahead(from: at, to: end)
        return end
    }

    private mutating func valueEnd(_ from: Int) -> Int {
        let bytes = bytes
        return next(0, from) { Self.isQuote(bytes[$0]) || bytes[$0] == 0x2C || bytes[$0] == 0x3B || Self.isSpace(bytes[$0]) }
    }
    private mutating func signAt(_ from: Int) -> Int { let bytes = bytes; return next(1, from) { Self.isSign(bytes[$0]) } }
    private mutating func lineEnd(_ from: Int) -> Int { let bytes = bytes; return next(2, from) { bytes[$0] == 0x0A || bytes[$0] == 0x0D } }
    private mutating func openAt(_ from: Int) -> Int { let bytes = bytes; return next(3, from) { bytes[$0] == 0x28 } }
    private mutating func closeAt(_ from: Int) -> Int { let bytes = bytes; return next(4, from) { bytes[$0] == 0x29 } }
    private mutating func spaceAt(_ from: Int) -> Int { let bytes = bytes; return next(5, from) { Self.isSpace(bytes[$0]) || bytes[$0] == 0x22 } }
    private mutating func blankAt(_ from: Int) -> Int { let bytes = bytes; return next(17, from) { Self.isSpace(bytes[$0]) } }
    private mutating func dashedEnd(_ from: Int) -> Int { let bytes = bytes; return next(6, from) { !Self.isWord(bytes[$0]) && bytes[$0] != 0x2D } }
    private mutating func digitAt(_ from: Int) -> Int { let bytes = bytes; return next(7, from) { Self.isDigit(bytes[$0]) } }
    private mutating func sign(_ kind: Int, _ byte: UInt8, _ from: Int) -> Int { let bytes = bytes; return next(kind, from) { bytes[$0] == byte } }
    private mutating func quoteEnd(_ quote: UInt8, _ from: Int) -> Int {
        let bytes = bytes
        return next(quote == 0x22 ? 8 : 9, from) { (bytes[$0] == quote || quote != 0x22 && bytes[$0] == 0x0A) && ($0 == 0 || bytes[$0 - 1] != 0x5C) }
    }

    /// The name and password of curl -u.
    private mutating func login(_ at: Int) {
        guard has("-u ", at) || has("--user ", at), at > 0, Self.isSpace(bytes[at - 1]) else { return }
        var back = at
        while back > 0, at - back < 200, bytes[back - 1] != 0x0A { back -= 1 }
        guard (back..<at).contains(where: { has("curl ", $0) }) else { return }
        let start = at + (has("-u ", at) ? 3 : 7), end = valueEnd(start)
        guard let colon = bytes[start..<min(end, start + 200)].firstIndex(of: 0x3A), end - colon > 4 else { return }
        found.append((colon + 1)..<end)
    }

    // MARK: Keys

    /// A whole private key, to its end or the text's, or what is left of one.
    private mutating func key(_ at: Int) -> Range<Int>? {
        if has("-----BEGIN ", at), let head = titled(at + 11) {
            // From here each place is looked at once: what follows is behind it.
            var next = head
            while next < count {
                if bytes[next] == 0x2D, has("-----END ", next), let end = titled(next + 9) { return at..<end }
                next += 1
            }
            return at..<count
        }
        guard has("-----END ", at), let end = titled(at + 9) else { return nil }
        // Its head is cut off. The lines of it before this one.
        var start = at
        while start > 0, bytes[start - 1] == 0x0A {
            var line = start - 1
            while line > 0, Self.isBase64(bytes[line - 1]) { line -= 1 }
            guard start - 1 - line >= 16, line == 0 || bytes[line - 1] == 0x0A else { break }
            start = line
        }
        return start < at ? start..<end : nil
    }

    /// Behind capital letters and spaces that end with PRIVATE KEY and five dashes.
    private func titled(_ at: Int) -> Int? {
        var end = at
        while end < count, bytes[end] == 0x20 || Self.isUpperOrDigit(bytes[end]) { end += 1 }
        let whole = has(" BLOCK", end - 6) ? end - 6 : end
        guard whole - at >= 11, has("PRIVATE KEY", whole - 11), has("-----", end) else { return nil }
        return end + 5
    }

    private mutating func putty(_ at: Int) {
        guard var next = word("private-lines: ", at) else { return }
        while Self.isDigit(self.at(next)) { next += 1 }
        while self.at(next) == 0x0D || self.at(next) == 0x0A { next += 1 }
        let start = next
        var end = start
        while let line = run(end, least: 16, Self.isBase64), line == count || bytes[line] == 0x0A {
            end = line
            next = line + 1
            guard next < count else { break }
            guard run(next, least: 16, Self.isBase64) != nil else { break }
            end = next
        }
        if end > start { found.append(start..<end) }
    }

    // MARK: Known shapes

    private mutating func token(_ at: Int, _ starts: Bool) -> Int? {
        func dashed(_ byte: UInt8) -> Bool { Self.isWord(byte) || byte == 0x2D }
        func dotted(_ byte: UInt8) -> Bool { dashed(byte) || byte == 0x2E }
        let any = bytes[at]
        switch any {
        case 0x73:  // s
            if starts, has("sk-", at) { return run(at + 3, least: 16, dashed) }
            if has("sk_live_", at) || has("sk_test_", at) { return run(at + 8, least: 16, Self.isAlnum) }
            if has("sk-", at) { return mixed(at + 3, 16, most: 400, dashed) }
            if has("shpat_", at) { return mixed(at + 6, 16, Self.isAlnum) }
            if starts, has("secret_", at) { return mixed(at + 7, 20, Self.isAlnum) }
            if starts, has("sq0atp-", at) || has("sq0csp-", at) { return mixed(at + 7, 16, most: 400, dashed) }
            if has("sbp_", at) { return mixed(at + 4, 16, Self.isAlnum) }
        case 0x72:  // r
            if has("rk_live_", at) || has("rk_test_", at) { return run(at + 8, least: 16, Self.isAlnum) }
            if starts, has("r8_", at) || has("re_", at) { return mixed(at + 3, 16, Self.isAlnum) }
            if starts, has("rnd_", at) { return mixed(at + 4, 16, Self.isAlnum) }
        case 0x67:  // g
            if has("github_pat_", at) { return run(at + 11, least: 20, Self.isWord) }
            if has("glpat-", at) { return run(at + 6, least: 16, dashed) }
            if at + 3 < count, bytes[at + 1] == 0x68, bytes[at + 3] == 0x5F, "pousr".utf8.contains(bytes[at + 2]) { return run(at + 4, least: 20, Self.isAlnum) }
            if has("gsk_", at) { return mixed(at + 4, 16, Self.isAlnum) }
            if has("glsa_", at) { return mixed(at + 5, 16, Self.isWord) }
        case 0x78:  // x
            if has("xox", at), at + 4 < count, bytes[at + 4] == 0x2D, "abcdeoprs".utf8.contains(bytes[at + 3]) {
                return run(at + 5, least: 10) { Self.isAlnum($0) || $0 == 0x2D || $0 == 0x25 }
            }
            if has("xapp-", at) { return mixed(at + 5, 12, most: 400) { Self.isAlnum($0) || $0 == 0x2D } }
            if starts, has("xai-", at) { return mixed(at + 4, 16, Self.isAlnum) }
        case 0x41:  // A
            if has("AKIA", at) || has("ASIA", at) || has("AROA", at) { return run(at + 4, least: 16, most: 16, Self.isUpperOrDigit) }
            if has("AIza", at) { return run(at + 4, least: 30, dashed) }
            if has("AGE-SECRET-KEY-1", at) { return run(at + 16, least: 16, Self.isUpperOrDigit) }
        case 0x6E:  // n
            if has("npm_", at) { return run(at + 4, least: 30, Self.isAlnum) }
            if starts, has("ntn_", at) { return mixed(at + 4, 16, Self.isAlnum) }
        case 0x68:  // h
            if has("hf_", at), starts { return run(at + 3, least: 20, Self.isAlnum) }
            if starts, has("hvs.", at) { return mixed(at + 4, 16, Self.isWord) }
        case 0x76:  // v
            if has("vc", at), at + 3 < count, bytes[at + 2] >= 0x61, bytes[at + 2] <= 0x7A, bytes[at + 3] == 0x5F { return run(at + 4, least: 20, Self.isAlnum) }
        case 0x79: if has("ya29.", at) { return run(at + 5, least: 20, dashed) }  // y
        case 0x77: if has("whsec_", at) { return mixed(at + 6, 16) { Self.isAlnum($0) || $0 == 0x2B || $0 == 0x2F } }  // w
        case 0x53: if starts, has("SG.", at) { return mixed(at + 3, 20, most: 400, dotted) }  // S
        case 0x64:  // d
            if has("dop_v1_", at) { return mixed(at + 7, 16, Self.isAlnum) }
            if has("dckr_pat_", at) { return mixed(at + 9, 16, dashed, most: 400) }
        case 0x70:  // p
            if starts, has("pypi-", at) { return mixed(at + 5, 16, most: 400, dashed) }
            if has("pk_live_", at) { return nil }
        case 0x6C: if has("lin_api_", at) { return mixed(at + 8, 16, Self.isAlnum) }  // l
        case 0x66:  // f
            if has("figd_", at) { return mixed(at + 5, 16, most: 400, dashed) }
            if starts, has("fo1_", at) { return mixed(at + 4, 16, Self.isWord) }
        case 0x74: if has("tskey-", at) { return mixed(at + 6, 12, most: 400, dashed) }  // t
        case 0x50: if has("PMAK-", at) { return mixed(at + 5, 16, most: 400, dashed) }  // P
        case 0x31: if starts, has("1//0", at) { return mixed(at + 4, 20, most: 400, dashed) }  // 1
        default: break
        }
        return nil
    }

    /// Behind a run that has a digit in it, so it is no word.
    private mutating func mixed(_ at: Int, _ least: Int, most: Int = 400, _ fits: (UInt8) -> Bool) -> Int? {
        let digit = digitAt(at)
        guard digit - at < 200, let end = run(at, least: least, most: most, fits), digit < end else { return nil }
        return end
    }
    private mutating func mixed(_ at: Int, _ least: Int, _ fits: (UInt8) -> Bool, most: Int) -> Int? { mixed(at, least, most: most, fits) }

    /// Three parts with dots, as a web token has, or more.
    private mutating func web(_ at: Int) -> Int? {
        guard has("eyJ", at), at == 0 || !Self.isWord(bytes[at - 1]) else { return nil }
        let first = dashedEnd(at + 3)
        guard first - at >= 13, first < count, bytes[first] == 0x2E else { return nil }
        var end = first, parts = 0
        while end < count, bytes[end] == 0x2E, parts < 5 {
            end = dashedEnd(end + 1)
            parts += 1
        }
        return end - first >= 11 ? end : nil
    }

    // MARK: Addresses and headers

    /// The name and password in an address, or the token in front of its host.
    private mutating func address(_ at: Int) {
        let start: Int
        if has("://", at) { start = at + 3 } else if has(":\\/\\/", at) { start = at + 5 } else { return }
        let end = blankAt(start)
        // As it was: up to the first @, without a slash before it.
        var next = start
        while next < end, next - start < 4096, bytes[next] != 0x2F, bytes[next] != 0x40 { next += 1 }
        let slash = next
        var last: Int?
        if next < end, bytes[next] == 0x40 {
            last = next
            // A password may have an @ itself, the host is behind the last one before its path.
            while next < end, next - start < 4096, bytes[next] != 0x2F, !Self.isQuote(bytes[next]) {
                if bytes[next] == 0x40 { last = next }
                next += 1
            }
        } else if next < end, let colon = bytes[start..<slash].firstIndex(of: 0x3A), slash > colon + 1, bytes[(colon + 1)..<slash].contains(where: { !Self.isDigit($0) }) {
            // A slash in the password. A port is of digits.
            if sign(10, 0x40, next) >= end { return }
            while next < end, next - start < 512, bytes[next] != 0x22, bytes[next] != 0x27, bytes[next] != 0x60 {
                if bytes[next] == 0x40 { last = next }
                next += 1
            }
        }
        guard let last, last > start else { return }
        let hasColon = bytes[start..<last].contains(0x3A)
        // A name alone is no secret, a token is.
        guard hasColon ? last > start + 1 : last - start >= 12 && bytes[start..<last].contains(where: Self.isDigit) && !bytes[start..<last].contains(where: Self.isQuote) else { return }
        found.append(start..<last)
    }

    private mutating func query(_ at: Int) {
        guard let end = word("key=", at + 1) ?? word("sig=", at + 1) ?? word("signature=", at + 1) else { return }
        let stop = min(valueEnd(end), sign(15, 0x26, end), sign(16, 0x23, end))
        if stop - end >= 6, signAt(end) < stop { found.append(end..<stop) }
    }

    private func hook(_ at: Int) -> Range<Int>? {
        guard let start = word("hooks.slack.com/services/", at), let end = run(start, least: 10, { Self.isAlnum($0) || $0 == 0x2F }) else { return nil }
        return start..<end
    }

    private static func isHeld(_ byte: UInt8) -> Bool { isWord(byte) || byte == 0x2D || byte == 0x2E || byte == 0x7E || byte == 0x2B || byte == 0x2F || byte == 0x3D }

    /// After a word that says so.
    private mutating func bearer(_ at: Int) {
        for (name, least) in [("bearer", 8), ("basic", 12)] as [(StaticString, Int)] {
            guard let end = word(name, at) else { continue }
            if self.at(end) == 0x20, let stop = run(end + 1, least: least, name.utf8CodeUnitCount == 6 ? Self.isHeld : Self.isBase64) { return found.append((end + 1)..<stop) }
            guard name.utf8CodeUnitCount == 6 else { return }
            var next = end
            while next < count, next - end < 6, Self.isSpace(bytes[next]) || bytes[next] == 0x3A || bytes[next] == 0x3D { next += 1 }
            guard next > end, let stop = run(next, least: 8, Self.isHeld), signAt(next) < stop || bytes[next..<min(stop, next + 64)].contains(where: { $0 >= 0x41 && $0 <= 0x5A }) else { return }
            // A word with a capital at its start is a word.
            guard signAt(next) < stop || bytes[(next + 1)..<min(stop, next + 64)].contains(where: { $0 >= 0x41 && $0 <= 0x5A }) else { return }
            return found.append(next..<stop)
        }
    }

    private mutating func header(_ at: Int) {
        guard var next = word("authorization", at) else { return }
        func skip(_ most: Int, _ fits: (UInt8) -> Bool) { let from = next; while next < count, next - from < most, fits(bytes[next]) { next += 1 } }
        skip(3) { Self.isQuote($0) || $0 == 0x5C }
        skip(4) { $0 == 0x20 }
        guard self.at(next) == 0x3A || self.at(next) == 0x3D else { return }
        next += 1
        skip(6) { Self.isSpace($0) }
        skip(3) { Self.isQuote($0) || $0 == 0x5C }
        // The way it is said comes first.
        if let scheme = run(next, least: 2, most: 24, { Self.isAlnum($0) || $0 == 0x2D }), scheme < count, Self.isSpace(bytes[scheme]) || bytes[scheme] == 0x3A {
            let before = next
            next = scheme
            skip(6) { Self.isSpace($0) || $0 == 0x3A }
            if run(next, least: 6, { Self.isHeld($0) }) == nil { next = before }
        }
        let end = valueEnd(next)
        if end - next >= 8, signAt(next) < end { found.append(next..<end) }
    }

    // MARK: Names

    /// What a name says of the value behind it.
    private enum Kind {
        /// A password, whatever it is made of.
        case password
        /// A token, a key or a secret, which has a digit or a sign in it.
        case secret
        /// A short word that may be one.
        case weak
    }

    private static let p: [(StaticString, Kind)] = [("password", .password), ("passwd", .password), ("passphrase", .password), ("passcode", .password), ("passwort", .password)]
    private static let pShort: [(StaticString, Kind)] = [("pass", .weak), ("pwd", .weak), ("pw", .weak)]
    private static let s: [(StaticString, Kind)] = [("secret", .secret), ("senha", .password)]
    private static let sShort: [(StaticString, Kind)] = [("session", .weak)]
    private static let aShort: [(StaticString, Kind)] = [("auth", .weak)]
    private static let m: [(StaticString, Kind)] = [("mot de passe", .password)]
    private static let t: [(StaticString, Kind)] = [("token", .secret)]
    private static let c: [(StaticString, Kind)] = [("credential", .secret), ("contraseña", .password)]
    private static let cShort: [(StaticString, Kind)] = [("creds", .secret), ("cookie", .weak)]
    private static let k: [(StaticString, Kind)] = [("kennwort", .password)]
    private static let w: [(StaticString, Kind)] = [("wachtwoord", .password)]
    private static let h: [(StaticString, Kind)] = [("hasło", .password)]

    /// Behind a name that says secret. Anywhere in a longer one, as in DB_PASSWORD.
    private func name(_ at: Int, _ starts: Bool) -> (end: Int, kind: Kind)? {
        func pair(_ first: StaticString) -> Int? {
            guard var next = word(first, at) else { return nil }
            if next < count, bytes[next] == 0x5F || bytes[next] == 0x2D || bytes[next] == 0x2E || bytes[next] == 0x20 { next += 1 }
            return word("key", next)
        }
        // A part of a name by itself, as in DB_PASS.
        let isPart = at == 0 || !Self.isAlnum(bytes[at - 1]) && bytes[at - 1] < 0x80
        func short(_ text: StaticString, _ kind: Kind) -> (Int, Kind)? {
            guard isPart, let end = word(text, at), end >= count || !Self.isAlnum(bytes[end]) && bytes[end] != 0x5F else { return nil }
            return (end, kind)
        }
        func first(_ strongs: [(StaticString, Kind)], _ keys: [StaticString] = [], _ shorts: [(StaticString, Kind)] = []) -> (Int, Kind)? {
            for text in keys { if let end = pair(text) { return (end, .secret) } }
            for (text, kind) in strongs { if let end = word(text, at) { return (end, kind) } }
            for (text, kind) in shorts { if let found = short(text, kind) { return found } }
            return nil
        }
        switch bytes[at] | 0x20 {
        case 0x70: return first(Self.p, ["private"], Self.pShort)
        case 0x73: return first(Self.s, ["secret", "signing"], Self.sShort)
        case 0x61: return first([], ["api", "access", "auth", "account"], Self.aShort)
        case 0x65: return first([], ["encryption"])
        case 0x6D: return first(Self.m, ["master"])
        case 0x6C: return first([], ["license"])
        case 0x74: return first(Self.t)
        case 0x63: return first(Self.c, [], Self.cShort)
        case 0x6A: return short("jwt", .secret)
        case 0x6F: return short("otp", .weak)
        case 0x6B: return first(Self.k)
        case 0x77: return first(Self.w)
        case 0x68: return first(Self.h)
        default: break
        }
        guard bytes[at] >= 0x80 else { return nil }
        for text in ["п\u{61}p\u{6F}ль", "П\u{61}p\u{6F}ль", "密码", "密碼", "パスワード", "비밀번호", "كلمة السر"] as [StaticString] { if let end = word(text, at) { return (end, .password) } }
        return nil
    }

    // MARK: Between a name and its value

    private enum Link {
        /// Nothing but a space, after a flag or a command.
        case space
        /// `is` and the like, in a sentence.
        case word
        /// A sign.
        case sign
        /// A sign with nothing around it.
        case tight
        /// A tag or a table.
        case tag
    }

    private mutating func value(of name: (end: Int, kind: Kind), _ start: Int) {
        // One more letter makes it more than one.
        if let more = word("s", name.end), !Self.isLetter(at(more)) { link(more, name.kind, start) }
        link(name.end, name.kind, start)
    }

    private mutating func link(_ from: Int, _ kind: Kind, _ start: Int) {
        // As it was: quotes, four spaces, a sign, four spaces, quotes.
        if kind != .weak { plainValue(from) }
        var next = from
        // Nothing here is longer than this, but for spaces, and those are no name's.
        func skip(_ most: Int, _ fits: (UInt8) -> Bool) { let stop = next + most; while next < count, next < stop, fits(bytes[next]) { next += 1 } }
        func blank() { skip(.max - next - 1) { $0 == 0x20 || $0 == 0x09 } }
        skip(4) { Self.isQuote($0) || $0 == 0x5C }
        if at(next) == 0x5D, at(next + 1) == 0x28 { return take(next + 2, kind, .sign) }
        if at(next) == 0x5D { next += 1 }
        // A tag: <password>x</password>, <key>password</key><string>x</string>.
        if at(next) == 0x3E || at(next) == 0x3C {
            guard let behind = tags(next), at(start - 1) == 0x3C || at(start - 1) == 0x3E else { return }
            return take(behind, kind, .tag)
        }
        // The pair {"name": "password", "value": "x"}.
        if next > from || at(next) == 0x0A || at(next) == 0x2C {
            var other = next
            let stop = next + 24
            while other < count, other < stop, Self.isSpace(bytes[other]) || Self.isQuote(bytes[other]) || bytes[other] == 0x2C || bytes[other] == 0x5C { other += 1 }
            if other > next, var behind = word("value", other) {
                while behind < count, behind < other + 10, Self.isQuote(bytes[behind]) || bytes[behind] == 0x5C || bytes[behind] == 0x20 { behind += 1 }
                if at(behind) == 0x3A || at(behind) == 0x3D { return take(behind + 1, kind, .sign) }
            }
        }
        let gap = next
        blank()
        // A note: password (prod): x
        if at(next) == 0x28, next > gap {
            var close = next
            while close < count, close - next < 24, bytes[close] != 0x29, bytes[close] != 0x0A { close += 1 }
            if at(close) == 0x29, at(close + 1) == 0x3A { next = close + 1 }
        }
        let signed = next
        // One of the signs, and what may follow it.
        for text in [":=", "=>", "->", "==", "::", "?=", "+=", "~=", "?:", "%3D", "%3A", "=", ":", "|"] as [StaticString] where has(text, next) {
            let isArrow = text.utf8CodeUnitCount == 2 && bytes[next] == 0x2D
            next += text.utf8CodeUnitCount
            // A path of code, or what a function gives back.
            if kind == .weak, isArrow || bytes[next - 1] == 0x3A && bytes[next - 2] == 0x3A { return }
            let isBar = text.utf8CodeUnitCount == 1 && bytes[next - 1] == 0x7C
            let after = next
            if isBar { blank(); return take(next, kind, .word) }
            if let behind = word("is", spaced(next)), Self.isSpace(at(behind)) { next = behind }
            return take(next, kind, signed == gap && next == after && !Self.isSpace(at(next)) ? .tight : .sign)
        }
        guard next > gap else { return }
        for text in ["is", "was"] as [StaticString] {
            guard let end = word(text, next), !Self.isWord(at(end)) else { continue }
            next = end
            if at(next) == 0x3A { next += 1 }
            let now = spaced(next)
            if let behind = word("now", now), Self.isSpace(at(behind)) { next = behind }
            return take(next, kind, .word)
        }
        if at(next) == 0x2D, at(next + 1) == 0x20 { return take(next + 2, kind, .word) }
        if bytes[gap] == 0x09 || isCommand(start, next) { take(next, kind, .space) }
    }

    private func spaced(_ from: Int) -> Int {
        var next = from
        while next < count, next < from + 8, bytes[next] == 0x20 || bytes[next] == 0x09 { next += 1 }
        return next
    }

    /// Behind one or a few tags and what is blank between them.
    private func tags(_ from: Int) -> Int? {
        var next = from, seen = 0
        if at(next) == 0x3E { next += 1; seen += 1 }
        while seen < 5 {
            var end = next
            while end < count, end < next + 8, Self.isSpace(bytes[end]) { end += 1 }
            guard at(end) == 0x3C, end + 1 < count else { break }
            // Its own end, and nothing between.
            var close = end + 1
            while close < count, close < end + 40, bytes[close] != 0x3E, bytes[close] != 0x3C, bytes[close] != 0x0A { close += 1 }
            guard at(close) == 0x3E, at(end + 1) == 0x2F || Self.isLetter(at(end + 1)) else { break }
            next = close + 1
            seen += 1
        }
        return seen > 0 ? next : nil
    }

    /// Whether the name stands where its value comes after a space: a flag, or a command
    /// that sets something.
    private func isCommand(_ start: Int, _ behind: Int) -> Bool {
        var from = start
        while from > 0, start - from < 48, Self.isWord(bytes[from - 1]) || bytes[from - 1] == 0x2D || bytes[from - 1] == 0x2E { from -= 1 }
        if has("--", from), from == 0 || Self.isSpace(bytes[from - 1]) { return true }
        func before(_ text: StaticString) -> Bool { word(text, from - text.utf8CodeUnitCount) != nil }
        if has("ENV ", from - 4) || has("ARG ", from - 4) || before("setx ") || before("set -x ") || before("set -gx ") || before("set -ux ") { return true }
        // WITH PASSWORD 'x', and a line of netrc.
        if before("with "), Self.isQuote(at(behind)) { return true }
        var back = from
        while back > 0, from - back < 80, bytes[back - 1] != 0x0A { back -= 1 }
        var place = back
        while place < from { if word("login ", place) != nil { return true }; place += 1 }
        return false
    }

    // MARK: The value

    /// The rule of before, which nothing of the new ones may be less than.
    private mutating func plainValue(_ from: Int) {
        var next = from
        func skip(_ most: Int, _ fits: (UInt8) -> Bool) { let stop = next + most; while next < count, next < stop, fits(bytes[next]) { next += 1 } }
        skip(3, Self.isQuote)
        skip(4, Self.isSpace)
        guard next < count else { return }
        if bytes[next] == 0x3D || bytes[next] == 0x3A {
            next += 1
        } else if let end = word("is", next), !Self.isWord(bytes[next - 1]), end >= count || !Self.isWord(bytes[end]) {
            next = end
        } else {
            return
        }
        skip(4, Self.isSpace)
        skip(3, Self.isQuote)
        let end = valueEnd(next)
        guard length(next, end, 6), bytes[next] != 0x24, bytes[next] != 0x3C, !has("⟦", next), signAt(next) < end, openAt(next) >= end else { return }
        found.append(next..<end)
    }

    /// So many characters, however many bytes each has.
    private func length(_ from: Int, _ end: Int, _ least: Int) -> Bool {
        var seen = 0, index = from
        while index < end, seen < least {
            if bytes[index] & 0xC0 != 0x80 { seen += 1 }
            index += 1
        }
        return seen >= least
    }

    /// The value from here, behind what may stand in front of it.
    private mutating func take(_ from: Int, _ kind: Kind, _ link: Link) {
        var next = from, lines = 0
        // Blanks, a line break or two, a tag, and the marks of YAML and Markdown.
        var steps = 0
        while next < count, steps < 12 {
            steps += 1
            let byte = bytes[next]
            if byte == 0x20 || byte == 0x09 {
                while next < count, bytes[next] == 0x20 || bytes[next] == 0x09 { next += 1 }
            } else if byte == 0x0A || byte == 0x0D {
                guard lines < 2, link == .sign || link == .tight else { return }
                if byte == 0x0A { lines += 1 }
                next += 1
            } else if byte == 0x5C, at(next + 1) == 0x0A {
                next += 2
            } else if byte == 0x3C, link != .tag, let behind = tags(next), at(next + 1) == 0x2F {
                next = behind
            } else if (byte == 0x7C || byte == 0x3E), at(next + 1) == 0x0A || at(next + 1) == 0x2D && at(next + 2) == 0x0A {
                next += at(next + 1) == 0x0A ? 1 : 2
            } else if byte == 0x2D, at(next + 1) == 0x20, lines > 0 {
                next += 2
            } else if has("!!str ", next) {
                next += 6
            } else if byte == 0x26, lines == 0, let end = run(next + 1, least: 1, most: 20, Self.isWord), at(end) == 0x20 {
                next = end
            } else if byte == 0x2A, at(next + 1) == 0x2A, link != .tight || at(next + 2) == 0x20 {
                next += 2
            } else {
                break
            }
        }
        guard next < count else { return }
        // What wraps it: Some("x"), b'x', ["x"], (x), {"value": "x"}.
        for text in ["Some(", "Ok(", "str(", "String(", "bytes(", "Secret("] as [StaticString] where has(text, next) && Self.isQuote(at(next + text.utf8CodeUnitCount)) { next += text.utf8CodeUnitCount; break }
        var close: UInt8 = 0
        if [0x5B, 0x28, 0x7B].contains(bytes[next]) {
            close = bytes[next] == 0x5B ? 0x5D : bytes[next] == 0x28 ? 0x29 : 0x7D
            let inside = blanks(next + 1)
            if bytes[next] == 0x7B, Self.isQuote(at(inside)) || at(inside) == 0x5C {
                var behind = inside
                while behind < count, behind < inside + 2, Self.isQuote(bytes[behind]) || bytes[behind] == 0x5C { behind += 1 }
                guard var word = word("value", behind) else { return }
                while word < count, word < behind + 10, Self.isQuote(bytes[word]) || bytes[word] == 0x5C || bytes[word] == 0x20 { word += 1 }
                guard at(word) == 0x3A else { return }
                next = blanks(word + 1)
                close = 0
            } else {
                next = inside
            }
        }
        guard next < count else { return }
        if "bBrRuUfF$@".utf8.contains(bytes[next]), at(next + 1) == 0x22 || at(next + 1) == 0x27 { next += 1 }
        let isEscaped = bytes[next] == 0x5C && (at(next + 1) == 0x22 || at(next + 1) == 0x27)
        if isEscaped { next += 1 }
        guard next < count else { return }
        let quote = bytes[next]
        if Self.isQuote(quote) {
            var begin = next
            while begin < count, begin < next + 4, bytes[begin] == quote { begin += 1 }
            let isTriple = begin - next >= 3
            let end: Int
            if isEscaped {
                // To the next escaped one, whatever kind.
                var stop = begin
                while stop < count, stop - begin < 4096, bytes[stop] != 0x5C, bytes[stop] != 0x0A { stop += 1 }
                end = stop
            } else if quote == 0x22 || quote == 0x27 {
                let stop = quoteEnd(quote, begin)
                end = quote == 0x22 && !isTriple ? min(stop, lineEnd(begin)) : stop
            } else {
                end = valueEnd(begin)
            }
            // One that closes what is before it opens nothing.
            if begin < count, "),];:} ".utf8.contains(bytes[begin]) { return }
            if end > begin, accepts(begin, end, kind, quote == 0x22 || quote == 0x27 ? .tight : link, isQuoted: quote == 0x22 || quote == 0x27) { found.append(begin..<end) }
            return
        }
        var end = valueEnd(next)
        if link == .tag || close != 0 {
            // To the next tag, or to what closes it.
            let kinds: [UInt8: Int] = [0x3C: 11, 0x5D: 12, 0x29: 13, 0x7D: 14], stop = close == 0 ? 0x3C : close
            end = min(end, sign(kinds[stop] ?? 11, stop, next))
        } else if kind == .password, link == .tight, end < count, bytes[end] == 0x3B, at(end + 1) > 0x20 {
            // A password may have a semicolon in it. What follows one in a line of settings
            // goes with it.
            end = spaceAt(end)
        }
        if accepts(next, end, kind, link, isQuoted: false) { found.append(next..<end) }
    }

    private func blanks(_ from: Int) -> Int {
        var next = from
        while next < count, next < from + 24, Self.isSpace(bytes[next]) { next += 1 }
        return next
    }

    private mutating func accepts(_ from: Int, _ end: Int, _ kind: Kind, _ link: Link, isQuoted: Bool) -> Bool {
        guard end > from, !isReference(from, end) else { return false }
        let hasSign = signAt(from) < end
        if !isQuoted, isCode(from, end) { return false }
        switch kind {
        case .password:
            if isQuoted || link == .tight { return length(from, end, hasSign ? 4 : 3) && !isPlaceholder(from, end) }
            return hasSign && length(from, end, 6)
        case .secret:
            // So many of something are no secret.
            if isNumber(from, end) { return false }
            return hasSign && length(from, end, 6) || isQuoted && length(from, end, 16) && !bytes[from..<min(end, from + 64)].contains(0x20)
        case .weak: return hasSign && digitAt(from) < end && length(from, end, 6) && !isNumber(from, end)
        }
    }

    /// `$NAME`, `${NAME}`, `$(command)` and `<what to put there>` name a secret and are none.
    private mutating func isReference(_ from: Int, _ end: Int) -> Bool {
        switch bytes[from] {
        case 0x24:
            if at(from + 1) == 0x7B || at(from + 1) == 0x28 { return true }
            var next = from + 1
            while next < end, next - from < 64, Self.isWord(bytes[next]) || bytes[next] == 0x3A { next += 1 }
            return next == end && next > from + 1 || next >= end - 1 && !Self.isSign(bytes[end - 1]) && next > from + 1
        case 0x3C:
            var next = from + 1
            while next < count, next - from < 64, bytes[next] != 0x3E, bytes[next] != 0x0A { next += 1 }
            return at(next) == 0x3E
        default: return has("⟦secret", from)
        }
    }

    /// A call, or a type with another in it.
    private mutating func isCode(_ from: Int, _ end: Int) -> Bool {
        var next = from
        while next < end, next - from < 80, Self.isWord(bytes[next]) || bytes[next] == 0x2E || bytes[next] == 0x3A { next += 1 }
        guard next > from, next < end else { return false }
        if bytes[next] == 0x28 { return closeAt(next) < end || next == end - 1 }
        // A place in a list.
        if bytes[next] == 0x5B, bytes[end - 1] == 0x5D { return true }
        if bytes[next] == 0x3C {
            var close = next
            while close < end, close - next < 64, bytes[close] != 0x3E { close += 1 }
            return close < end && bytes[close] == 0x3E
        }
        return false
    }

    private func isNumber(_ from: Int, _ end: Int) -> Bool {
        var next = from
        while next < end, Self.isDigit(bytes[next]) || bytes[next] == 0x2E || bytes[next] == 0x2C || bytes[next] == 0x5F || bytes[next] == 0x25 { next += 1 }
        return next == end
    }

    /// Words that stand where a value comes and are none.
    private func isPlaceholder(_ from: Int, _ end: Int) -> Bool {
        var last = end
        while last > from, "?!.:)]}".utf8.contains(bytes[last - 1]) { last -= 1 }
        for text in ["string", "str", "text", "none", "null", "nil", "true", "false", "undefined", "required", "optional", "bool", "int", "any", "password", "hidden", "yes", "no", "void", "self", "object", "number"] as [StaticString]
        where word(text, from) == last { return true }
        return last == from
    }
}
