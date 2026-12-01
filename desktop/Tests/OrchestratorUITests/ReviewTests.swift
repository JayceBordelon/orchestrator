import AppKit
import XCTest
@testable import OrchestratorCore
@testable import OrchestratorUI

@MainActor
final class ReviewTests: XCTestCase {
    final class Runtime: @unchecked Sendable {
        let path: String
        let listener: Int32
        let lock = NSLock()
        var prompts: [String] = []
        var state = "idle"
        var delay = 0.0
        var cut = false
        var refuse = false
        init(_ path: String) {
            self.path = path
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            listen(listener, 32)
            Thread { [self] in
                while true {
                    let client = accept(listener, nil, nil)
                    guard client >= 0 else { return }
                    Thread { [self] in answer(client) }.start()
                }
            }.start()
        }
        func answer(_ client: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65536), data = Data()
            while !data.contains(0x0A) {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0 else { Darwin.close(client); return }
                data.append(contentsOf: buffer[0..<count])
            }
            let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let reply: String
            switch request?["method"] as? String ?? "" {
            case "agent.prompt":
                let text = (request?["params"] as? [String: Any])?["text"] as? String ?? ""
                lock.withLock { prompts.append(text) }
                Thread.sleep(forTimeInterval: delay)
                if cut { Darwin.close(client); return }
                reply = refuse ? "{\"id\":\"x\",\"error\":{\"code\":\"agent_gone\",\"message\":\"no\"}}\n" : "{\"id\":\"x\",\"result\":{}}\n"
            case "session.snapshot": reply = "{\"id\":\"x\",\"error\":{\"code\":\"busy\",\"message\":\"no\"}}\n"
            default: reply = "{\"id\":\"x\",\"error\":{\"code\":\"busy\",\"message\":\"no\"}}\n"
            }
            _ = Array(reply.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            Darwin.close(client)
        }
        func stop() { shutdown(listener, SHUT_RDWR); Darwin.close(listener); unlink(path) }
    }

    func make(_ directory: String) -> (AppModel, Runtime, MessageFile) {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let runtime = Runtime(directory + "/orchestrator.sock")
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        let messages = MessageFile(directory: URL(fileURLWithPath: directory + "/state"))
        let model = AppModel(store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!, messages: messages)
        return (model, runtime, messages)
    }
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func show(_ model: AppModel, _ state: AgentState) {
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: state)
    }

    /// 4. What is typed while a message is on its way stays.
    func testTextTypedWhileSendingStays() {
        let (model, runtime, _) = make("/tmp/rv4\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.6
        show(model, .idle)
        model.draft = "first"
        model.sendMessage()
        XCTAssertEqual(model.draft, "", "it left the bar")
        spin(0.2)
        model.draft = "and a second sentence"
        spin(1.5)
        XCTAssertEqual(runtime.prompts, ["first"])
        XCTAssertEqual(model.draft, "and a second sentence")
        XCTAssertEqual(model.sent, ["first"])
    }

    /// 4. A refused one is back, before what was written meanwhile.
    func testARefusedOneIsBack() {
        let (model, runtime, messages) = make("/tmp/rva\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.4
        runtime.refuse = true
        show(model, .idle)
        model.draft = "first"
        model.sendMessage()
        spin(0.1)
        XCTAssertEqual(messages.load().sending, "first", "on disk before it goes")
        model.draft = "second"
        spin(1)
        XCTAssertEqual(model.draft, "first\n\nsecond")
        XCTAssertNil(messages.load().sending)
        XCTAssertNotNil(model.notice)
    }

    /// 5. An uncertain one is not sent again by itself, and nothing behind it goes.
    func testAnUncertainOneGoesBackToTheBar() {
        let (model, runtime, messages) = make("/tmp/rv5\(getpid())")
        defer { runtime.stop() }
        runtime.cut = true
        show(model, .working)
        for text in ["delete the old branch", "then push"] {
            model.draft = text
            model.sendMessage()
        }
        spin(0.1)
        show(model, .idle)
        spin(0.8)
        XCTAssertEqual(runtime.prompts, ["delete the old branch"])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "delete the old branch\n\nthen push")
        runtime.cut = false
        for state in [AgentState.working, .idle, .done, .working, .idle] {
            show(model, state)
            spin(0.2)
        }
        spin(2.5)
        XCTAssertEqual(runtime.prompts, ["delete the old branch"], "never by itself")
        XCTAssertNil(messages.load().sending)
    }

    /// 5. A crash while one is on its way.
    func testWhatWasOnItsWayAtACrashIsTextAgain() throws {
        let directory = "/tmp/rvc\(getpid())"
        try MessageFile(directory: URL(fileURLWithPath: directory + "/state")).save(.init(draft: "more", queue: ["two"], sending: "one"))
        let (model, runtime, _) = make(directory)
        defer { runtime.stop() }
        for state in [AgentState.idle, .working, .idle] {
            show(model, state)
            spin(0.4)
        }
        XCTAssertEqual(runtime.prompts, [])
        XCTAssertEqual(model.draft, "one\n\ntwo\n\nmore")
        XCTAssertEqual(model.notice?.contains("not certain"), true)
    }

    /// 6. Nothing is sent by itself after a start.
    func testAnOldQueueIsNotSentAtLaunch() throws {
        let directory = "/tmp/rv6\(getpid())"
        try MessageFile(directory: URL(fileURLWithPath: directory + "/state")).save(.init(draft: "", queue: ["written last week"]))
        let (model, runtime, _) = make(directory)
        defer { runtime.stop() }
        show(model, .idle)
        spin(0.6)
        XCTAssertEqual(runtime.prompts, [])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "written last week")
    }

    /// Those that wait go in order, each once, also where no state tells when.
    func testAQueueGoesInOrderEachOnce() {
        let (model, runtime, _) = make("/tmp/rvq\(getpid())")
        defer { runtime.stop() }
        show(model, .working)
        for text in ["one", "two", "three"] {
            model.draft = text
            model.sendMessage()
        }
        show(model, .idle)
        spin(0.1)
        show(model, .working)
        spin(0.1)
        show(model, .idle)
        spin(6)
        XCTAssertEqual(runtime.prompts, ["one", "two", "three"])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "")
    }

    /// One sent while another is on its way goes behind it.
    func testTwoInARowKeepTheirOrder() {
        let (model, runtime, _) = make("/tmp/rvt\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.5
        show(model, .idle)
        for text in ["one", "two"] {
            model.draft = text
            model.sendMessage()
        }
        XCTAssertEqual(model.draft, "")
        spin(4.5)
        XCTAssertEqual(runtime.prompts, ["one", "two"])
    }
}
