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

    /// All of a program is shown, in its own cells, whatever the window's size.
    @MainActor
    func testAWatchedProgramIsShownWhole() {
        for (columns, rows) in [(119, 40), (80, 24), (220, 60)] { for size in [CGSize(width: 1180, height: 800), CGSize(width: 700, height: 420), CGSize(width: 2560, height: 1400)] {
            let host = TerminalHost(paneID: "w1:p1", location: old, isMaster: true, metal: false)
            host.watched = (columns, rows)
            host.frame = NSRect(origin: .zero, size: size)
            for _ in 0..<3 {
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
            }
            let terminal = host.screen.getTerminal()
            XCTAssertEqual([terminal.cols, terminal.rows], [columns, rows], "\(size)")
            if columns < 200 || size.width > 1000 {
                XCTAssertLessThanOrEqual(host.screen.frame.maxX, size.width + 2, "\(columns) in \(size)")
                XCTAssertLessThanOrEqual(host.screen.frame.maxY, size.height + 2, "\(rows) in \(size)")
            }
        } }
    }
}
