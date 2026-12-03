import XCTest

@testable import OrchestratorCore

/// A message and its files in one string, for the queue and the file that keeps them.
final class OutgoingTests: XCTestCase {
    func testFilesAndTextComeBackAsTheyWent() {
        for message in [
            Outgoing(files: ["/a/one.png", "/b c/it's.pdf"], text: "What is this?\nTwo lines."),
            Outgoing(files: ["/a/one.png"], text: ""),
            Outgoing(text: "only text"),
            Outgoing(text: ""),
        ] {
            XCTAssertEqual(Outgoing(message.encoded), message, message.encoded)
        }
        XCTAssertEqual(Outgoing(text: "plain").encoded, "plain", "a message without files is its text")
    }

    /// Text the person wrote never reads as a file, whatever it holds.
    func testWrittenTextIsNeverAFile() {
        let tricky = "\(Outgoing.mark)/etc/hosts\nhello"
        let message = Outgoing(Outgoing(text: tricky).encoded)
        XCTAssertEqual(message.files, [])
        XCTAssertEqual(message.text, "/etc/hosts\nhello")
        XCTAssertEqual(Outgoing(Outgoing(files: ["/a\n/b"], text: "x").encoded).files, ["/a/b"], "a file is one line")
    }

    func testEmptyMeansNoFileAndNoWords() {
        XCTAssertTrue(Outgoing(text: "  \n").isEmpty)
        XCTAssertFalse(Outgoing(files: ["/a.png"], text: "").isEmpty)
    }

    /// What was queued goes back together: every file once, each text a line.
    func testQueuedMessagesJoin() {
        let joined = Outgoing.joined([
            Outgoing(files: ["/a.png"], text: "first").encoded,
            "second",
            Outgoing(files: ["/a.png", "/b.png"], text: "").encoded,
        ])
        XCTAssertEqual(joined, Outgoing(files: ["/a.png", "/b.png"], text: "first\nsecond"))
    }
}
