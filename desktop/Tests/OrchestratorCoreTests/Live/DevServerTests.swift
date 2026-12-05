import Darwin
import XCTest

@testable import OrchestratorCore

/// The dev server's life with a stand in framework (a shell script that serves on the
/// port it is given): start on a port of its own, answer, keep its log, start again
/// after a crash, install first where needed, end with everything it started.
@MainActor
final class DevServerTests: XCTestCase {
    var scratch: URL!

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orch-live-server-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: LiveStackTests.fixtures.appendingPathComponent("vite-react"), to: scratch)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: scratch)
        DevServer.attemptsMost = 5
    }

    static let serving = """
        #!/bin/sh
        port=""
        while [ $# -gt 0 ]; do case "$1" in --port) port=$2; shift 2;; *) shift;; esac; done
        sleep 600 &
        echo $! > "$(dirname "$0")/../../grandchild.pid"
        echo "  VITE stand-in ready"
        echo "  ➜  Local:   http://127.0.0.1:$port/"
        exec python3 -m http.server "$port" --bind 127.0.0.1
        """

    func bin(_ script: String, in folder: URL? = nil) throws {
        let bin = (folder ?? scratch).appendingPathComponent("node_modules/.bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent("vite")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    func server() throws -> DevServer {
        guard case let .success(stack) = StackDetector.detect(scratch) else { throw XCTSkip("no stack") }
        return DevServer(stack: stack, logFile: scratch.appendingPathComponent("logs/dev.log")) { ProcessInfo.processInfo.environment }
    }

    func until(_ seconds: Double, _ what: String, _ done: @escaping () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), "waited \(seconds) s for \(what)")
    }

    func testItStartsOnAPortOfItsOwnAnswersKeepsItsLogAndEndsEverythingItStarted() async throws {
        try bin(Self.serving)
        let server = try server()
        let began = Date()
        server.start()
        await until(20, "the server to answer") { server.phase.url != nil }
        let url = try XCTUnwrap(server.phase.url)
        let port = try XCTUnwrap(server.port)
        XCTAssertEqual(url.absoluteString, "http://127.0.0.1:\(port)/")
        XCTAssertTrue(FreePort.answers(port))
        print("dev server answered after \(String(format: "%.2f", Date().timeIntervalSince(began))) s")
        // A second agent's server in another folder has another port.
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertFalse(data.isEmpty)
        await until(5, "the log to have the address") { server.tail.contains { $0.contains("Local:") } }
        let log = try String(contentsOf: server.logFile, encoding: .utf8)
        XCTAssertTrue(log.contains("ready"), "the log file keeps what it printed")
        let grandchild = try XCTUnwrap(pid_t(String(contentsOf: scratch.appendingPathComponent("grandchild.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(grandchild, 0), 0, "what it started runs")
        server.stop()
        XCTAssertEqual(server.phase, .stopped)
        await until(5, "the port to be let go") { !FreePort.answers(port) }
        await until(5, "what it started to end too") { kill(grandchild, 0) != 0 }
    }

    func testACrashStartsItAgainWaitingLongerThenSaysItKeepsStopping() async throws {
        DevServer.attemptsMost = 2
        try bin("#!/bin/sh\necho \"Error: Cannot find module 'vite/dist/node/cli.js'\"\nexit 1\n")
        let server = try server()
        var seen: [DevServer.Phase] = []
        let watch = server.$phase.sink { seen.append($0) }
        defer { watch.cancel() }
        server.start()
        await until(15, "it to give up") { if case .failed = server.phase { true } else { false } }
        XCTAssertTrue(seen.contains(.restarting(attempt: 1, seconds: 1)), "\(seen)")
        XCTAssertTrue(seen.contains(.restarting(attempt: 2, seconds: 2)), "\(seen)")
        guard case let .failed(words) = server.phase else { return XCTFail("\(server.phase)") }
        XCTAssertTrue(words.hasPrefix("The dev server keeps stopping: Can't find vite/dist/node/cli.js"), words)
    }

    func testItInstallsFirstWhereNodeModulesIsMissing() async throws {
        // A stand in npm whose install puts the framework in place.
        let tools = scratch.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let fake = scratch.appendingPathComponent("fake-vite")
        try Self.serving.write(to: fake, atomically: true, encoding: .utf8)
        let npm = tools.appendingPathComponent("npm")
        try """
            #!/bin/sh
            [ "$1" = install ] || exit 3
            echo "added 1 package"
            mkdir -p node_modules/.bin && cp "\(fake.path)" node_modules/.bin/vite && chmod +x node_modules/.bin/vite
            """.write(to: npm, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: npm.path)
        guard case let .success(stack) = StackDetector.detect(scratch) else { return XCTFail("no stack") }
        XCTAssertFalse(stack.isInstalled)
        let path = tools.path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "")
        let server = DevServer(stack: stack, logFile: scratch.appendingPathComponent("logs/dev.log")) { ["PATH": path, "HOME": NSHomeDirectory()] }
        var seen: [DevServer.Phase] = []
        let watch = server.$phase.sink { seen.append($0) }
        defer { watch.cancel() }
        server.start()
        await until(20, "the server to answer after its install") { server.phase.url != nil }
        XCTAssertEqual(seen.first(where: { $0 != .idle }), .installing)
        XCTAssertTrue(server.tail.contains("added 1 package"))
        server.stop()
    }

    func testAMissingPackageManagerIsSaidAndNothingIsInstalledGlobally() async throws {
        guard case let .success(stack) = StackDetector.detect(scratch) else { return XCTFail("no stack") }
        let server = DevServer(stack: stack, logFile: scratch.appendingPathComponent("logs/dev.log")) { ["PATH": "/nowhere"] }
        server.start()
        XCTAssertEqual(server.phase, .failed("npm is not installed on this Mac. It is needed to run this app."))
    }

    func testAServerLeftByACrashedAppIsEndedNextTime() async throws {
        try bin(Self.serving)
        let first = try server()
        first.start()
        await until(20, "the first server") { first.phase.url != nil }
        let port = try XCTUnwrap(first.port)
        let pidFile = first.logFile.deletingPathExtension().appendingPathExtension("pid")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pidFile.path))
        // As if the app crashed: the next server of this folder finds the pid file.
        let copy = try Data(contentsOf: pidFile)
        let second = try server()
        try copy.write(to: pidFile)
        second.start()
        await until(5, "the old server to be ended") { !FreePort.answers(port) || second.port == port }
        await until(20, "the new one to answer") { second.phase.url != nil }
        second.stop()
        first.stop()
    }
}
