import XCTest

@testable import OrchestratorCore

/// What was masked before by expressions, as the measure of the scan.
private enum Before {
    static let patterns: [NSRegularExpression] = [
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
    static let named = try! NSRegularExpression(
        pattern: "(?i)(?:passwords?|passwd|passphrase|secrets?|api[_-]?keys?|access[_-]?keys?|private[_-]?keys?|auth[_-]?token|token|credentials?|client[_-]?secret)"
            + "[\"'`*]{0,3}\\s{0,4}(?:=|:|\\bis\\b)\\s{0,4}[\"'`*]{0,3}([^\\s\"'`,;*]{6,})")

    static func isValue(_ text: String) -> Bool {
        let signs = text.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) || "!@#$%^&+=_~".unicodeScalars.contains($0) }
        let reference = text.hasPrefix("$") || text.hasPrefix("<") || text.hasPrefix("⟦") || text.contains("(")
        return signs && !reference
    }


    static func secrets(_ text: String) -> [String] {
        let whole = NSRange(text.startIndex..., in: text)
        var found = patterns.flatMap { $0.matches(in: text, range: whole).map(\.range) }
        found += named.matches(in: text, range: whole).compactMap { match in
            let range = match.range(at: 1)
            guard let place = Range(range, in: text), isValue(String(text[place])) else { return nil }
            // Shown since 94: counts after tokens, times, paths, code and what is to be put in.
            // As the scan reads it.
            let value = String(String.UnicodeScalarView(text[place].unicodeScalars.map { $0.value == 0x17F ? "s" : $0.value >= 0x660 && $0.properties.numericType == .decimal ? "0" : $0 }))
            let name = Range(match.range, in: text).map { text[$0.lowerBound..<place.lowerBound].lowercased() } ?? ""
            func fits(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
            if name.hasPrefix("tokens"), fits("^[0-9.,_%]+$") || fits("^[A-Za-z_.]+[.:)\\]}?!]?$") { return nil }
            if fits("^[:=]+[A-Za-z_.]+[.:)\\]}?!]?$") || fits("^[A-Za-z_][A-Za-z0-9_.]*![\\[{]") { return nil }
            if fits("^[0-9][0-9:.+TZ/-]{3,31}$") || fits("^[&*]*[A-Za-z_][A-Za-z0-9_.]*::") || fits("^&[&*]*[A-Za-z_]") || fits("^(/(?!/)|~/|[.][.]?/)[A-Za-z0-9_./~:-]*$")
                || fits("^[A-Za-z0-9_./~:-]*/[A-Za-z0-9_.~:-]*[.][A-Za-z0-9]{1,8}[.:]?$") || fits("(?i)^[A-Za-z0-9_.~:-]+[.](json|jsonl|ya?ml|toml|env|txt|pem|md|rs|swift|py|js|tsx?|go|conf|cfg|ini|plist|csv|log|crt|cer|p12|pfx|jks|gpg|asc|pub|sqlite|java|lock|xml|html|kdbx|sock|zip|tar|gz)([.:].*)?$")
                || fits("^[A-Za-z]{2,}(/[a-z0-9_.~:-]+){2,}$") || fits("^[A-Za-z][A-Za-z0-9+]+://[A-Za-z0-9_./~:%-]*$") || fits("(?i)^(your[_-][a-z_.-]*|example)$") || fits("^([xX*.#-])\\1*$") { return nil }
            return range
        }
        return found.compactMap { Range($0, in: text).map { String(text[$0]) } }
    }
}

final class MaskTests: XCTestCase {
    private let parts = [
        "sk-", "ghp_", "github_pat_", "glpat-", "xoxb-", "AKIA", "ASIA", "AIza", "npm_", "hf_", "vcp_", "sk_live_", "rk_test_", "ya29.", "eyJ", ".", "-----BEGIN ",
        "RSA PRIVATE KEY-----", "PRIVATE KEY-----", "-----END ", "://", "me:", "pa55", "@", "Bearer ", "bearer ", "Basic ", "password", "passwd", "passphrase", "secret",
        "API_KEY", "api-key", "access key", "private_key", "auth_token", "token", "credentials", "client_secret", "=", ":", " is ", " ", "  ", "\n", "\t", "\"", "'", "`", "**", ",", ";",
        "(", ")", "$", "<", "{", "}", "/", "a", "Zz9", "0123456789", "abcdefghijklmnop", "ABCDEFGHIJKLMNOP", "abcdefghijklmnopqrstuvwxyz0123", "-", "_", "é", "日本", "\u{A0}", "\u{2003}",
        "🚀", "x1!", "⟦secret 1⟧", "⟦secret* ", "⟦", "ſecret", "toKen", "\u{0663}\u{0664}", "#", "+",
    ]

