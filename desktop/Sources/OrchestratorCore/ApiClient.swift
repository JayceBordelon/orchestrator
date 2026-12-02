import Foundation

public struct ApiFailure: Error, Equatable, Sendable {
    public var code: String
    public var message: String
    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public typealias JSONValue = [String: Any]

/// The JSON socket: one request per connection, one line each way.
public final class ApiClient: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "orchestrator.api", qos: .userInitiated, attributes: .concurrent)
    // A server that hangs must not be able to pile up threads here.
    private let slots = DispatchSemaphore(value: 8)

    private let isWatched: Bool
    /// What a runtime that is only watched may be asked. Nothing here changes it.
    static let reads: Set<String> = ["session.snapshot", "orchestration.history", "pane.read", "awake.get", "task.list"]

    public init(location: RuntimeLocation) {
        path = location.apiSocket
        isWatched = location.isWatched
    }

    /// Blocks. Only for the queues of this module and for tests.
    public func callBlocking(
        _ method: String, _ params: JSONValue = [:], timeout: Double = 10
    ) throws -> Data {
        guard !isWatched || Self.reads.contains(method) else {
            throw ApiFailure(code: "watching", message: "The app only watches this runtime, so nothing was sent.")
        }
        let request: JSONValue = ["id": UUID().uuidString, "method": method, "params": params]
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0A)
        let socket = try UnixSocket.connect(path: path)
        socket.setTimeout(read: timeout, write: 5)
        try socket.write(line)
        var buffer = Data()
        while !buffer.contains(0x0A) {
            buffer.append(try socket.read())
            guard buffer.count <= Identity.maxFrame else { throw WireError.oversized(buffer.count) }
        }
        let response = buffer.prefix(while: { $0 != 0x0A })
        guard let object = try JSONSerialization.jsonObject(with: response) as? JSONValue else {
            throw WireError.invalid("response")
        }
        if let error = object["error"] as? JSONValue {
            throw ApiFailure(
                code: error["code"] as? String ?? "unknown",
                message: error["message"] as? String ?? "")
        }
        guard let result = object["result"] else { throw WireError.invalid("no result") }
        return try JSONSerialization.data(withJSONObject: result)
    }

    public func call(
        _ method: String, _ params: JSONValue = [:], timeout: Double = 10
    ) async throws -> Data {
        // Serialized here, because a dictionary of Any can not cross threads.
        let body = try JSONSerialization.data(withJSONObject: params)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.slots.wait()
                defer { self.slots.signal() }
                continuation.resume(with: Result {
                    let params = try JSONSerialization.jsonObject(with: body) as? JSONValue ?? [:]
                    return try self.callBlocking(method, params, timeout: timeout)
                })
            }
        }
    }

    public func snapshot() async throws -> SessionSnapshot {
        struct Reply: Decodable { var snapshot: SessionSnapshot }
        return try JSONDecoder().decode(Reply.self, from: await call("session.snapshot")).snapshot
    }

    /// Who opened whose task, by the pane of the task (138). None where the server has
    /// no task book.
    public func parents() async -> [String: TaskParent] {
        struct Task: Decodable {
            var agent: String
            var parent: String?
            var paneID: String?
            enum CodingKeys: String, CodingKey { case agent, parent, paneID = "pane_id" }
        }
        struct Reply: Decodable { var tasks: [Task] }
        guard let data = try? await call("task.list"), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return [:] }
        return TaskParent.of(reply.tasks.map { ($0.agent, $0.parent, $0.paneID) })
    }

    /// Nil when the server is older than the journal.
    public func history(after seq: UInt64) async throws -> [JournalEntry]? {
        struct Reply: Decodable { var entries: [JournalEntry] }
        do {
            let data = try await call("orchestration.history", ["after_seq": seq, "limit": 2000])
            return try JSONDecoder().decode(Reply.self, from: data).entries
        } catch let failure as ApiFailure where failure.code == "invalid_request" {
            return nil
        }
    }

    public func screen(pane: String) async throws -> String {
        struct Reply: Decodable {
            struct Read: Decodable { var text: String }
            var read: Read
        }
        let data = try await call(
            "pane.read", ["pane_id": pane, "source": "detection", "format": "text"])
        return try JSONDecoder().decode(Reply.self, from: data).read.text
    }

    public func scrollback(pane: String, lines: Int) async throws -> String {
        struct Reply: Decodable {
            struct Read: Decodable { var text: String }
            var read: Read
        }
        let data = try await call(
            "pane.read",
            ["pane_id": pane, "source": "recent_unwrapped", "lines": lines, "format": "text"])
        return try JSONDecoder().decode(Reply.self, from: data).read.text
    }
}

/// Keeps `events.subscribe` open and reports that something changed. What
/// changed is read from the next snapshot, so a lost event can not leave the
/// app with a wrong picture.
public final class EventStream: @unchecked Sendable {
    private let path: String
    private let lock = NSLock()
    private var socket: UnixSocket?
    private var stopped = false
    private let onEvent: @Sendable () -> Void
    private let onEnd: @Sendable () -> Void

    public init(
        location: RuntimeLocation, panes: [String], onEvent: @escaping @Sendable () -> Void,
        onEnd: @escaping @Sendable () -> Void
    ) {
        path = location.apiSocket
        self.onEvent = onEvent
        self.onEnd = onEnd
        let thread = Thread { [weak self] in self?.run(panes: panes) }
        thread.name = "orchestrator.events"
        thread.start()
    }

    private static let kinds = [
        "workspace.created", "workspace.updated", "workspace.closed", "tab.created", "tab.closed",
        "pane.created", "pane.closed", "pane.updated", "pane.moved", "pane.exited",
        "pane.agent_detected",
    ]

    private func run(panes: [String]) {
        defer {
            lock.lock()
            let ended = !stopped
            lock.unlock()
            if ended { onEnd() }
        }
        do {
            let socket = try UnixSocket.connect(path: path)
            lock.lock()
            let alreadyStopped = stopped
            self.socket = socket
            lock.unlock()
            if alreadyStopped { return }
            let subscriptions: [JSONValue] =
                Self.kinds.map { ["type": $0] }
                + panes.map { ["type": "pane.agent_status_changed", "pane_id": $0] }
            var line = try JSONSerialization.data(withJSONObject: [
                "id": "events", "method": "events.subscribe",
                "params": ["subscriptions": subscriptions],
            ] as JSONValue)
            line.append(0x0A)
            try socket.write(line)
            while true {
                _ = try socket.read()
                onEvent()
            }
        } catch {
            Log.shared.info("events ended: \(error)")
        }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let socket = self.socket
        lock.unlock()
        socket?.shutdown()
    }
}
