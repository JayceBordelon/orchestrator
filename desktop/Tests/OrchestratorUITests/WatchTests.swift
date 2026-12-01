import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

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

/// The runtime is switched to today's names while the app looks at it.
@MainActor
final class MovedRuntimeTests: XCTestCase {
    /// Answers every request with one pane, named after the runtime.
    private final class Runtime: @unchecked Sendable {
        let listener: Int32
        let path: String
        private let lock = NSLock()
        private var _methods: [String] = []
        private var subscriber: Int32 = -1
        var keepsEvents = false
        var methods: [String] { lock.withLock { _methods } }

        init(_ path: String, terminal: String) {
            self.path = path
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            listen(listener, 16)
            Thread { [self] in
                while true {
                    let client = accept(listener, nil, nil)
                    guard client >= 0 else { return }
                    Thread { [self] in answer(client, terminal) }.start()
                }
            }.start()
        }

        private func answer(_ client: Int32, _ terminal: String) {
            var buffer = [UInt8](repeating: 0, count: 65536), data = Data()
            while !data.contains(0x0A) {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0 else { Darwin.close(client); return }
                data.append(contentsOf: buffer[0..<count])
            }
            let method = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["method"] as? String ?? ""
            lock.withLock { _methods.append(method) }
            let reply: String
            switch method {
            case "events.subscribe" where keepsEvents:
                reply = "{\"id\":\"events\",\"result\":{}}\n"
                _ = Array(reply.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
                lock.withLock { subscriber = client }
                return
            case "session.snapshot": reply = MovedRuntimeTests.snapshot(terminal)
            case "orchestration.history": reply = "{\"id\":\"x\",\"result\":{\"entries\":[]}}\n"
            default: reply = "{\"id\":\"x\",\"error\":{\"code\":\"invalid_request\",\"message\":\"no\"}}\n"
            }
            _ = Array(reply.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            Darwin.close(client)
        }

        func event() {
            let client = lock.withLock { subscriber }
            let line = Array("{\"event\":\"pane.updated\",\"data\":{}}\n".utf8)
            _ = line.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
        }

        func stop() {
            shutdown(listener, SHUT_RDWR)
            Darwin.close(listener)
            unlink(path)
        }
    }

    nonisolated static func snapshot(_ terminal: String) -> String {
        var snapshot = EmptySnapshot.empty
        snapshot["version"] = terminal
        let data = try! JSONSerialization.data(withJSONObject: ["id": "x", "result": ["snapshot": snapshot]])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    func testTheAppFindsTheSwitchedRuntimeAndSendsNothingQueued() throws {
        let directory = "/tmp/mv\(getpid())"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let url = URL(fileURLWithPath: directory)
        let resolve: @Sendable () -> RuntimeLocation = { RuntimeLocation.resolve(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": directory], home: directory) }
        let old = Runtime(directory + "/build.sock", terminal: "old")
        let store = SessionStore(location: resolve(), launcher: ServerLauncher(binary: nil), resolve: resolve)
        let pool = TerminalPool(location: store.location, metal: false)
        let model = AppModel(store: store, pool: pool, messages: MessageFile(directory: url.appendingPathComponent("state")))
        model.outbox = ["for the old one", "and this"]
        store.start()
        defer { store.stop() }
        func until(_ what: String, _ done: () -> Bool) {
            let end = Date().addingTimeInterval(8)
            while Date() < end, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            XCTAssertTrue(done(), what)
        }
        until("live on the old one") { store.phase == .live }
        XCTAssertTrue(store.location.isWatched)
        let host = pool.host("w1:p1")
        old.stop()
        let new = Runtime(directory + "/orchestrator.sock", terminal: "new")
        defer { new.stop() }
        until("found the new one") { store.phase == .live && !store.location.usesOldNames }
        XCTAssertFalse(pool.location.isWatched)
        XCTAssertFalse(pool.host("w1:p1") === host, "terminals of the old one are gone")
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "for the old one\n\nand this")
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse((old.methods + new.methods).contains("agent.prompt"))
        pool.closeAll()
    }

    /// 17. At rest hardly anything is asked, and an event still is answered at once.
    func testAtRestTheRuntimeIsHardlyAsked() throws {
        let directory = "/tmp/mp\(getpid())"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let runtime = Runtime(directory + "/orchestrator.sock", terminal: "one")
        runtime.keepsEvents = true
        defer { runtime.stop() }
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        store.start()
        defer { store.stop() }
        let end = Date().addingTimeInterval(5)
        while Date() < end, store.phase != .live { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(store.phase, .live)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let before = runtime.methods.count
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        XCTAssertEqual(runtime.methods.count, before, "\(runtime.methods)")
        runtime.event()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertGreaterThan(runtime.methods.count, before, "an event is answered")
    }

    /// A runtime that only restarts is waited for, where nothing else answers.
    func testARestartIsNotASwitch() throws {
        let directory = "/tmp/mr\(getpid())"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let resolve: @Sendable () -> RuntimeLocation = { RuntimeLocation.resolve(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": directory], home: directory) }
        let first = Runtime(directory + "/build.sock", terminal: "old")
        let store = SessionStore(location: resolve(), launcher: ServerLauncher(binary: nil), resolve: resolve)
        var moves = 0
        store.onMoved = { _ in moves += 1 }
        store.start()
        defer { store.stop() }
        func until(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(8)
            while Date() < end, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            XCTAssertTrue(done())
        }
        until { store.phase == .live }
        first.stop()
        until { store.phase != .live }
        let again = Runtime(directory + "/build.sock", terminal: "old")
        defer { again.stop() }
        until { store.phase == .live }
        XCTAssertEqual(moves, 0)
        XCTAssertTrue(store.location.isWatched)
    }
}

enum EmptySnapshot {
    nonisolated(unsafe) static let empty: [String: Any] = ["version": "0", "protocol": 22, "workspaces": [], "tabs": [], "panes": [], "agents": [], "layouts": []]
}