    /// What shows with the app's own marks taken out, which are no part of the text:
    /// after `=` one of them reads like the rest of a secret that is hidden.
    private static func withoutMarks(_ shown: String, of text: String, _ count: Int) -> String {
        // Its mark has as many stars as no mark in the text has.
        for stars in 0...text.count + 1 where count > 0 {
            let word = "⟦secret" + String(repeating: "*", count: stars) + " "
            guard !text.contains(word), shown.contains(word + "1⟧") else { continue }
            return (1...count).reduce(shown) { $0.replacingOccurrences(of: "\(word)\($1)⟧", with: "\u{0}") }
        }
        return shown
    }

    private func check(_ text: String, _ seed: UInt64) -> Int {
        let masked = Masked(text)
        XCTAssertEqual(masked.restore(masked.shown), text, "seed \(seed)")
        // Covered where it stands, not only somewhere.
        let shown = Self.withoutMarks(masked.shown, of: text, masked.count)
        let secrets = Before.secrets(text)
        for secret in secrets {
            let was = text.components(separatedBy: secret).count, now = shown.components(separatedBy: secret).count
            XCTAssertLessThan(now, was, "seed \(seed): '\(secret)' of \(text.debugDescription) is in \(masked.shown.debugDescription)")
        }
        return secrets.count
    }

