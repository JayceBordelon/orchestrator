import Darwin
import Foundation
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A runtime made of a script: it answers the app's own store over a socket of
/// its own, so what the app shows can be compared with what is true.
final class ScriptedRuntime: @unchecked Sendable {
    let directory: URL
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var world = BreakerWorld()
    private var watchers: [Int32] = []
    private var isUp = false

    init() {
        directory = URL(fileURLWithPath: "/tmp/brk-\(getpid())-\(UInt32.random(in: 0...999_999))")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var location: RuntimeLocation { RuntimeLocation(directory: directory) }

    func change(_ body: (inout BreakerWorld) -> Void) {
        lock.lock()
        body(&world)
        let told = watchers
        lock.unlock()
        for descriptor in told { _ = "{\"event\":\"changed\"}\n".withCString { write(descriptor, $0, strlen($0)) } }
    }

    var truth: BreakerWorld { lock.withLock { world } }

    func start() {
        let path = location.apiSocket
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        listen(listener, 64)
        isUp = true
        let descriptor = listener
        Thread.detachNewThread { [weak self] in
            while let self, self.isUp {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self.serve(client) }
            }
        }
    }

    func stop() {
        isUp = false
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(location.apiSocket)
        lock.lock()
        for watcher in watchers { shutdown(watcher, SHUT_RDWR) }
        watchers = []
        lock.unlock()
    }

    func end() {
        stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private func serve(_ client: Int32) {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while !data.contains(0x0A) {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { close(client); return }
            data.append(contentsOf: buffer[0..<count])
        }
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let method = request["method"] as? String else { close(client); return }
        let params = request["params"] as? [String: Any] ?? [:]
        lock.lock()
        let now = world
        var result: [String: Any] = [:]
        switch method {
        case "session.snapshot": result = ["snapshot": try! JSONSerialization.jsonObject(with: now.snapshotData)]
        case "orchestration.history":
            let after = (params["after_seq"] as? NSNumber)?.uint64Value ?? 0
            let entries = now.journal.filter { $0.seq > after }
            result = ["entries": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(entries))]
        case "pane.read":
            let agent = now.agents.first { "w1:p\($0.pane)" == params["pane_id"] as? String }
            result = ["read": ["text": agent.map { ClaudeScreen.text($0) } ?? ""]]
        case "events.subscribe": watchers.append(client)
        default: break
        }
        lock.unlock()
        var line = try! JSONSerialization.data(withJSONObject: ["id": request["id"] ?? "", "result": result] as [String: Any])
        line.append(0x0A)
        line.withUnsafeBytes { _ = write(client, $0.baseAddress!, $0.count) }
        if method != "events.subscribe" { close(client) }
    }
}

@MainActor
final class BreakerStaleTests: XCTestCase {
    private func wait(_ seconds: Double, _ until: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private func wrong(_ store: SessionStore, _ truth: BreakerWorld) -> String? {
        var truth = truth
        let want = truth.rows().sorted { $0.number < $1.number }, have = store.rows.sorted { $0.number < $1.number }
        if want.map(\.id) != have.map(\.id) { return "agents \(have.map(\.id)), true are \(want.map(\.id))" }
        for (a, b) in zip(want, have) {
            if a.name != b.name { return "\(a.id) is named '\(b.name)', true is '\(a.name)'" }
            if a.state != b.state { return "\(a.id) is \(b.state), true is \(a.state)" }
            if a.activity != b.activity { return "\(a.id) notes '\(b.activity.prefix(60))', true is '\(a.activity.prefix(60))'" }
            if a.question != b.question { return "\(a.id) asks \(b.question?.gist ?? "nothing"), true is \(a.question?.gist ?? "nothing")" }
        }
        return nil
    }

    /// Two seconds after the last change, what is shown is what is so. A poll
    /// a second long and its reads are within that.
    func testNothingStaysStale() throws {
        let seeds = (ProcessInfo.processInfo.environment["BREAKER_STALE"] ?? "0-3").split(separator: "-").compactMap { UInt64($0) }
        for seed in seeds[0]...seeds[1] {
            var random = Seeded(seed)
            let runtime = ScriptedRuntime()
            defer { runtime.end() }
            runtime.change { $0.join("first", "Look") }
            runtime.start()
            let store = SessionStore(location: runtime.location, launcher: ServerLauncher(binary: nil))
            store.start()
            defer { store.stop() }
            wait(3) { !store.rows.isEmpty }
            for step in 0..<20 {
                var last = ""
                for _ in 0..<(1 + random.below(4)) {
                    let event = BreakerCase.event(&random)
                    if case .runtimeRestart = event {
                        runtime.stop()
                        wait(0.3)
                        runtime.change { $0.apply(event) }
                        runtime.start()
                    } else {
                        // An agent that says something works, the server sees to that.
                        runtime.change { world in
                            switch event {
                            case let .say(index, _), let .tool(index, _): world.apply(.work(index, "Brewing"))
                            default: break
                            }
                            world.apply(event)
                        }
                    }
                    last = String(describing: event).prefix(90).description
                }
                wait(2) { wrong(store, runtime.truth) == nil }
                if var fault = wrong(store, runtime.truth) {
                    fault += ", agents: " + runtime.truth.agents.map { "p\($0.pane) \($0.state.rawValue)\($0.isGone ? " gone" : "")" }.joined(separator: ", ")
                    XCTFail("stale, seed \(seed) step \(step) after \(last): \(fault)")
                    break
                }
            }
        }
    }

    /// What an agent says after it became idle is its note too.
    func testANoteFollowsWhatIsSaidLater() throws {
        let runtime = ScriptedRuntime()
        defer { runtime.end() }
        runtime.change { world in
            world.join("tests", "Run")
            world.apply(.say(0, "First."))
            world.apply(.idle(0))
        }
        runtime.start()
        let store = SessionStore(location: runtime.location, launcher: ServerLauncher(binary: nil))
        store.start()
        defer { store.stop() }
        wait(8)
        XCTAssertEqual(store.rows.first?.activity, "First.")
        runtime.change { $0.apply(.say(0, "Second.")) }
        wait(2) { store.rows.first?.activity == "Second." }
        XCTAssertEqual(store.rows.first?.activity, "Second.")
    }
}
