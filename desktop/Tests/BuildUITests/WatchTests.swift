import XCTest

@testable import BuildCore
@testable import BuildUI

/// A runtime from before the rename is only looked at.
final class WatchTests: XCTestCase {
    private let old = RuntimeLocation(directory: URL(fileURLWithPath: "/tmp/none-\(getpid())"), usesOldNames: true)

    func testOnlyAnOldRuntimeIsWatched() {
        XCTAssertTrue(old.isWatched)
        XCTAssertFalse(RuntimeLocation(directory: old.directory).isWatched)
    }

    func testOnlyReadsGoToIt() {
        let api = ApiClient(location: old)
        for method in ["agent.prompt", "agent.answer", "pane.send_text", "pane.send_keys", "pane.split", "pane.close", "server.stop"] {
            XCTAssertThrowsError(try api.callBlocking(method)) { XCTAssertEqual(($0 as? ApiFailure)?.code, "watching", method) }
        }
        for method in ["session.snapshot", "orchestration.history", "pane.read"] {
            XCTAssertThrowsError(try api.callBlocking(method)) { XCTAssertNotNil($0 as? WireError, method) }
        }
    }

    func testItIsNotStarted() async {
        let outcome = await ServerLauncher(binary: URL(fileURLWithPath: "/usr/bin/false")).start(location: old)
        guard case let .failed(why) = outcome else { return XCTFail("started") }
        XCTAssertTrue(why.contains("watches"), why)
    }

    /// The real stream against a server that writes down what it is told.
    func testItsTerminalsAreObservedAndGetNoKeys() throws {
        for watched in [true, false] {
            let server = InputTests.FakeServer(socket: watched ? "build-client.sock" : "orchestrator-client.sock")
            defer { server.stop() }
            let location = RuntimeLocation(directory: URL(fileURLWithPath: server.directory), usesOldNames: watched)
            let stream = TerminalStream(
                location: location, target: "w1:p1", size: TerminalSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16),
                keepsInput: true) { _ in }
            stream.start()
            Thread.sleep(forTimeInterval: 0.5)
            stream.input(Data("typed".utf8))
            stream.send(.scroll(up: true, lines: 1, column: nil, row: nil, modifiers: 0))
            stream.resize(TerminalSize(cols: 90, rows: 24, cellWidth: 8, cellHeight: 16))
            Thread.sleep(forTimeInterval: 0.5)
            stream.close()
            // 7 observes, 8 takes control, 1 is keys, 6 scrolls, 3 is a size.
            XCTAssertEqual(server.tags.contains(7), watched)
            XCTAssertEqual(server.tags.contains(8), !watched)
            XCTAssertEqual(server.tags.contains(1), !watched)
            XCTAssertEqual(server.tags.contains(6), !watched)
            XCTAssertTrue(server.tags.contains(3))
            XCTAssertEqual(server.input, watched ? Data() : Data("typed".utf8))
        }
    }
}
