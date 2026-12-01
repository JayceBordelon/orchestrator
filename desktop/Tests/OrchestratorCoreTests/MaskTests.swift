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

    /// Whatever was hidden before is hidden now, and what is hidden comes back.
    func testNothingIsShownThatWasHiddenBefore() {
        var random = SystemRandomNumberGenerator(), seen = 0
        for _ in 0..<20000 {
            let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            let masked = Masked(text)
            XCTAssertEqual(masked.restore(masked.shown), text)
            // Covered where it stands, not only somewhere.
            let shown = masked.shown
            for secret in Before.secrets(text) {
                seen += 1
                let was = text.components(separatedBy: secret).count, now = shown.components(separatedBy: secret).count
                XCTAssertLessThan(now, was, "'\(secret)' of \(text.debugDescription) is in \(shown.debugDescription)")
            }
        }
        XCTAssertGreaterThan(seen, 500, "the texts have secrets in them")
    }

    func testProseIsNotHidden() {
        for plain in ["Token: the one in 1Password", "The secret is out", "token=$TOKEN", "commit 4011c663", "skip-ahead-and-go-on-from-here", "a.b-c_d", "passwords are hard", "https://host:8080/x@y"] {
            XCTAssertEqual(Masked.text(plain), plain)
        }
    }

    /// Texts made to be slow: 0.2 s for a megabyte, whatever is in it.
    func testNoTextIsSlow() {
        let megabyte = 1 << 20
        var all = [
            "token", "password: ", "sk-", "a", "eyJ", "://", "Bearer ", "a.b-c_", "eyJ-", "eyJ-eyJ_", "eyJaaaaaaaaaaaa.", "token=", "token:", "token:a", "secret is ", "-----BEGIN ",
            "-----BEGIN PRIVATE KEY-----", "-----BEGIN A", "-----END ", "⟦secret ", "⟦secret", "password\"", "://a:", "://a:b", "a:b@", "x://y:z@", "é", "🚀", "\u{2003}", "api_", "credentials",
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
            let began = Date()
            let masked = Masked(text)
            let took = Date().timeIntervalSince(began) / (Double(text.utf8.count) / Double(megabyte))
            if took > slowest.0 { slowest = (took, String(text.prefix(24))) }
            XCTAssertLessThan(took, limit, text.prefix(24).debugDescription)
            let back = Date()
            XCTAssertEqual(masked.restore(masked.shown), text)
            XCTAssertLessThan(Date().timeIntervalSince(back), 5, text.prefix(24).debugDescription)
        }
        print("slowest mask \(slowest.0) s a megabyte, \(slowest.1.debugDescription)")
    }
}
