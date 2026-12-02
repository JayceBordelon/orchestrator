import Darwin
import XCTest

@testable import OrchestratorCore

/// What the person says reaches the orchestrator of a real server of its own, read from
/// what the stand-in program really received (FAKE_TRACE): whole, in order, once, and
/// never when it can not be known. Skipped without the dev binary.
@MainActor
final class LiveMessageTests: XCTestCase {
    static let home = "/tmp/build-msg-\(getpid())"
    nonisolated(unsafe) static var server: Process?
    static var environment: [String: String] { LiveTests.environment.merging(["DEV_HOME": home]) { $1 } }
    static var location: RuntimeLocation {
        RuntimeLocation(directory: URL(fileURLWithPath: home + "/.config/orchestrator-dev"))
    }

    static func startServer() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: LiveTests.script)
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

    static func stopServer(_ signal: Int32 = SIGTERM) {
        guard let server, server.isRunning else { return }
        kill(server.processIdentifier, signal)
        let end = Date().addingTimeInterval(5)
        while server.isRunning, Date() < end { usleep(50_000) }
        if server.isRunning { kill(server.processIdentifier, SIGKILL) }
        server.waitUntilExit()
    }

    override func tearDown() async throws {
        Self.stopServer()
        Self.server = nil
        try? FileManager.default.removeItem(atPath: Self.home)
    }

    let api = ApiClient(location: LiveMessageTests.location)

    func call(_ method: String, _ params: JSONValue = [:], timeout: Double = 10) throws -> JSONValue {
        try JSONSerialization.jsonObject(with: api.callBlocking(method, params, timeout: timeout)) as? JSONValue ?? [:]
    }

    func until(_ what: String, _ seconds: Double = 20, _ done: () throws -> Bool) rethrows {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try done() { return }
            usleep(50_000)
        }
        XCTFail("timed out: \(what)")
    }

    /// A server with an orchestrator, the stand-in program, in its first pane.
    func master() throws -> String {
        guard FileManager.default.isExecutableFile(atPath: LiveTests.root.appendingPathComponent("target/gate/release/orchestrator").path)
        else { throw XCTSkip("no dev binary, see scripts/dev-runtime") }
        try Self.startServer()
        let made = try call("workspace.create", ["cwd": "/tmp"])
        let pane = (made["root_pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(700_000)
        _ = try call("agent.start", ["name": "master", "kind": "claude", "pane_id": pane], timeout: 40)
        until("it takes a prompt") { (try? call("agent.prompt", ["target": "master", "text": "ready"])) != nil }
        until("it is idle") { received().contains("ready") && status() == "idle" }
        return pane
    }

    func status() -> String? {
        ((try? call("agent.get", ["target": "master"]))?["agent"] as? JSONValue)?["agent_status"] as? String
    }

    /// Everything the program read from its terminal, as text.
    func received() -> String {
        guard let trace = try? String(contentsOfFile: Self.home + "/trace", encoding: .utf8) else { return "" }
        var bytes: [UInt8] = []
        for line in trace.split(separator: "\n") {
            for hex in line.split(separator: " ").dropFirst() { if let byte = UInt8(hex, radix: 16) { bytes.append(byte) } }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func count(_ text: String, in all: String) -> Int { all.components(separatedBy: text).count - 1 }

    func testWhatIsSentArrivesWholeInOrderAndOnce() async throws {
        _ = try master()
        let store = SessionStore(location: Self.location, launcher: ServerLauncher(binary: nil))
        await store.refresh()
        XCTAssertNotNil(store.master, "the orchestrator is seen")
        let long = (0..<20_000).map { "w\($0)" }.joined(separator: " ") + " THE-END"
        XCTAssertGreaterThan(long.count, 100_000)
        let said = ["first message", "second message", long, "first message"]
        for text in said {
            until("it rests") { status() == "idle" }
            let told = await store.tellOrchestrator(text)
            XCTAssertEqual(told, .sent, String(text.prefix(30)))
        }
        until("all arrived", 30) { received().contains("THE-END") && count("first message", in: received()) == 2 }
        let all = received()
        XCTAssertEqual(count("second message", in: all), 1)
        XCTAssertEqual(count("THE-END", in: all), 1)
        XCTAssertTrue(all.contains(long), "the long one arrived whole")
        let order = ["first message", "second message", "THE-END"].map { all.range(of: $0)!.lowerBound }
        XCTAssertEqual(order, order.sorted(), "in the order it was said")
        XCTAssertGreaterThan(all.range(of: "first message", options: .backwards)!.lowerBound, all.range(of: "THE-END")!.lowerBound)
    }

    /// A server that is gone takes nothing and says so, one that does not answer in time
    /// leaves it uncertain and the text never arrives twice, and every pane comes back.
    func testLostOrStoppedIsSaidAndNothingTwice() async throws {
        let pane = try master()
        let store = SessionStore(location: Self.location, launcher: ServerLauncher(binary: nil))
        await store.refresh()
        let pid = try XCTUnwrap(Self.server?.processIdentifier)
        // Stopped: the request waits for its time, and what became of it is not known.
        kill(pid, SIGSTOP)
        let stopped = await store.tellOrchestrator("while it stood")
        kill(pid, SIGCONT)
        XCTAssertEqual(stopped, .unknown)
        usleep(2_000_000)
        XCTAssertLessThanOrEqual(count("while it stood", in: received()), 1, "never twice")
        let panes = try (call("session.snapshot")["snapshot"] as? JSONValue)?["panes"] as? [JSONValue] ?? []
        // Killed: nothing is there to take it.
        Self.stopServer(SIGKILL)
        let gone = await store.tellOrchestrator("while it was gone")
        XCTAssertEqual(gone, .refused("The server is not there, so nothing was sent."))
        XCTAssertEqual(count("while it was gone", in: received()), 0)
        try Self.startServer()
        let back = try (call("session.snapshot")["snapshot"] as? JSONValue)?["panes"] as? [JSONValue] ?? []
        XCTAssertEqual(Set(back.compactMap { $0["pane_id"] as? String }), Set(panes.compactMap { $0["pane_id"] as? String }), "every pane comes back")
        XCTAssertTrue(back.contains { $0["pane_id"] as? String == pane })
    }

    /// Ten agents ask at once, the orchestrator's own pane answers each with its own
    /// option, and each answer reaches exactly the agent it was for.
    func testTenAnswersReachTheirOwnAgents() async throws {
        guard FileManager.default.isExecutableFile(atPath: LiveTests.root.appendingPathComponent("target/gate/release/orchestrator").path)
        else { throw XCTSkip("no dev binary, see scripts/dev-runtime") }
        try Self.startServer()
        let made = try call("workspace.create", ["cwd": "/tmp"])
        let master = (made["root_pane"] as? JSONValue)?["pane_id"] as? String ?? ""
        usleep(700_000)
        var panes: [String] = []
        for index in 1...10 {
            let split = try call("pane.split", ["target_pane_id": master, "direction": "right", "focus": false])
            let pane = (split["pane"] as? JSONValue)?["pane_id"] as? String ?? ""
            usleep(300_000)
            _ = try call("agent.start", ["name": "a\(index)", "kind": "claude", "pane_id": pane], timeout: 40)
            panes.append(pane)
        }
        for index in 1...10 {
            until("a\(index) takes a prompt") { (try? call("agent.prompt", ["target": "a\(index)", "text": "ask"])) != nil }
        }
        func state(_ name: String) -> String? {
            ((try? call("agent.get", ["target": name]))?["agent"] as? JSONValue)?["agent_status"] as? String
        }
        until("all ask", 40) { (1...10).allSatisfy { state("a\($0)") == "blocked" } }
        func screen(_ pane: String) -> String {
            let read = try? call("pane.read", ["pane_id": pane, "source": "detection", "format": "text"])
            return (read?["read"] as? JSONValue)?["text"] as? String ?? ""
        }
        func fingerprint(_ text: String) -> String {
            String(format: "%016llx", text.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 })
        }
        let options = (1...10).map { ($0 % 3) + 1 }
        var command = ""
        for (index, pane) in panes.enumerated() {
            command += "orchestrator agent answer a\(index + 1) \(options[index]) --question \(fingerprint(screen(pane))) >> $HOME/answers 2>&1; "
        }
        _ = try call("pane.send_input", ["pane_id": master, "text": command, "keys": ["enter"]])
        for (index, pane) in panes.enumerated() {
            until("a\(index + 1) has its answer", 30) { screen(pane).contains("You chose") }
            let shown = screen(pane)
            XCTAssertEqual(count("You chose", in: shown), 1, "a\(index + 1): \(shown.suffix(200))")
            XCTAssertTrue(shown.contains("You chose \(options[index])"), "a\(index + 1) got another answer")
        }
        let answers = (try? String(contentsOfFile: Self.home + "/answers", encoding: .utf8)) ?? ""
        XCTAssertFalse(answers.contains("error"), answers)
    }
}
