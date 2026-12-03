@testable import OrchestratorCore
import XCTest

/// A long transcript is opened from its end, and what is added later still arrives.
final class TailWindowTests: XCTestCase {
    func line(_ index: Int, pad: Int = 0) -> String {
        let text = "message \(index)" + String(repeating: " ", count: pad)
        let object: [String: Any] = ["type": "user", "uuid": "u\(index)", "message": ["role": "user", "content": text]]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! + "\n"
    }

    func testALargeFileOpensWithItsLastMessagesAndKeepsGrowing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(getpid()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        // About 10 MB, more than the first window.
        var text = ""
        for index in 0..<2500 { text += line(index, pad: 4000) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        let tail = ConversationTail(url: url)
        tail.read()
        XCTAssertEqual(tail.conversation.messages.last?.text, "message 2499")
        XCTAssertGreaterThanOrEqual(tail.conversation.messages.count, ConversationTail.enough)
        // Lines that come later are read, once.
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data(line(2500).utf8))
        try handle.close()
        tail.read()
        XCTAssertEqual(tail.conversation.messages.suffix(2).map(\.text), ["message 2499", "message 2500"])
    }

    func testASmallFileIsReadWhole() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("small-\(getpid()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try (0..<5).map { line($0) }.joined().write(to: url, atomically: true, encoding: .utf8)
        let tail = ConversationTail(url: url)
        tail.read()
        XCTAssertEqual(tail.conversation.messages.map(\.text), (0..<5).map { "message \($0)" })
    }
}