    /// Whatever was hidden before is hidden now, and what is hidden comes back.
    ///   MASK_SEED=12   the texts of one run again
    func testNothingIsShownThatWasHiddenBefore() {
        let seed = ProcessInfo.processInfo.environment["MASK_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 1...UInt64.max / 2)
        var random = Seed(state: seed), seen = 0
        for _ in 0..<20000 {
            let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            seen += check(text, seed)
        }
        XCTAssertGreaterThan(seen, 500, "the texts have secrets in them, seed \(seed)")
    }

    /// 55. The mark of the app in a text, right after a word that says secret.
    func testAMarkInTheTextIsNoSecretOfAnyone() {
        for text in ["token==⟦secret 1⟧", "password: =⟦secret 1⟧ and token=x1!aaaa", "secret==⟦secret* ", "token==⟦secret 1⟧token==⟦secret* 2⟧"] { _ = check(text, 0) }
    }

    private struct Seed: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testProseIsNotHidden() {
        for plain in ["Token: the one in 1Password", "The secret is out", "token=$TOKEN", "commit 4011c663", "skip-ahead-and-go-on-from-here", "a.b-c_d", "passwords are hard", "https://host:8080/x@y"] {
            XCTAssertEqual(Masked.text(plain), plain)
        }
    }

    /// The time of this thread, so other work on the Mac does not count.
    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    /// Texts made to be slow: 0.2 s for a megabyte, whatever is in it.
    func testNoTextIsSlow() {
        let megabyte = 1 << 20
        var all = [
            "token", "password: ", "sk-", "a", "eyJ", "://", "Bearer ", "a.b-c_", "eyJ-", "eyJ-eyJ_", "eyJaaaaaaaaaaaa.", "token=", "token:", "token:a", "secret is ", "-----BEGIN ",
            "-----BEGIN PRIVATE KEY-----", "-----BEGIN A", "-----END ", "⟦secret ", "⟦secret", "password\"", "://a:", "://a:b", "a:b@", "x://y:z@", "é", "🚀", "\u{2003}", "api_", "credentials",
            "token:[", "token:(", "token:{\"value", "password=\\\"", "password=\"", "password='", "<password>", "<password><b>", "password(", "password (a", "token: <", "token=$", "token: a<", "token: a(", "--token ", "set -x token ", "login token ", "login ",
            "curl -u ", "curl -u a:", "authorization: ", "authorization: a ", "bearer ", "bearer:", "-----END ", "-----END PRIVATE KEY-----", "aaaaaaaaaaaaaaaaaaaaaaaa\n-----END PRIVATE KEY-----", "Private-Lines: 1\n",
            "://a@", "://@@@@@@", "://a:b/", "://a:b/@", ":\\/\\/a:b@", "?key=", "&sig=a", "hooks.slack.com/services/", "glpat-", "xapp-", "pypi-", "SG.", "hvs.", "sk-", "eyJ..", "\u{1b}[", "\u{1b}[31m", "\u{200B}token:", "password:\n", "password: |\n",
            "password \"value", "password\",\"value\":\"", "пароль: ", "token: \"a", "token is ", "token:is now ", "password;", "password=a;", "|password|", "token   ", "Some(\"", "password=Some(", "a.b.c(", "token: a.b.c(",
            "ghp_abcdefghijklmnopqrst ", "token: x1!aaaa ", "(", "token=aaaaa", "ſ", "- ", "eyJ.",
        ].map { String(repeating: $0, count: megabyte / $0.utf8.count) }
        all.append((1...1400).map { "⟦secret" + String(repeating: "*", count: $0) + " " }.joined())
        all.append("token=" + String(repeating: "a", count: megabyte))
        all.append(String(repeating: "token:", count: megabyte / 12) + String(repeating: " ", count: megabyte / 2))
        // An unoptimized build is slower by about ten times.
        #if DEBUG
        let limit = 15.0
        #else
        let limit = 0.2
        #endif
        var slowest = (0.0, "")
        for text in all {
            let began = Self.now()
            let masked = Masked(text)
            let took = (Self.now() - began) / (Double(text.utf8.count) / Double(megabyte))
            if took > slowest.0 { slowest = (took, String(text.prefix(24))) }
            XCTAssertLessThan(took, limit, text.prefix(24).debugDescription)
            let back = Self.now()
            XCTAssertEqual(masked.restore(masked.shown), text)
            XCTAssertLessThan(Self.now() - back, 5, text.prefix(24).debugDescription)
        }
        print("slowest mask \(slowest.0) s a megabyte, \(slowest.1.debugDescription)")
    }

    /// 55. A name that says secret may itself stand where a value is looked for. What
    /// comes after it is the secret.
    func testANameIsNotTakenForTheSecretAfterIt() {
        for text in [
            "The secret is api_key= hunter2x!9", "secret is auth_token= hunter2x!9", "credentials: API_KEY: hunter2x!9 done", "password: my_token: hunter2x!9", "secret=private_key: hunter2x!9",
            "token is x1_secret= hunter2x!9",
        ] {
            let masked = Masked(text)
            XCTAssertFalse(masked.shown.contains("hunter2x!9"), masked.shown)
            XCTAssertEqual(masked.restore(masked.shown), text)
        }
    }

    private struct Case: Decodable { var kind: String, text: String, want: String, secret: String? }

    /// One list for the app and for the runtime, see tests/fixtures/mask-cases.jsonl.
    ///   MASK_LIST=1   prints what is not as it should be
    func testTheListOfBothMasks() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tests/fixtures/mask-cases.jsonl")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 400, "a list that was not found must not pass")
        var wrong: [String] = [], counts: [String: Int] = [:]
        for line in lines {
            let item = try JSONDecoder().decode(Case.self, from: Data(line.utf8)), masked = Masked(item.text)
            XCTAssertEqual(masked.restore(masked.shown), item.text, item.kind)
            counts[item.want, default: 0] += 1
            switch item.want {
            case "shown": if masked.shown != item.text { wrong.append("hides \(item.text.debugDescription) -> \(masked.shown.debugDescription)") }
            case "hidden":
                let secret = Array(try XCTUnwrap(item.secret)), run = min(6, secret.count)
                // The mark of the app has a word of its own.
                let shown = Self.withoutMarks(masked.shown, of: item.text, masked.count)
                if (0...(secret.count - run)).contains(where: { shown.contains(String(secret[$0..<$0 + run])) }) {
                    wrong.append("shows \(item.kind): \(item.text.debugDescription) -> \(masked.shown.debugDescription)")
                }
            default: XCTAssertEqual(item.want, "either")
            }
        }
        XCTAssertGreaterThan(counts["hidden", default: 0], 250)
        XCTAssertGreaterThan(counts["shown", default: 0], 80)
        XCTAssertEqual(wrong.count, 0, "\(wrong.count) of \(lines.count)\n" + wrong.joined(separator: "\n"))
    }
}
