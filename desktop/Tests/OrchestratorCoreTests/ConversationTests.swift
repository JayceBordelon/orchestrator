import Foundation
import XCTest

@testable import OrchestratorCore

/// The orchestrator's conversation from its transcript, the plain sentences of the
/// sidebar and the names of models.
final class ConversationTests: XCTestCase {
    private func line(_ type: String, _ content: Any, id: String = UUID().uuidString, at seconds: Double = 0, extra: [String: Any] = [:]) -> [String: Any] {
        let stamp = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_796_000_000 + seconds))
        var out: [String: Any] = ["type": type, "uuid": id, "timestamp": stamp, "message": ["id": id, "content": content]]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    // MARK: The reader

    func testWhatIsSaidIsAMessageAndToolsFoldIntoWork() {
        var said = Conversation()
        said.take(line("user", "close what is done", at: 0))
        XCTAssertEqual(said.messages.map(\.kind), [.you])
        XCTAssertEqual(said.work?.began, Date(timeIntervalSince1970: 1_796_000_000))
        said.take(line("assistant", [["type": "thinking", "thinking": "hm"]], at: 1))
        said.take(line("assistant", [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "rm -rf /tmp/x", "description": "List the agents"]]], at: 2))
        XCTAssertEqual(said.work?.steps, ["List the agents"])
        XCTAssertEqual(said.work?.waits, true)
        said.take(line("user", [["type": "tool_result", "tool_use_id": "t1", "content": "secret output"]], at: 3))
        XCTAssertEqual(said.work?.waits, false)
        XCTAssertEqual(said.messages.count, 1, "a tool's answer is no message")
        said.take(line("assistant", [["type": "text", "text": "Nothing is done yet."]], at: 4))
        XCTAssertEqual(said.messages.map(\.kind), [.you, .reply])
        XCTAssertNil(said.work, "the work line goes once it answered")
        XCTAssertFalse(said.messages.contains { $0.text.contains("rm -rf") || $0.text.contains("secret") })
    }

    /// A message sent while Claude worked is recorded as a queued command when the
    /// running turn takes it in. It is the person's message, and the work goes on.
    func testAMessageTakenInMidTurnIsTheirs() {
        var said = Conversation()
        said.take(line("user", "run the three commands", at: 0))
        said.take(line("assistant", [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 5", "description": "Wait"]]], at: 1))
        said.take(["type": "attachment", "uuid": "q1", "timestamp": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_796_000_002)),
            "attachment": ["type": "queued_command", "prompt": "also say PINEAPPLE", "commandMode": "prompt"]])
        XCTAssertEqual(said.messages.map(\.text), ["run the three commands", "also say PINEAPPLE"])
        XCTAssertEqual(said.messages.last?.kind, .you)
        XCTAssertEqual(said.work?.steps, ["Wait"], "the work of the turn goes on")
        said.take(["type": "attachment", "uuid": "q2", "attachment": ["type": "queued_command", "prompt": "/compact", "commandMode": "bash"]])
        XCTAssertEqual(said.messages.count, 2, "a command of another kind is no message")
    }

    /// What the person pasted is their message: Claude Code records a paste with marks
    /// around it, and the message was dropped as the program's own (Dec 2, 18:39).
    func testAPastedMessageIsShown() {
        var said = Conversation()
        said.take(line("user", "\n\n<pasted_content id=\"e5d8\">\nhello\nwhy are you stuck\n</pasted_content id=\"e5d8\">", at: 0))
        XCTAssertEqual(said.messages.map(\.kind), [.you])
        XCTAssertEqual(said.messages.first?.text, "hello\nwhy are you stuck")
    }

    /// A picture sent with a message is shown as the picture, not as "[Image #1]", and
    /// the program's own line that names its file gives the picture its file (Dec 3).
    func testAPictureComesWithItsMessage() {
        var said = Conversation()
        said.take(line("user", [
            ["type": "text", "text": "[Image #1] [Image #2] What is in these?"],
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AA=="]],
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AA=="]],
        ], at: 0))
        XCTAssertEqual(said.messages.first?.text, "What is in these?")
        XCTAssertEqual(said.messages.first?.pictures, ["", ""])
        said.take(line("user", [["type": "text", "text": "[Image: source: /tmp/pictures/one.png]"]], at: 1, extra: ["isMeta": true]))
        said.take(line("user", [["type": "text", "text": "[Image: source: /tmp/pictures/two.png]"]], at: 2, extra: ["isMeta": true]))
        // One more than there were pictures changes nothing.
        said.take(line("user", [["type": "text", "text": "[Image: source: /tmp/pictures/three.png]"]], at: 3, extra: ["isMeta": true]))
        XCTAssertEqual(said.messages.count, 1, "the program's lines are not messages")
        XCTAssertEqual(said.messages.first?.pictures, ["/tmp/pictures/one.png", "/tmp/pictures/two.png"])
        // A picture alone is a message too.
        said.take(line("user", [["type": "text", "text": "[Image #3]"], ["type": "image", "source": [:]]], at: 4))
        XCTAssertEqual(said.messages.last?.text, "")
        XCTAssertEqual(said.messages.last?.pictures.count, 1)
        // Other meta lines stay unseen and touch nothing.
        said.take(line("user", "hi", at: 5, extra: ["isMeta": true]))
        XCTAssertEqual(said.messages.count, 2)
    }

    func testTheProgramsOwnLinesAreNeverShown() {
        var said = Conversation()
        // A command the person ran is shown, as one quiet item (SlashCommandsTests). Its
        // caveat and anything else in tags is not.
        said.take(line("user", "<local-command-caveat>The command below was run</local-command-caveat>"))
        said.take(line("user", "<system-reminder>be nice</system-reminder>"))
        said.take(line("user", "Caveat: the messages below were generated"))
        said.take(line("user", "[Request interrupted by user]"))
        said.take(line("user", "hi", extra: ["isMeta": true]))
        said.take(line("assistant", [["type": "text", "text": "side"]], extra: ["isSidechain": true]))
        said.take(line("assistant", [["type": "text", "text": "No response requested."]]))
        said.take(["type": "system", "content": "Baked for 3s"])
        said.take(["type": "summary", "summary": "x"])
        XCTAssertTrue(said.messages.isEmpty, "\(said.messages)")
    }

    func testTheRuntimesRuleHeaderIsTakenOff() {
        var said = Conversation()
        said.take(line("user", "[Orchestrator] You are an agent in the orchestrator's runtime. Run `orchestrator rules` before you start, and follow them.\n\nFix the bug"))
        XCTAssertEqual(said.messages.first?.text, "Fix the bug")
    }

    func testAnAgentsMessageIsAReportNotYourInput() throws {
        let journal = try JSONDecoder().decode([JournalEntry].self, from: Data("""
            [{"seq":1,"at_ms":1,"kind":"prompted","pane_id":"w1:p1","from_pane_id":"w1:p7","text":"breaker: done"},
             {"seq":2,"at_ms":2,"kind":"prompted","pane_id":"w1:p1","text":"what is next"}]
            """.utf8))
        let senders = Conversation.Senders(journal: journal, master: "w1:p1")
        var said = Conversation()
        said.take(line("user", "breaker: done"), senders: senders)
        said.take(line("user", "what is next"), senders: senders)
        XCTAssertEqual(said.messages.map(\.kind), [.reported(from: "w1:p7"), .you])
    }

    func testOneAnswerInSeveralLinesIsOneMessage() {
        var said = Conversation()
        let message = ["id": "msg_1", "content": [["type": "text", "text": "Hello."]]] as [String: Any]
        said.take(["type": "assistant", "uuid": "a", "message": message])
        said.take(["type": "assistant", "uuid": "b", "message": message])
        XCTAssertEqual(said.messages.count, 1)
    }

    func testRepliesKeepTheirLinesAndLoseControlCharacters() {
        var said = Conversation()
        said.take(line("assistant", [["type": "text", "text": "One.\n\n- a\u{1b}[31m\n- b\u{202E}"]]))
        let text = said.messages.first?.text ?? ""
        XCTAssertEqual(text.components(separatedBy: "\n").count, 4)
        XCTAssertFalse(text.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E })
    }

    func testItsOwnQuestionWaitsUntilItsAnswer() {
        var said = Conversation()
        said.take(line("assistant", [["type": "tool_use", "id": "q1", "name": "AskUserQuestion", "input": [
            "questions": [["question": "Which branch?", "options": [["label": "main"], ["label": "redesign"]]]],
        ]]]))
        XCTAssertEqual(said.asked, Conversation.Asked(id: "q1", question: "Which branch?", options: ["main", "redesign"]))
        said.take(line("user", [["type": "tool_result", "tool_use_id": "q1", "content": "main"]]))
        XCTAssertNil(said.asked)
    }

    func testStepsSayNoCommandOrPath() {
        XCTAssertEqual(Conversation.step("Read", ["file_path": "/Users/me/secret/plan.md"]), "Read plan.md")
        XCTAssertEqual(Conversation.step("Edit", ["file_path": "/a/b/c.swift"]), "Edited c.swift")
        XCTAssertEqual(Conversation.step("Bash", ["command": "curl https://x"]), "Ran a command")
        XCTAssertEqual(Conversation.step("mcp__gmail__send", [:]), "Used a connector")
    }

    func testOnlyTheNewestAreKept() {
        var said = Conversation()
        for index in 0..<(Conversation.most + 50) { said.take(line("user", "message \(index)")) }
        XCTAssertEqual(said.messages.count, Conversation.most)
        XCTAssertEqual(said.messages.last?.text, "message \(Conversation.most + 49)")
    }

    // MARK: The tail

    func testTheTailReadsEachByteOnceAndWaitsForAWholeLine() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("s.jsonl")
        let first = json(line("user", "one")) + "\n"
        let second = json(line("assistant", [["type": "text", "text": "two"]]))
        try (first + second.prefix(20)).write(to: url, atomically: false, encoding: .utf8)
        let tail = ConversationTail(url: url)
        XCTAssertTrue(tail.read())
        XCTAssertEqual(tail.conversation.messages.map(\.text), ["one"])
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data((second.dropFirst(20) + "\n").utf8))
        try handle.close()
        XCTAssertTrue(tail.read())
        XCTAssertEqual(tail.conversation.messages.map(\.text), ["one", "two"])
        XCTAssertFalse(tail.read(), "nothing new, nothing changed")
        // Replaced by a shorter file: from the start.
        try (json(line("user", "fresh")) + "\n").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(tail.read())
        XCTAssertEqual(tail.conversation.messages.map(\.text), ["fresh"])
    }

    func testABadLineIsSkipped() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try ("{not json\n\u{0}\u{1}\n" + json(line("user", "fine")) + "\n").write(to: url, atomically: true, encoding: .utf8)
        let tail = ConversationTail(url: url)
        tail.read()
        XCTAssertEqual(tail.conversation.messages.map(\.text), ["fine"])
    }

    /// 250 ms per event: a large transcript read once off the main thread, and each
    /// event after that only what it added.
    func testALargeTranscriptIsQuickAndAnEventIsQuicker() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        var text = ""
        let filler = String(repeating: "lorem ipsum ", count: 300)
        for index in 0..<6000 {
            text += json(line(index % 3 == 0 ? "user" : "assistant", index % 3 == 0 ? "ask \(index)" : [["type": "text", "text": "\(index) \(filler)"]])) + "\n"
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
        let tail = ConversationTail(url: url)
        var begin = CFAbsoluteTimeGetCurrent()
        tail.read()
        let whole = CFAbsoluteTimeGetCurrent() - begin
        XCTAssertLessThan(whole, 3, "a file of \(text.utf8.count / 1_000_000) MB")
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data((json(line("assistant", [["type": "text", "text": "the newest"]])) + "\n").utf8))
        try handle.close()
        begin = CFAbsoluteTimeGetCurrent()
        tail.read()
        let event = CFAbsoluteTimeGetCurrent() - begin
        XCTAssertLessThan(event, 0.25)
        XCTAssertEqual(tail.conversation.messages.last?.text, "the newest")
    }

    // MARK: Sentences

    func testASentenceHasNoPathHashVersionOrRelay() {
        XCTAssertEqual(Gist.clean("From master: the switch is DONE (switch.log 15:02: new runtime runs, /Applications/Orchestrator.app 0.9.5.93b09f21 installed)"),
            "The switch is DONE")
        XCTAssertEqual(Gist.clean("Fixing the trust prompt answer (B-answer, 93b09f21)"), "Fixing the trust prompt answer")
        XCTAssertEqual(Gist.clean("Editing ~/Personal/orchestrator/src/main.rs now"), "Editing now")
        XCTAssertEqual(Gist.clean("Cells running, 3 of 112 parts started"), "Cells running, 3 of 112 parts started")
        XCTAssertEqual(Gist.clean("session 6b6187a5-92ac-42c4-aaff-5de2082b779c is up"), "Session is up")
        XCTAssertEqual(Gist.clean("/a/b/c"), "")
        XCTAssertEqual(Gist.clean("rust suite 2939/2939 on v0.9.5"), "Rust suite 2939/2939 on")
    }

    func testALongSentenceIsShortWithWholeWords() {
        let long = Array(repeating: "word", count: 80).joined(separator: " ")
        let short = Gist.clean(long)
        XCTAssertLessThanOrEqual(short.count, Gist.most)
        XCTAssertTrue(short.hasSuffix("…"))
        XCTAssertFalse(short.dropLast().hasSuffix("wor"))
        let sentences = "The suite is green. The window run is next and will take about ten minutes, then the report goes out to master."
        XCTAssertEqual(Gist.clean(sentences, most: 60), "The suite is green.")
    }

    func testARowSaysTheMostThatIsPlain() {
        var row = AgentRow(id: "a", name: "docs", task: "Update the reference.", state: .working,
            activity: "Reading docs/config-reference.json", since: Date())
        XCTAssertEqual(Gist.of(row), "Update the reference.", "one word left says too little")
        row.progress = AgentProgress(done: 1, total: 3, now: "From master: writing the keys section")
        XCTAssertEqual(Gist.of(row), "Writing the keys section")
        row.state = .needsYou
        row.question = Question(text: ["Do you trust the files in this folder?"], options: ["Yes", "No"])
        XCTAssertEqual(Gist.of(row), "Do you trust the files in this folder?")
    }

    // MARK: Models

    func testAModelHasItsPlainName() {
        XCTAssertEqual(ModelName.plain("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(ModelName.plain("claude-sonnet-5-5-20261001"), "Sonnet 5.5")
        XCTAssertEqual(ModelName.plain("claude-haiku-5-5"), "Haiku 5.5")
        XCTAssertEqual(ModelName.plain("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(ModelName.plain("claude-opus-5-5[1m]"), "Opus 5.5")
        XCTAssertEqual(ModelName.plain("us.anthropic.claude-sonnet-4-5-20250929-v1:0"), "Sonnet 4.5")
        XCTAssertEqual(ModelName.plain("claude-3-5-sonnet-20241022"), "Sonnet 3.5")
        XCTAssertEqual(ModelName.plain("opus"), "Opus")
        XCTAssertNil(ModelName.plain("<synthetic>"))
        XCTAssertNil(ModelName.plain("gpt-5"))
        XCTAssertNil(ModelName.plain(nil))
    }

    func testTheModelOfAStartIsReadFromItsArguments() {
        XCTAssertEqual(ModelName.fromArguments(["claude", "--dangerously-skip-permissions", "--model", "claude-sonnet-5-5"]), "Sonnet 5.5")
        XCTAssertEqual(ModelName.fromArguments(["claude", "--model=opus"]), "Opus")
        XCTAssertNil(ModelName.fromArguments(["claude"]))
    }

    func testTheLastModelIsReadFromTheEndOfATranscript() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = [
            json(["type": "assistant", "message": ["model": "claude-sonnet-5-5", "content": []]]),
            json(["type": "assistant", "message": ["model": "<synthetic>", "content": []]]),
            json(["type": "assistant", "isSidechain": true, "message": ["model": "claude-haiku-5-5", "content": []]]),
            json(["type": "assistant", "message": ["model": "claude-opus-5-5", "content": []]]),
            json(["type": "user", "message": ["content": "hi"]]),
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
        XCTAssertEqual(ModelName.plain(Transcript.lastModel(url, size: size)), "Opus 5.5")
    }
}
