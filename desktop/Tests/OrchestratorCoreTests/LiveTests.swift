import Darwin
import XCTest

@testable import OrchestratorCore

/// Against a real server of its own, started by `scripts/dev-runtime` in a
/// home of its own. Skipped when there is no debug binary to start.
final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

final class LiveTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let home = "/tmp/build-live-\(getpid())"
    nonisolated(unsafe) static var server: Process?

    static var script: String { root.appendingPathComponent("desktop/scripts/dev-runtime").path }
    static var location: RuntimeLocation {
        RuntimeLocation(directory: URL(fileURLWithPath: home + "/.config/orchestrator-dev"))
    }
    static var environment: [String: String] {
        ["DEV_HOME": home, "HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: script)
        process.arguments = arguments
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    static func startServer() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: script)
        process.arguments = ["serve"]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        server = process
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            if (try? ApiClient(location: location).callBlocking("ping")) != nil { return }
            usleep(50_000)
        }
        throw XCTSkip("the test server did not start")
    }

    override class func setUp() {
        super.setUp()
        guard FileManager.default.isExecutableFile(
            atPath: root.appendingPathComponent("target/gate/release/orchestrator").path) else { return }
        try? startServer()
    }

    override class func tearDown() {
        if let server, server.isRunning {
            kill(server.processIdentifier, SIGTERM)
            usleep(800_000)
            if server.isRunning { kill(server.processIdentifier, SIGKILL) }
        }
        try? FileManager.default.removeItem(atPath: home)
        super.tearDown()
    }

    override func setUpWithError() throws {
        try XCTSkipIf(Self.server == nil, "no debug binary, see scripts/dev-runtime")
    }

    let api = ApiClient(location: LiveTests.location)

    func call(_ method: String, _ params: JSONValue = [:]) throws -> JSONValue {
        try JSONSerialization.jsonObject(with: api.callBlocking(method, params)) as? JSONValue ?? [:]
    }

    func newPane(_ command: String? = nil) throws -> String {
        let made = try call("workspace.create", ["cwd": "/tmp"])
        let pane = (made["root_pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(700_000)
        if let command {
            _ = try call("pane.send_input", ["pane_id": pane, "text": command, "keys": ["enter"]])
            usleep(500_000)
        }
        return pane
    }

    func text(_ pane: String) throws -> String {
        let read = try call("pane.read", ["pane_id": pane, "source": "detection", "format": "text"])
        return (read["read"] as? JSONValue)?["text"] as? String ?? ""
    }

    func until(_ what: String, _ seconds: Double = 15, _ done: () throws -> Bool) rethrows {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try done() { return }
            usleep(20_000)
        }
        XCTFail("timed out: \(what)")
    }

    final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _frames = 0, _bytes = 0, _connected = 0, _disconnected = 0, _full = 0
        private var _ended: [String?] = []
        let frame = DispatchSemaphore(value: 0)
        var frames: Int { lock.withLock { _frames } }
        var full: Int { lock.withLock { _full } }
        var bytes: Int { lock.withLock { _bytes } }
        var connected: Int { lock.withLock { _connected } }
        var disconnected: Int { lock.withLock { _disconnected } }
        var ended: Int { lock.withLock { _ended.count } }

        func take(_ events: [TerminalStream.Event]) {
            for event in events {
                lock.lock()
                var signal = false
                switch event {
                case let .frame(full, data):
                    _frames += 1
                    if full { _full += 1 }
                    _bytes += data.count
                    signal = true
                case .connected: _connected += 1
                case .disconnected: _disconnected += 1
                case let .ended(reason): _ended.append(reason)
                default: break
                }
                lock.unlock()
                if signal { frame.signal() }
            }
        }
    }

    func stream(_ pane: String, keeps: Bool = true) -> (TerminalStream, Probe) {
        let probe = Probe()
        let stream = TerminalStream(
            location: Self.location, target: pane,
            size: TerminalSize(cols: 120, rows: 40, cellWidth: 16, cellHeight: 32), keepsInput: keeps
        ) { probe.take($0) }
        stream.start()
        until("the first frame") { probe.frames > 0 }
        return (stream, probe)
    }

    func testTypingLatency() throws {
        let pane = try newPane("cat")
        let (stream, probe) = stream(pane)
        defer { stream.close() }
        usleep(300_000)
        var times: [Double] = []
        for index in 0..<200 {
            while probe.frame.wait(timeout: .now()) == .success {}
            let start = CFAbsoluteTimeGetCurrent()
            stream.input(Data([UInt8(97 + index % 26)]))
            XCTAssertEqual(probe.frame.wait(timeout: .now() + 2), .success)
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            usleep(30_000)
        }
        let sorted = times.sorted()
        print(String(
            format: "MEASURED key to frame: p50 %.2f ms, p95 %.2f ms, max %.2f ms", sorted[100],
            sorted[190], sorted[199]))
        XCTAssertLessThan(sorted[100], 20)
    }

    func testAFloodKeepsComingAndEnds() throws {
        let pane = try newPane()
        let (stream, probe) = stream(pane)
        defer { stream.close() }
        let start = Date()
        _ = try call("pane.send_input", [
            "pane_id": pane,
            "text": "perl -e 'for(1..100000){print \"line $_ \".(\"x\" x 60).\"\\n\"} print \"END\".\"MARK\\n\"'",
            "keys": ["enter"],
        ])
        until("the end of the flood", 60) { (try? text(pane).contains("ENDMARK")) == true }
        let seconds = Date().timeIntervalSince(start)
        print(String(
            format: "MEASURED flood: 100000 lines in %.2f s, %.0f lines/s, %d frames, %d KB to the app",
            seconds, 100_000 / seconds, probe.frames, probe.bytes / 1024))
        XCTAssertEqual(probe.disconnected, 0)
        XCTAssertGreaterThan(100_000 / seconds, 10_000)
    }

    func testAHundredResizes() throws {
        let pane = try newPane()
        let (stream, probe) = stream(pane)
        defer { stream.close() }
        for index in 0..<100 {
            stream.resize(TerminalSize(
                cols: UInt16(40 + index % 90), rows: UInt16(10 + index % 40), cellWidth: 16, cellHeight: 32))
            usleep(5_000)
        }
        stream.resize(TerminalSize(cols: 101, rows: 31, cellWidth: 16, cellHeight: 32))
        usleep(500_000)
        _ = try call("pane.send_input", ["pane_id": pane, "text": "stty size", "keys": ["enter"]])
        until("the last size") { (try? text(pane).contains("31 101")) == true }
        XCTAssertEqual(probe.disconnected, 0)
        XCTAssertEqual(probe.ended, 0)
    }

    func testClosedPaneEndsTheStream() throws {
        let pane = try newPane()
        _ = try newPane()
        let (stream, probe) = stream(pane)
        defer { stream.close() }
        _ = try call("pane.close", ["pane_id": pane])
        until("the end") { probe.ended == 1 }
    }

    func testAnAnswerFromOutsideMasterIsRefused() throws {
        let made = try call("workspace.create", ["cwd": "/tmp"])
        let first = (made["root_pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(700_000)
        let split = try call("pane.split", ["target_pane_id": first, "direction": "right", "focus": false])
        let pane = (split["pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(800_000)
        _ = try api.callBlocking(
            "agent.start", ["name": "asker", "kind": "claude", "pane_id": pane], timeout: 40)
        // The launch settles after the call returns.
        until("the agent takes a prompt") {
            (try? call("agent.prompt", ["target": "asker", "text": "ask"])) != nil
        }
        until("the question") {
            ((try? call("agent.get", ["target": "asker"]))?["agent"] as? JSONValue)?["agent_status"] as? String
                == "blocked"
        }
        let screen = try text(pane)
        XCTAssertEqual(Question.detect(screen: screen)?.options.count, 3)
        // This test is no program in master's pane, whatever it says.
        XCTAssertThrowsError(
            try api.callBlocking(
                "agent.answer",
                ["target": pane, "question": "0", "option": "2", "caller_pane_id": first, "caller_pid": 1])
        ) { XCTAssertEqual(($0 as? ApiFailure)?.code, "not_master") }
        usleep(300_000)
        XCTAssertFalse(try text(pane).contains("You chose"))
    }

    /// One setting for every agent, also for one that another agent starts.
    func testBypassingPermissionsIsOneSetting() throws {
        func start(_ name: String, _ arguments: [String] = []) throws -> [String] {
            let pane = try newPane()
            let reply = try api.callBlocking(
                "agent.start", ["name": name, "kind": "claude", "pane_id": pane, "args": arguments], timeout: 40)
            struct Started: Decodable { var argv: [String] }
            return try JSONDecoder().decode(Started.self, from: reply).argv
        }
        let flag = "--dangerously-skip-permissions"
        func set(_ state: String) throws -> String {
            String(decoding: try Self.run(["config", "bypass-permissions"] + (state.isEmpty ? [] : [state])), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        XCTAssertEqual(try set(""), "unset")
        XCTAssertEqual(try start("careful"), ["claude"], "off for a new user")
        XCTAssertEqual(try set("on"), "on")
        defer { _ = try? set("off") }
        XCTAssertEqual(try start("free"), ["claude", flag], "at once, without a restart")
        XCTAssertEqual(try start("planner", ["--permission-mode", "plan"]), ["claude", "--permission-mode", "plan"])
        XCTAssertEqual(try set("off"), "off")
        XCTAssertEqual(try start("again"), ["claude"])
    }

    /// One agent asks another from inside its own pane, and says so to nobody.
    /// The journal names both, by the process the kernel saw.
    func testAnAgentThatAsksAnotherIsSeen() throws {
        let made = try call("workspace.create", ["cwd": "/tmp"])
        let first = (made["root_pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(700_000)
        func start(_ name: String) throws -> String {
            let split = try call("pane.split", ["target_pane_id": first, "direction": "right", "focus": false])
            let pane = (split["pane"] as? JSONValue)?["pane_id"] as? String ?? ""
            usleep(800_000)
            _ = try api.callBlocking("agent.start", ["name": name, "kind": "claude", "pane_id": pane], timeout: 40)
            return pane
        }
        let one = try start("speaker"), two = try start("listener")
        until("the other is ready") {
            let agent = (try? call("agent.get", ["target": "listener"]))?["agent"] as? JSONValue
            return agent?["interactive_ready"] as? Bool == true && agent?["agent_status"] as? String == "idle"
        }
        until("the agent takes a prompt") {
            (try? call("agent.prompt", ["target": "speaker", "text": "tell listener"])) != nil
        }
        var found: JournalEntry?
        until("the message", 20) {
            let api = self.api
            let box = Box<[JournalEntry]>([])
            let done = expectation(description: "history")
            Task {
                box.value = (try? await api.history(after: 0)) ?? []
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            found = box.value.first { $0.kind == .prompted && $0.paneID == two }
            return found != nil
        }
        XCTAssertEqual(found?.fromPaneID, one)
        XCTAssertEqual(found.flatMap { Traffic.pulse($0, master: "none") }?.kind, .message)
    }

    /// Reading back while a program writes: the view stays where it is.
    func testTheViewStaysWhileOutputArrives() throws {
        let pane = try newPane()
        let (stream, _) = stream(pane)
        defer { stream.close() }
        func visible() throws -> [String] {
            let read = try call("pane.read", ["pane_id": pane, "source": "visible", "format": "text"])
            return ((read["read"] as? JSONValue)?["text"] as? String ?? "").components(separatedBy: "\n")
        }
        _ = try call("pane.send_input", [
            "pane_id": pane, "text": "for i in $(seq 300); do echo row$i; done; for i in $(seq 40); do sleep 0.1; echo late$i; done",
            "keys": ["enter"],
        ])
        until("the rows") { (try? text(pane).contains("late3")) == true }
        stream.send(.scroll(up: true, lines: 60, column: 2, row: 2, modifiers: 0))
        usleep(400_000)
        let before = try visible()
        XCTAssertTrue(before.contains { $0.hasPrefix("row") }, "\(before.prefix(3))")
        until("more output", 10) { (try? call("pane.read", ["pane_id": pane, "source": "recent", "lines": 5, "format": "text"]))
            .map { "\($0)".contains("late40") } ?? false }
        XCTAssertEqual(try visible(), before)
    }

    /// The server dies in the middle of output, twice. The stream comes back,
    /// and what was typed in between never reaches the new shell.
    func testServerKilledDuringOutput() throws {
        let pane = try newPane("yes flooding")
        let (stream, probe) = stream(pane)
        defer { stream.close() }
        for round in 1...2 {
            let pid = Self.server!.processIdentifier
            kill(pid, SIGKILL)
            until("the loss is seen") { probe.disconnected == round }
            stream.input(Data("touch \(Self.home)/WRONG\r".utf8))
            Self.server?.waitUntilExit()
            try Self.startServer()
            until("the stream is back", 20) { probe.connected == round + 1 || probe.ended > 0 }
            usleep(800_000)
            XCTAssertFalse(FileManager.default.fileExists(atPath: Self.home + "/WRONG"))
            if probe.ended > 0 { return }
        }
    }
}

/// A socket that lies. No server needed.
final class HostileSocketTests: XCTestCase {
    func testGarbageNeverCrashesAndNeverEndsTheRetries() throws {
        let directory = "/tmp/build-hostile-\(getpid())"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/orchestrator-client.sock"
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        XCTAssertEqual(
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }, 0)
        listen(listener, 8)
        let count = LiveTests.Probe()
        let accepted = DispatchSemaphore(value: 0)
        let welcome = Data([4, 0, 0, 0, 0, 22, 1, 0])
        let attacks: [Data] = [
            Data(), Data([0xFF, 0xFF, 0xFF, 0xFF]), Data([5, 0, 0, 0, 1, 2]),
            Data((0..<4096).map { _ in UInt8.random(in: 0...255) }),
            welcome + Data([1, 0, 0, 0, 255]), welcome + Data([3, 0, 0, 0, 1, 252, 1]),
            welcome + Data([2, 0, 0, 0, 3, 7]),
        ]
        let thread = Thread {
            for attack in attacks {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                _ = attack.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
                usleep(30_000)
                Darwin.close(client)
                accepted.signal()
            }
        }
        thread.start()
        let stream = TerminalStream(
            location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), target: "x",
            size: TerminalSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16), keepsInput: true
        ) { count.take($0) }
        stream.start()
        for index in attacks.indices {
            XCTAssertEqual(accepted.wait(timeout: .now() + 8), .success, "attack \(index)")
        }
        stream.close()
        Darwin.close(listener)
        XCTAssertEqual(count.ended, 0)
    }
}
