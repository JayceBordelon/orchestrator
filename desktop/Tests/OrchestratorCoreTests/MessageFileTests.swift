import XCTest

@testable import OrchestratorCore

final class MessageFileTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("message-\(UUID().uuidString)")
    private var path: String { folder.appendingPathComponent("message.json").path }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testWhatIsWrittenComesBackAndOnlyItsPersonCanReadIt() throws {
        let file = MessageFile(directory: folder)
        XCTAssertTrue(file.load().isEmpty)
        for text in ["half a tho", "half a thought, 日本語 👩‍👩‍👧"] {
            try file.save(.init(draft: text, queue: ["first", "second"]))
            XCTAssertEqual(file.load(), .init(draft: text, queue: ["first", "second"]))
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
        }
    }

    func testNothingStaysWhenAllIsSent() throws {
        let file = MessageFile(directory: folder)
        try file.save(.init(draft: "x"))
        try file.save(.init())
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        try file.save(.init())
    }

    func testABrokenFileIsNoMessage() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertTrue(MessageFile(directory: folder).load().isEmpty)
    }
}
