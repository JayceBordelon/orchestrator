import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI
import OrchestratorTestSupport

/// Claude Code's queue controls end to end: the app's own model on a runtime whose
/// orchestrator is real Claude Code in the stream host. A message queued during a
/// turn lands mid turn, Send now (Ctrl Enter in the message field) interrupts and
/// sends, Escape stops and what waits goes next, Up takes the queue back to edit.
/// Run by `scripts/composer-live-proof`, which makes the runtime under /tmp:
/// REAL_QUEUE_DIR names its folder. Skipped without it.
@MainActor
final class RealQueueTests: XCTestCase {
    private var model: AppModel!
    private var directory = ""
    private var field: MessageText!

    /// A task with three steps of a few seconds each, so there is a turn to queue into.
    static let task = "Run the shell command `sleep 4; echo one`, then `sleep 4; echo two`, then `sleep 4; echo three`, one Bash call at a time, then say done."

    override func setUp() async throws {
        guard let directory = ProcessInfo.processInfo.environment["REAL_QUEUE_DIR"] else { throw XCTSkip("set REAL_QUEUE_DIR") }
        self.directory = directory
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        store.claudeHome = ClaudeHome(home: URL(fileURLWithPath: NSHomeDirectory()))
        model = AppModel(store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "real-queue-\(UUID().uuidString)")!,
            messages: MessageFile(directory: URL(fileURLWithPath: directory + "/app-state-\(UUID().uuidString.prefix(6))")))
        field = MessageText()
        field.model = model
        model.messageText = field
        await store.refresh()
        XCTAssertNotNil(store.master, "the runtime has its orchestrator")
        let free = await until(90) { self.model.store.masterState == .idle || self.model.store.masterState == .done }
        XCTAssertTrue(free, "it is free")
    }

    /// Polls the runtime and the run loop until it holds.
    private func until(_ seconds: Double, _ holds: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await model.store.refresh()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if holds() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return holds()
    }

    /// The stream as the host wrote it.
    private var live: [[String: Any]] {
        let file = URL(fileURLWithPath: directory).appendingPathComponent(LiveFeed.file)
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private func count(_ type: String, _ subtype: String? = nil) -> Int {
        live.filter { $0["type"] as? String == type && (subtype == nil || $0["subtype"] as? String == subtype) }.count
    }

    /// Tool calls of the orchestrator in the stream so far.
    private var toolCalls: Int {
        live.filter { line in
            guard line["type"] as? String == "assistant", let message = line["message"] as? [String: Any] else { return false }
            return (message["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "tool_use" }
        }.count
    }

    private func type(_ text: String) {
        field.insertText(text, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
    }

    private func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        field.keyDown(with: event)
    }

    /// Starts the long turn and queues one message into it, as the person types it.
    private func queueDuringATurn(_ story: Story, _ text: String) async -> String? {
        let results = count("result")
        let steps = toolCalls
        story.when("the person asks for three slow steps")
        type(Self.task)
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(60) { self.model.store.masterState == .working && self.toolCalls > steps && self.count("result") == results },
            "the turn runs its first step")
        story.when("the person sends \"\(text)\" while it works")
        type(text)
        press(MessageText.Key.returnKey, [], "\r")
        let queued = await until(20) { self.model.queued.contains { Outgoing($0.encoded).text == text && $0.id.count == 36 } }
        story.expect(queued, "it shows as queued, in Claude's queue")
        story.expect(model.store.masterState, .working, "the turn still runs")
        return model.queued.first { Outgoing($0.encoded).text == text }?.id
    }

    func testAQueuedMessageLandsMidTurn() async {
        let story = Story()
        let word = "PINEAPPLE\(Int.random(in: 100...999))"
        guard let uuid = await queueDuringATurn(story, "When you finish, also say \(word).") else { return }
        let results = count("result")
        story.expect(await until(40) { self.model.queued.isEmpty && self.count("result") == results },
            "Claude took it in while the turn still ran")
        story.expect(live.contains { $0["type"] as? String == "command_lifecycle" && $0["command_uuid"] as? String == uuid && $0["state"] as? String == "started" },
            "its lifecycle says started")
        story.expect(await until(60) { self.count("result") > results }, "the turn ended")
        story.expect(await until(20) { self.model.feed.conversation.messages.contains { $0.kind == .you && $0.text.contains(word) } },
            "the transcript shows it as the person's")
        story.expect(await until(20) { self.model.feed.conversation.messages.contains { $0.kind == .reply && $0.text.contains(word) } },
            "and the same turn answered it")
        story.expect(count("result"), results + 1, "in one turn")
    }

    func testSendNowInterruptsAndSends() async {
        let story = Story()
        let word = "MANGO\(Int.random(in: 100...999))"
        guard await queueDuringATurn(story, "Say only \(word).") != nil else { return }
        let results = count("result")
        story.when("Ctrl Enter")
        press(MessageText.Key.returnKey, .control, "\r")
        story.expect(await until(15) { self.count("result") > results }, "the running turn made way at once")
        story.expect(await until(10) { self.model.queued.isEmpty }, "the queue is empty")
        story.expect(await until(60) { self.count("result") > results + 1 }, "the queued message got a turn of its own")
        story.expect(await until(20) { self.model.feed.conversation.messages.contains { $0.kind == .reply && $0.text.contains(word) } },
            "and was answered")
    }

    func testEscapeStopsAndWhatWaitsGoesNext() async {
        let story = Story()
        let word = "KIWI\(Int.random(in: 100...999))"
        guard await queueDuringATurn(story, "Say only \(word).") != nil else { return }
        let stops = count("result", "error_during_execution")
        story.when("Escape")
        press(MessageText.Key.escape, [], "\u{1b}")
        story.expect(await until(15) { self.count("result", "error_during_execution") > stops }, "the turn stopped")
        story.expect(await until(60) { self.model.feed.conversation.messages.contains { $0.kind == .reply && $0.text.contains(word) } },
            "what waited went next, as in Claude Code")
    }

    func testUpTakesTheQueueBackToEdit() async {
        let story = Story()
        let text = "Say only BANANA."
        guard let uuid = await queueDuringATurn(story, text) else { return }
        story.when("Up in the empty field")
        press(MessageText.Key.up, [], "\u{F700}")
        story.expect(field.string, text, "the text is back to edit")
        story.expect(await until(10) { self.live.contains { $0["type"] as? String == "command_lifecycle" && $0["command_uuid"] as? String == uuid && $0["state"] as? String == "cancelled" } },
            "Claude cancelled it")
        story.expect(model.queued.isEmpty, true, "nothing waits")
        story.when("Escape stops the rest of the turn")
        press(MessageText.Key.escape, [], "\u{1b}")
        _ = await until(30) { self.model.store.masterState != .working }
        story.expect(model.feed.conversation.messages.contains { $0.text.contains("BANANA") }, false, "it was never sent")
        field.insertText("", replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
    }
}
