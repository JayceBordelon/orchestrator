import XCTest

@testable import OrchestratorCore

/// The reply as it is written, from the stream of the orchestrator's host, and its
/// hand over to the transcript.
final class LiveReplyTests: XCTestCase {
    private func start(_ id: String) -> [String: Any] {
        ["type": "stream_event", "parent_tool_use_id": NSNull(), "event": ["type": "message_start", "message": ["id": id]]]
    }

    private func delta(_ text: String, index: Int = 1, parent: Any = NSNull()) -> [String: Any] {
        ["type": "stream_event", "parent_tool_use_id": parent,
         "event": ["type": "content_block_delta", "index": index, "delta": ["type": "text_delta", "text": text]]]
    }

    func testTokensGrowABlockWithTheTranscriptsId() {
        var live = LiveReply()
        XCTAssertFalse(live.take(start("msg_1")))
        XCTAssertTrue(live.take(delta("Hel")))
        XCTAssertTrue(live.take(delta("lo **you**")))
        XCTAssertFalse(live.take(delta("from a subagent", parent: "toolu_9")))
        XCTAssertFalse(live.take(["type": "stream_event", "parent_tool_use_id": NSNull(),
            "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "hm"]]]))
        XCTAssertEqual(live.pending(besides: []), [LiveReply.Block(id: "msg_1 1", text: "Hello **you**")])

        // Claude Code writes the thinking and the text as lines of their own, so the
        // reader counts the text as part 0 of its line, the stream as block 1.
        var said = Conversation()
        said.take(["type": "assistant", "uuid": "u0", "message": ["id": "msg_1", "content": [["type": "thinking", "thinking": ""]]]])
        XCTAssertFalse(live.pending(besides: LiveReply.said(said.messages)).isEmpty, "not in the transcript yet")
        said.take(["type": "assistant", "uuid": "u1", "message": ["id": "msg_1", "content": [["type": "text", "text": "Hello **you**"]]]])
        let known = LiveReply.said(said.messages)
        XCTAssertTrue(live.pending(besides: known).isEmpty, "the finished reply takes its place")
        live.drop(known)
        XCTAssertTrue(live.blocks.isEmpty)
    }

    func testATurnEndsAndANewMessageStartsItsOwnBlock() {
        var live = LiveReply()
        live.take(start("msg_1"))
        live.take(delta("one"))
        live.take(["type": "assistant", "parent_tool_use_id": NSNull(), "message": ["id": "msg_1"]])
        XCTAssertTrue(live.take(["type": "result", "subtype": "success"]))
        XCTAssertEqual(live.turnsEnded, 1)
        XCTAssertFalse(live.take(delta("lost")), "no message, no block")
        live.take(start("msg_2"))
        live.take(delta("two", index: 0))
        XCTAssertEqual(live.pending(besides: []).map(\.id), ["msg_1 1", "msg_2 0"])
        live.reset()
        XCTAssertTrue(live.blocks.isEmpty)
    }

    func testAReplyCutOffByEscapeGoesWithItsTurn() {
        var live = LiveReply()
        live.take(start("msg_1"))
        live.take(delta("cut o"))
        live.take(["type": "result", "subtype": "error_during_execution"])
        XCTAssertTrue(live.blocks.isEmpty, "the transcript never gets it")
        // A finished block the transcript never took goes a turn later.
        live.take(start("msg_2"))
        live.take(delta("kept"))
        live.take(["type": "assistant", "parent_tool_use_id": NSNull(), "message": ["id": "msg_2"]])
        live.take(["type": "result", "subtype": "success"])
        XCTAssertEqual(live.blocks.map(\.text), ["kept"])
        live.take(["type": "result", "subtype": "success"])
        XCTAssertEqual(live.blocks.map(\.text), ["kept"], "still the turn before")
        live.take(["type": "result", "subtype": "success"])
        XCTAssertTrue(live.blocks.isEmpty)
    }

    func testAPictureOfTheStreamHostNamesItsFileInTheMessage() {
        var said = Conversation()
        said.take(["type": "user", "uuid": "u1", "message": ["role": "user", "content": [
            ["type": "image", "source": [:]],
            ["type": "text", "text": "[Image #1] what is this?"],
            ["type": "text", "text": "[Image: source: /tmp/pictures/one.png]"],
        ]]])
        XCTAssertEqual(said.messages.first?.text, "what is this?")
        XCTAssertEqual(said.messages.first?.pictures, ["/tmp/pictures/one.png"])
    }

    func testTheTailReadsWhatTheHostWritesAndAFileStartedAnew() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("master-live.jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let seen = Locked<[String]>([])
        let tail = LiveTail(url: url) { reply in seen.with { $0.append(reply.blocks.map(\.text).joined(separator: "|")) } }
        tail.start()
        defer { tail.stop() }
        func write(_ lines: [[String: Any]]) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            for line in lines { handle.write(try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8)) }
            try handle.close()
        }
        Thread.sleep(forTimeInterval: 0.2)
        try write([start("m"), delta("a")])
        try write([delta("b")])
        try waitFor { seen.value.last == "ab" }
        // Started anew, as the host does between turns.
        try Data().write(to: url)
        try write([start("n"), delta("z")])
        try waitFor { seen.value.last == "z" }
    }

    private func waitFor(_ done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let deadline = Date().addingTimeInterval(5)
        while !done() && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(done(), file: file, line: line)
    }
}

final class Locked<T>: @unchecked Sendable {
    private var stored: T
    private let lock = NSLock()
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func with(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
}

/// The stream host's own lines: what waits in Claude's queue, and its end.
final class LiveQueueTests: XCTestCase {
    func testTheHostsQueueIsRead() {
        var reply = LiveReply()
        XCTAssertFalse(reply.hosted)
        XCTAssertTrue(reply.take(["type": "orchestrator_queue", "waiting": [] as [Any]]))
        XCTAssertTrue(reply.hosted, "an empty queue says there is a host")
        XCTAssertFalse(reply.take(["type": "orchestrator_queue", "waiting": [] as [Any]]), "nothing changed")
        XCTAssertTrue(reply.take(["type": "orchestrator_queue", "waiting": [["uuid": "u1", "text": "also this", "files": ["/tmp/a.png"]]]]))
        XCTAssertEqual(reply.waiting, [.init(id: "u1", text: "also this", files: ["/tmp/a.png"])])
        XCTAssertEqual(reply.waiting[0].encoded, Outgoing(files: ["/tmp/a.png"], text: "also this").encoded)
        XCTAssertTrue(reply.take(["type": "orchestrator_host", "ended": true]))
        XCTAssertFalse(reply.hosted)
        XCTAssertEqual(reply.waiting, [])
    }

    func testANewFileForgetsTheQueue() {
        var reply = LiveReply()
        reply.take(["type": "orchestrator_queue", "waiting": [["uuid": "u1", "text": "x"]]])
        reply.reset()
        XCTAssertEqual(reply.waiting, [])
    }
}
