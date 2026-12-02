import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What the app checks before a key goes to a program that asks something, where the
/// key would be an answer of nobody.
@MainActor
final class GuardTests: XCTestCase {
    /// A runtime's API: a line of JSON in, a line out, and what was asked is kept.
    private final class Api: @unchecked Sendable {
        let directory = "/tmp/ga\(UUID().uuidString.prefix(6))"
        private let lock = NSLock()
        private var _calls: [(method: String, params: [String: Any])] = []
        private var _status = "working"
        private let listener: Int32
        var calls: [(method: String, params: [String: Any])] { lock.withLock { _calls } }
        var status: String {
            get { lock.withLock { _status } }
            set { lock.withLock { _status = newValue } }
        }
        var location: RuntimeLocation { RuntimeLocation(directory: URL(fileURLWithPath: directory)) }

        init() {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let path = RuntimeLocation(directory: URL(fileURLWithPath: directory)).apiSocket
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            listen(listener, 8)
            let made = listener
            Thread { [self] in
                while true {
                    let client = accept(made, nil, nil)
                    guard client >= 0 else { return }
                    var on: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    Thread { [self] in serve(client) }.start()
                }
            }.start()
        }

        private func serve(_ client: Int32) {
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer[0..<count])
                while let end = data.firstIndex(of: 10) {
                    let line = data[data.startIndex..<end]
                    data = Data(data[(end + 1)...])
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let method = object["method"] as? String else { continue }
                    let status = lock.withLock { () -> String in
                        _calls.append((method, object["params"] as? [String: Any] ?? [:]))
                        return _status
                    }
                    let agent: [String: Any] = ["pane_id": "w1:p2", "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": status, "state_change_seq": 1, "revision": 1, "launch_pending": false]
                    let snapshot: [String: Any] = ["version": "1", "protocol": 22, "workspaces": [], "tabs": [], "panes": [], "agents": status == "gone" ? [] : [agent]]
                    let result: [String: Any] = method == "session.snapshot" ? ["snapshot": snapshot] : method == "orchestration.history" ? ["entries": []] : [:]
                    guard var reply = try? JSONSerialization.data(withJSONObject: ["id": object["id"] ?? "", "result": result]) else { continue }
                    reply.append(10)
                    _ = reply.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
                }
            }
            Darwin.close(client)
        }

        func stop() {
            shutdown(listener, SHUT_RDWR)
            Darwin.close(listener)
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    private func row() throws -> AgentRow { AgentRow(id: "w1:p2", name: "tests", state: .working, since: Date()) }

    /// 121. Stop sends Escape to an agent that works now, and to no other. One that asks
    /// would take it as its answer. The row may be of a moment ago, so it is asked anew.
    func testStopSendsNothingToOneThatAsks() async throws {
        for (status, isSent) in [("blocked", false), ("idle", false), ("done", false), ("unknown", false), ("gone", false), ("working", true)] {
            let api = Api()
            defer { api.stop() }
            api.status = status
            let store = SessionStore(location: api.location, launcher: ServerLauncher(binary: nil))
            await store.interrupt(try row())
            let sent = api.calls.filter { $0.method != "session.snapshot" && $0.method != "orchestration.history" && $0.method != "pane.read" && $0.method != "task.list" && !$0.method.hasPrefix("events.") }
            XCTAssertTrue(api.calls.contains { $0.method == "session.snapshot" }, "it looks first, \(status)")
            if isSent {
                XCTAssertEqual(sent.map(\.method), ["pane.send_keys"], status)
                XCTAssertEqual(sent.first?.params["pane_id"] as? String, "w1:p2")
                XCTAssertEqual(sent.first?.params["keys"] as? [String], ["esc"])
                XCTAssertNil(store.answerProblem)
            } else {
                XCTAssertEqual(sent.map(\.method), [], "\(status): a key was sent")
                XCTAssertEqual(store.answerProblem, "tests is not working any more, so nothing was sent.", status)
            }
            store.stop()
        }
        // Nobody there to ask is no yes.
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent")), launcher: ServerLauncher(binary: nil))
        await store.interrupt(try row())
        XCTAssertNotNil(store.answerProblem)
    }

    /// 122. Neither Escape nor Shift Tab of the bar reaches the orchestrator while it asks
    /// something itself. Escape does while it works.
    func testTheBarsKeysDoNotAnswerTheOrchestrator() throws {
        let server = InputTests.FakeServer()
        defer { server.stop() }
        let location = RuntimeLocation(directory: URL(fileURLWithPath: server.directory))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.masterID = "w1:p1"
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "breaker")!, messages: PictureTests.messages())
        defer { pool.closeAll() }
        func state(_ state: AgentState) { store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: state) }
        state(.working)
        _ = pool.host("w1:p1")
        func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return done()
        }
        XCTAssertTrue(wait(5) { server.tags.contains(8) && pool.existing("w1:p1")?.connected == true })
        // One that asks takes nothing, by either way.
        state(.blocked)
        model.escape()
        model.keyToOrchestrator("\u{1b}")
        model.keyToOrchestrator("\u{1b}[Z")
        XCTAssertFalse(wait(0.4) { !server.input.isEmpty }, "a question was answered")
        // Escape does nothing where there is nothing to stop.
        for rest in [AgentState.done, .unknown, .idle] {
            state(rest)
            model.escape()
        }
        XCTAssertFalse(wait(0.4) { !server.input.isEmpty })
        model.keyToOrchestrator("\u{1b}[Z")
        XCTAssertTrue(wait(3) { server.input == Data("\u{1b}[Z".utf8) }, "its modes can be changed at rest")
        state(.working)
        model.escape()
        XCTAssertTrue(wait(3) { server.input == Data("\u{1b}[Z\u{1b}".utf8) }, "a turn is stopped")
        // Nothing else goes by this way.
        for key in ["1", "\r", "y", "\u{1b}[A", ""] { model.keyToOrchestrator(key) }
        XCTAssertFalse(wait(0.4) { server.input != Data("\u{1b}[Z\u{1b}".utf8) })
    }
}
