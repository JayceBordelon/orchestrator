import XCTest

/// No source may name a color, font, radius, stroke or duration of its own.
final class ThemeTests: XCTestCase {
    func testOnlyTokensNameDesignValues() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        // The backdrops of the test hooks are not part of the app's look.
        let free = ["Tokens.swift", "TestHooks.swift"]
        let raw = [
            "0x[0-9A-Fa-f]{6}\\b", "Color\\.(white|black|red|blue|green|orange|yellow|purple|pink|gray|teal|cyan|mint|indigo|accentColor|primary|secondary)\\b",
            "[(:,\\[=?] *\\.(white|black|red|blue|green|orange|yellow|purple|pink|gray|teal|cyan|mint|indigo)\\b",
            "NSColor\\.\\w", "\\.system\\(size", "cornerRadius: [0-9]", "lineWidth: [0-9]", "duration: [0-9]", "#colorLiteral",
        ].map { try! NSRegularExpression(pattern: $0) }
        var found: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        for case let file as URL in files where file.pathExtension == "swift" && !free.contains(file.lastPathComponent) {
            for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                let range = NSRange(code.startIndex..., in: code)
                if raw.contains(where: { $0.firstMatch(in: code, range: range) != nil }) {
                    found.append("\(file.lastPathComponent):\(number + 1) \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(found, [], "not a token")
    }
}
