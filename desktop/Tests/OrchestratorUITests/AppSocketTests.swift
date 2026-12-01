import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The app's own socket: what it lets in, and what it does with it.
final class AppSocketTests: XCTestCase {
    private var directory = ""

    override func setUp() {
        directory = "/tmp/as\(UUID().uuidString.prefix(6))"
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: directory) }

    private var path: String { directory + "/orchestrator-app.sock" }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _asks: [AppSocket.Ask] = [], _pids: [pid_t] = [], _refused = 0
        var asks: [AppSocket.Ask] { lock.withLock { _asks } }
        var pids: [pid_t] { lock.withLock { _pids } }
        var refused: Int { lock.withLock { _refused } }
        func ask(_ ask: AppSocket.Ask) { lock.withLock { _asks.append(ask) } }
        func judge(_ pid: pid_t) { lock.withLock { _pids.append(pid) } }
        func refuse() { lock.withLock { _refused += 1 } }
    }

    private func made(_ seen: Seen, master: Bool) -> AppSocket {
        AppSocket(
            path: path, judge: { seen.judge($0); return master },
            show: { seen.ask($0); return .shown(page: $0.page ?? "orchestrator", found: $0.name != "gone") },
            refused: { seen.refuse() })
    }

    private func send(_ text: String, end: Bool = true) -> [String: Any]? {
        guard let socket = try? UnixSocket.connect(path: path) else { return nil }
        socket.setTimeout(read: 5, write: 2)
        try? socket.write(Data((text + (end ? "\n" : "")).utf8))
        var data = Data()
        while !data.contains(0x0A), let more = try? socket.read(), !more.isEmpty { data.append(more) }
        return (try? JSONSerialization.jsonObject(with: data.prefix { $0 != 0x0A })) as? [String: Any]
    }

    private let ask = #"{"id":"cli:ui:show","method":"ui.show","params":{"view":"settings","page":"memories","name":"x","new":1}}"#

    func testTheOrchestratorIsShownAPage() {
        let seen = Seen(), socket = made(seen, master: true)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        let answer = send(ask)
        XCTAssertEqual(answer?["id"] as? String, "cli:ui:show")
        let result = answer?["result"] as? [String: Any]
        XCTAssertEqual(result?["type"] as? String, "ui_shown")
        XCTAssertEqual(result?["page"] as? String, "memories")
        XCTAssertEqual(result?["found"] as? Bool, true)
        XCTAssertEqual(seen.asks, [AppSocket.Ask(page: "memories", name: "x")])
        // The kernel's number for who asks, not one that was sent.
        XCTAssertEqual(seen.pids, [getpid()])
        var info = stat()
        XCTAssertEqual(lstat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testAnyoneElseIsRefusedWhateverTheySay() {
        let seen = Seen(), socket = made(seen, master: false)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        for text in [ask, #"{"id":"x","method":"ui.show","pid":1,"caller_pid":1,"params":{"view":"settings","role":"orchestrator"}}"#, "{", "[]"] {
            XCTAssertEqual((send(text)?["error"] as? [String: Any])?["code"] as? String, "not_master", text)
        }
        XCTAssertEqual(seen.asks, [])
        XCTAssertEqual(seen.refused, 4)
    }

    func testWhatItDoesNotKnowIsUnsupported() {
        let seen = Seen(), socket = made(seen, master: true)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        let long = String(repeating: "a", count: 300)
        for text in [
            #"{"id":"1","method":"ui.write","params":{"view":"settings"}}"#, #"{"id":"1","method":"ui.show","params":{"view":"disk"}}"#,
            #"{"id":"1","method":"ui.show"}"#, "{", #"{"id":"1","method":"ui.show","params":{"view":"settings","page":7}}"#,
            #"{"id":"1","method":"ui.show","params":{"view":"settings","page":""}}"#,
            #"{"id":"1","method":"ui.show","params":{"view":"settings","name":"\#(long)"}}"#,
            #"{"id":"1","method":"ui.show","params":{"view":"settings","name":"a\u001b[31m"}}"#,
        ] { XCTAssertEqual((send(text)?["error"] as? [String: Any])?["code"] as? String, "unsupported", text) }
        XCTAssertEqual(seen.asks, [])
        XCTAssertNil(send(String(repeating: "a", count: 200_000)), "too long is cut off")
        XCTAssertNil(send("no line end", end: false), "and who never ends is not waited for")
        XCTAssertNotNil(send(ask), "it still answers")
    }

    func testOnlyALeftOverSocketIsReplaced() throws {
        let first = made(Seen(), master: true), second = made(Seen(), master: true)
        XCTAssertTrue(first.start())
        XCTAssertFalse(second.start(), "another app has it")
        XCTAssertNotNil(send(ask))
        first.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        // Left over by one that was killed.
        let dead = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(dead, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        Darwin.close(dead)
        XCTAssertTrue(second.start())
        second.stop()
        // A file of that name is not ours to remove.
        try Data("mine".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertFalse(second.start())
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "mine")
    }

    func testNothingIsMadeBesideAWatchedRuntime() {
        let place = URL(fileURLWithPath: directory)
        XCTAssertNil(AppSocket.path(for: RuntimeLocation(directory: place, usesOldNames: true)))
        XCTAssertEqual(AppSocket.path(for: RuntimeLocation(directory: place)), path)
    }
}
