import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// Finding a text in the files of a project, by reading them and with ripgrep.
final class TextSearchTests: XCTestCase {
    private func project() throws -> (String, [String]) {
        let made = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("search-\(UUID().uuidString.prefix(8))")
        let files = [
            "src/cart.ts": "import { Item } from \"./types\";\n\nexport function total(items: Item[]) {\n  return subtotal(items);\n}\n",
            "src/api/checkout.ts": "import { total } from \"../cart\";\nconst amount = total(cart.items);\n",
            "README.md": "# Shop\n\nThe Total is what you pay.\n",
            "docs/long.md": "x " + String(repeating: "word ", count: 200) + "needle at the end\n",
            "many.txt": (1...50).map { "line \($0) with total" }.joined(separator: "\n") + "\n",
        ]
        for (name, text) in files {
            let url = made.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try Data([0, 1, 2, 0x74, 0x6F, 0x74, 0x61, 0x6C]).write(to: made.appendingPathComponent("blob.bin"))
        return (PathKey.canonical(made.path), Array(files.keys) + ["blob.bin"])
    }

    private func judge(_ story: Story, _ name: String, _ search: (String) -> [TextSearch.Hit]) {
        story.when("\(name): total is looked for")
        let hits = search("total")
        let places = hits.map { "\($0.path):\($0.line)" }
        story.expect(places.filter { !$0.hasPrefix("many.txt") }, ["README.md:3", "src/api/checkout.ts:1", "src/api/checkout.ts:2", "src/cart.ts:3", "src/cart.ts:4"],
            "\(name): every line that has it, in the order of the files, also where it is written Total")
        story.expect(places.filter { $0.hasPrefix("many.txt") }.count, 20, "\(name): a file with 50 such lines gives its first 20, so one file does not fill the list")
        story.expect(hits.first { $0.path == "src/cart.ts" }?.text ?? "", "export function total(items: Item[]) {", "\(name): the line is given as it is, without the space around it")
        story.expect(hits.contains { $0.path == "blob.bin" }, false, "\(name): a file that is no text is not looked into")
        story.when("\(name): Total with a capital is looked for")
        story.expect(search("Total").map { "\($0.path):\($0.line)" }, ["README.md:3"], "\(name): a capital in the query counts, so only the line with Total is found")
        story.expect(search("no such text anywhere").count, 0, "\(name): a text that is in no file finds nothing")
        story.expect(search("  ").count, 0, "\(name): an empty query finds nothing")
        let long = search("needle").first?.text ?? ""
        story.expect(long.count <= 260, "\(name): a very long line is cut", actual: "\(long.count) characters")
    }

    func testTheFilesAreReadWhereRipgrepIsNotInstalled() throws {
        let story = Story()
        let (root, files) = try project()
        story.given("a project of five text files and one that is no text, and no ripgrep")
        judge(story, "reading the files") { TextSearch.search($0, root: root, files: files, ripgrep: nil) }
        story.expect(TextSearch.search("total", root: root, files: files, limit: 3, ripgrep: nil).count, 3, "the list ends at its limit")
    }

    func testRipgrepGivesTheSameAnswerWhereItIsInstalled() throws {
        let story = Story()
        guard let ripgrep = TextSearch.ripgrep else {
            story.note("ripgrep is not installed on this Mac (looked at \(TextSearch.places)), so only the search that reads the files runs here")
            throw XCTSkip("ripgrep is not installed")
        }
        let (root, files) = try project()
        story.given("the same project, and ripgrep at \(ripgrep)")
        judge(story, "with ripgrep") { TextSearch.search($0, root: root, files: files, ripgrep: ripgrep) }
    }
}
