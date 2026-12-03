import XCTest

@testable import OrchestratorCore

/// The orchestrator in stream mode, end to end, the way the app drives it: a message
/// with a picture through the store, the reply read token by token from the host's
/// stream and then from the transcript under the same id, its own question answered
/// with a key on its terminal, and Escape stopping a turn. Run by hand against a dev
/// runtime whose master pane runs `orchestrator master`: REAL_STREAM_DIR names its
/// runtime folder, REAL_PICTURE a picture. Skipped without them.
@MainActor
final class RealStreamTests: XCTestCase {
    private var store: SessionStore!
    private var directory = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["REAL_STREAM_DIR"] else { throw XCTSkip("set REAL_STREAM_DIR") }
        self.directory = directory
        store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        // Read only: the transcript of the dev runtime's Claude, in the person's home.
        store.claudeHome = ClaudeHome(home: URL(fileURLWithPath: environment["REAL_CLAUDE_HOME"] ?? NSHomeDirectory()))
        await store.refresh()
        XCTAssertNotNil(store.master, "the runtime has its orchestrator")
    }

    private func state(becomes wanted: AgentState, within seconds: Double = 90) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await store.refresh()
            if store.masterState == wanted { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    /// A key of the person on the master's hidden terminal, as `TerminalHost.send(key:)`.
    private func press(_ key: String) async throws {
        let master = try XCTUnwrap(store.master?.paneID)
        let connected = expectation(description: "connected")
        let once = Locked(false)
        let stream = TerminalStream(location: store.location, target: master, size: TerminalSize(cols: 120, rows: 40, cellWidth: 8, cellHeight: 16), keepsInput: true) { events in
            if events.contains(where: { if case .connected = $0 { return true } else { return false } }) {
                once.with { done in if !done { done = true; connected.fulfill() } }
            }
        }
        stream.start()
        await fulfillment(of: [connected], timeout: 10)
        stream.input(Data(key.utf8), waits: false)
        try await Task.sleep(for: .milliseconds(500))
        stream.close()
    }

    func testTheReplyStreamsAndTheFinishedOneTakesItsPlace() async throws {
        let picture = try XCTUnwrap(ProcessInfo.processInfo.environment["REAL_PICTURE"])
        if store.masterState == .blocked { try await press("\u{1b}") }
        let ok1 = await state(becomes: .idle)
        XCTAssertTrue(ok1, "the orchestrator waits")
        let snapshots = Locked<[(Date, String)]>([])
        let byBlock = Locked<[(String, String)]>([])
        let ended = Locked(0)
        let tail = LiveTail(url: URL(fileURLWithPath: directory).appendingPathComponent("master-live.jsonl")) { reply in
            snapshots.with { $0.append((Date(), reply.blocks.map(\.text).joined(separator: "\n"))) }
            if let last = reply.blocks.last { byBlock.with { $0.append((last.id, last.text)) } }
            ended.with { $0 = reply.turnsEnded }
        }
        tail.start()
        defer { tail.stop() }
        try await Task.sleep(for: .milliseconds(500))
        let before = ended.value
        let told = await store.tellOrchestrator(
            "What word and number are written in this picture? Answer in one line, then write a short paragraph of five sentences about walruses. No tool.",
            files: [picture])
        XCTAssertEqual(told, .sent)
        let deadline = Date().addingTimeInterval(90)
        while ended.value == before && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThan(ended.value, before, "the turn ended")
        let texts = snapshots.value.map(\.1).filter { !$0.isEmpty }
        let growing = Set(texts).count
        print("STREAM snapshots with text: \(texts.count), distinct: \(growing)")
        for (date, text) in snapshots.value.prefix(12) { print("STREAM \(date.timeIntervalSince1970) \(text.count) chars") }
        XCTAssertGreaterThan(growing, 5, "the reply came in pieces, not at once")
        let final = try XCTUnwrap(texts.last)
        XCTAssertTrue(final.uppercased().contains("WALRUS") && final.contains("73"), final)
        // A block only grows: each snapshot is the beginning of the next.
        let blocks = byBlock.value
        for (a, b) in zip(blocks, blocks.dropFirst()) where a.0 == b.0 { XCTAssertTrue(b.1.hasPrefix(a.1), "\(a.1.count) -> \(b.1.count)") }

        // The transcript has the finished reply under the id of the live one, and the picture's file.
        await store.refresh()
        let url = try XCTUnwrap(store.masterTranscript)
        let transcript = ConversationTail(url: url)
        _ = transcript.read(senders: Conversation.Senders())
        let said = transcript.conversation.messages
        let mine = try XCTUnwrap(said.last { $0.kind == .you })
        XCTAssertEqual(mine.pictures, [picture])
        var live = LiveReply()
        for line in try String(contentsOfFile: directory + "/master-live.jsonl", encoding: .utf8).split(separator: "\n") {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] { live.take(object) }
        }
        let lastLive = try XCTUnwrap(live.blocks.last)
        let message = String(lastLive.id.split(separator: " ").first ?? "")
        let finished = try XCTUnwrap(said.last { $0.id.hasPrefix(message + " ") }, "the transcript has \(message)")
        XCTAssertEqual(finished.text, LiveReply.shown(lastLive.text))
        XCTAssertTrue(live.pending(besides: LiveReply.said(said)).isEmpty, "the finished reply takes the live one's place")
    }

    func testItsOwnQuestionTakesTheKeyOfTheApp() async throws {
        if store.masterState == .blocked { try await press("\u{1b}") }
        let ok2 = await state(becomes: .idle)
        XCTAssertTrue(ok2)
        let told = await store.tellOrchestrator("Use the AskUserQuestion tool to ask me which fruit I like: Mango, Kiwi or Plum. Then reply one line with my pick and nothing else.")
        XCTAssertEqual(told, .sent)
        let ok3 = await state(becomes: .blocked)
        XCTAssertTrue(ok3, "it asks")
        let question = try XCTUnwrap(store.masterQuestion, "the app reads the menu")
        print("QUESTION \(question.options)")
        let kiwi = try XCTUnwrap(question.options.firstIndex { $0.contains("Kiwi") })
        for key in question.keys(for: kiwi + 1) { try await press(key) }
        let ok4 = await state(becomes: .idle)
        XCTAssertTrue(ok4, "the answer was taken")
        let url = try XCTUnwrap(store.masterTranscript)
        let transcript = ConversationTail(url: url)
        _ = transcript.read(senders: Conversation.Senders())
        let reply = try XCTUnwrap(transcript.conversation.messages.last { $0.kind == .reply })
        XCTAssertTrue(reply.text.contains("Kiwi"), reply.text)
    }

    func testEscapeStopsATurn() async throws {
        if store.masterState == .blocked { try await press("\u{1b}") }
        let ok5 = await state(becomes: .idle)
        XCTAssertTrue(ok5)
        let told = await store.tellOrchestrator("Write the numbers from 1 to 300, each on its own line with a word after it. No tool.")
        XCTAssertEqual(told, .sent)
        let ok6 = await state(becomes: .working)
        XCTAssertTrue(ok6)
        try await Task.sleep(for: .seconds(3))
        let stopped = Date()
        try await press("\u{1b}")
        let ok7 = await state(becomes: .idle, within: 15)
        XCTAssertTrue(ok7, "Escape stopped it")
        print("STOPPED after \(Date().timeIntervalSince(stopped)) s")
    }
}
