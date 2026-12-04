import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI
import OrchestratorTestSupport

/// Claude Code's controls while the orchestrator works, in the message box: queue,
/// Send now, Stop, take back, remove, and the keys that do them.
@MainActor
final class QueueTests: XCTestCase {
    /// A runtime that keeps, in order, what the app sends to the orchestrator.
    final class Runtime: @unchecked Sendable {
        let path: String
        let listener: Int32
        let lock = NSLock()
        private var _said: [String] = []
        var said: [String] { lock.withLock { _said } }

        init(_ path: String) {
            self.path = path
            unlink(path)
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
                    answer(client)
                }
            }.start()
        }

        private func answer(_ client: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65536), data = Data()
            while !data.contains(0x0A) {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0 else { Darwin.close(client); return }
                data.append(contentsOf: buffer[0..<count])
            }
            let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let params = request?["params"] as? [String: Any] ?? [:]
            let reply: String
            switch request?["method"] as? String ?? "" {
            case "agent.prompt":
                lock.withLock { _said.append("prompt " + (params["text"] as? String ?? "")) }
                reply = "{\"id\":\"x\",\"result\":{}}\n"
            case "pane.send_text":
                lock.withLock { _said.append("keys " + (params["text"] as? String ?? "")) }
                reply = "{\"id\":\"x\",\"result\":{}}\n"
            default: reply = "{\"id\":\"x\",\"error\":{\"code\":\"busy\",\"message\":\"no\"}}\n"
            }
            _ = Array(reply.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            Darwin.close(client)
        }

        func stop() { shutdown(listener, SHUT_RDWR); Darwin.close(listener); unlink(path) }
    }

    private var runtimes: [Runtime] = []

    override func tearDown() {
        runtimes.forEach { $0.stop() }
        runtimes = []
        super.tearDown()
    }

    func make(_ state: AgentState, hosted: Bool, waiting: [LiveReply.Waiting] = [], journal: [JournalEntry] = []) -> (AppModel, Runtime) {
        let directory = "/tmp/orch-q-\(getpid())-\(UUID().uuidString.prefix(6))"
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let runtime = Runtime(directory + "/orchestrator.sock")
        runtimes.append(runtime)
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        let model = AppModel(store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "queue-\(UUID().uuidString)")!,
            messages: MessageFile(directory: URL(fileURLWithPath: directory + "/state")))
        store.show(phase: .live, rows: [], journal: journal, master: PictureTests.master, masterState: state)
        model.feed.live.show([], waiting: waiting, hosted: hosted)
        return (model, runtime)
    }

    func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func wait(_ seconds: Double = 3, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { spin(0.05) }
    }

    static let sendNow = "keys \u{18}\u{13}"

    // MARK: Enter while it works

    /// In the stream host a message written while the orchestrator works goes at once,
    /// so Claude takes it in after the running step, within the turn.
    func testEnterWhileItWorksGoesToClaudesQueueAtOnce() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true)
        story.when("the person sends while the orchestrator works")
        model.draft = "and check the tests"
        model.sendMessage()
        wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["prompt and check the tests"], "it went to Claude at once")
        story.expect(model.outbox, [], "the app holds nothing")
        story.when("the host says it waits in Claude's queue")
        model.feed.live.show([], waiting: [.init(id: "u1", text: "and check the tests")], hosted: true)
        story.expect(model.queued.map(\.place), [.claude("u1")], "it shows as queued")
    }

    /// Without the host (Claude Code in a terminal) the app holds it, as before.
    func testWithoutTheHostTheAppHoldsItUntilTheOrchestratorIsFree() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: false)
        model.draft = "later"
        model.sendMessage()
        spin(0.3)
        story.expect(runtime.said, [], "nothing went")
        story.expect(model.outbox, ["later"], "it waits in the app")
        story.expect(model.queued.map(\.place), [.app(0)], "and shows as queued")
    }

    /// Agents report to the orchestrator through the same queue. Their messages are
    /// not the person's and are not shown in the person's queue.
    func testAnAgentsReportIsNotInThePersonsQueue() {
        let story = Story()
        let report = JournalEntry(seq: 1, atMs: 1, kind: .prompted, paneID: PictureTests.master.paneID, text: "desktop: tests pass", fromPaneID: "w1:p2")
        let (model, _) = make(.working, hosted: true, waiting: [.init(id: "a", text: "desktop: tests pass"), .init(id: "b", text: "mine")], journal: [report])
        spin(0.1)
        story.expect(model.queued.map(\.id), ["b"], "only the person's message")
    }

    // MARK: Send now

    /// Send now: what is written goes too, then Claude Code's send-now key, in that
    /// order, so the message is in the queue when the key comes.
    func testSendNowSendsWhatIsWrittenThenTheKey() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true)
        model.draft = "stop that and do this"
        story.when("Send now with a message written")
        model.sendNow()
        wait { runtime.said.count == 2 }
        story.expect(runtime.said, ["prompt stop that and do this", Self.sendNow], "the message, then Ctrl X Ctrl S")
        story.expect(model.wantsSendNow, false, "done")
    }

    /// Send now on a message that already waits in Claude's queue.
    func testSendNowOnAWaitingMessageSendsOnlyTheKey() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true, waiting: [.init(id: "u1", text: "waiting")])
        model.sendNow()
        wait { runtime.said.count == 1 }
        story.expect(runtime.said, [Self.sendNow], "only the key")
    }

    /// Without the host, Send now delivers what the app holds, then the key, which
    /// Claude Code in the terminal takes as Send now.
    func testSendNowWithoutTheHostDeliversThenTheKey() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: false)
        for text in ["one", "two"] {
            model.draft = text
            model.sendMessage()
        }
        story.expect(model.outbox, ["one", "two"], "held")
        model.sendNow()
        wait(6) { runtime.said.count == 3 }
        story.expect(runtime.said, ["prompt one", "prompt two", Self.sendNow], "both, then the key")
        story.expect(model.outbox, [], "nothing held")
    }

    /// With nothing waiting and nothing written, Send now does nothing.
    func testSendNowWithNothingWaitingDoesNothing() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true)
        model.sendNow()
        spin(0.4)
        story.expect(runtime.said, [], "nothing")
    }

    // MARK: Remove, edit, take back

    func testRemoveTakesOneOutOfClaudesQueue() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true, waiting: [.init(id: "u1", text: "one"), .init(id: "u2", text: "two")])
        model.remove(model.queued[0])
        wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["keys \u{1b}_orchestrator:cancel:u1\u{1b}\\"], "the host's command names it")
        story.expect(model.queued.map(\.id), ["u2"], "it is gone from the queue at once")
    }

    func testEditBringsOneBackToTheBar() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true, waiting: [.init(id: "u1", text: "fix the typo", files: ["/tmp/a.png"])])
        model.edit(model.queued[0])
        wait { runtime.said.count == 1 }
        story.expect(model.draft, "fix the typo", "its text is back")
        story.expect(model.attachments, ["/tmp/a.png"], "with its file")
        story.expect(model.queued.isEmpty, true, "not queued any more")
    }

    /// Up takes everything that waits back to the bar, before what is written.
    func testTakeBackBringsEverythingBack() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true, waiting: [.init(id: "u1", text: "one")])
        model.outbox = ["two"]
        model.draft = "three"
        story.expect(model.takeBackQueued(), true, "something waited")
        wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["keys \u{1b}_orchestrator:cancel:u1\u{1b}\\"], "Claude's is cancelled")
        story.expect(model.draft, "one\ntwo\n\nthree", "all back, before what was written")
        story.expect(model.outbox, [], "the app holds nothing")
        story.expect(model.queued.isEmpty, true, "nothing waits")
        story.expect(model.takeBackQueued(), false, "a second Up has nothing to take")
    }

    // MARK: The keys

    func key(_ field: MessageText, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        field.keyDown(with: event)
    }

    func field(_ model: AppModel) -> MessageText {
        let field = MessageText()
        field.model = model
        model.messageText = field
        return field
    }

    func type(_ field: MessageText, _ text: String) {
        field.insertText(text, replacementRange: field.selectedRange())
    }

    func testCtrlEnterIsSendNow() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true)
        let text = field(model)
        type(text, "now")
        key(text, MessageText.Key.returnKey, .control, "\r")
        wait { runtime.said.count == 2 }
        story.expect(runtime.said, ["prompt now", Self.sendNow], "Ctrl Enter")
    }

    func testCtrlXCtrlSIsSendNowAndCtrlXEnterSends() {
        let story = Story()
        let (model, runtime) = make(.working, hosted: true)
        let text = field(model)
        type(text, "chord")
        key(text, MessageText.Key.x, .control, "\u{18}")
        key(text, MessageText.Key.s, .control, "\u{13}")
        wait { runtime.said.count == 2 }
        story.expect(runtime.said, ["prompt chord", Self.sendNow], "Ctrl X Ctrl S")
        type(text, "queued only")
        key(text, MessageText.Key.x, .control, "\u{18}")
        key(text, MessageText.Key.returnKey, [], "\r")
        wait { runtime.said.count == 3 }
        story.expect(runtime.said.last, "prompt queued only", "Ctrl X Enter queues, no send now")
        spin(0.3)
        story.expect(runtime.said.count, 3, "and no key after it")
    }

    func testUpOnTheFirstLineTakesTheQueueBack() {
        let story = Story()
        let (model, _) = make(.working, hosted: true, waiting: [.init(id: "u1", text: "back to me")])
        let text = field(model)
        key(text, MessageText.Key.up, [], "\u{F700}")
        story.expect(text.string, "back to me", "Up took it back")
        story.expect(model.queued.isEmpty, true, "nothing waits")
    }

    func testUpWithNothingQueuedIsTheHistory() {
        let story = Story()
        let (model, _) = make(.idle, hosted: true)
        model.sent = ["what I sent"]
        let text = field(model)
        key(text, MessageText.Key.up, [], "\u{F700}")
        story.expect(text.string, "what I sent", "history")
    }

    func testNewlineKeysOfClaudeCode() {
        let story = Story()
        let (model, runtime) = make(.idle, hosted: true)
        let text = field(model)
        type(text, "one")
        key(text, MessageText.Key.j, .control, "\n")
        type(text, "two\\")
        key(text, MessageText.Key.returnKey, [], "\r")
        type(text, "three")
        story.expect(text.string, "one\ntwo\nthree", "Ctrl J and a backslash before Enter break the line")
        spin(0.3)
        story.expect(runtime.said, [], "nothing was sent")
    }

    func testCtrlCClearsWhenIdleAndUpBringsItBack() {
        let story = Story()
        let (model, _) = make(.idle, hosted: true)
        let text = field(model)
        type(text, "half a thought")
        key(text, MessageText.Key.c, .control, "\u{03}")
        story.expect(text.string, "", "cleared")
        key(text, MessageText.Key.up, [], "\u{F700}")
        story.expect(text.string, "half a thought", "kept in the history")
    }

    func testEscapeTwiceClearsWhenIdle() {
        let story = Story()
        let (model, _) = make(.idle, hosted: true)
        let text = field(model)
        type(text, "draft")
        key(text, MessageText.Key.escape, [], "\u{1b}")
        story.expect(text.string, "draft", "one Escape keeps it")
        story.expect(model.escapeAgain, true, "and says esc again to clear")
        key(text, MessageText.Key.escape, [], "\u{1b}")
        story.expect(text.string, "", "the second clears it")
        key(text, MessageText.Key.escape, [], "\u{1b}")
        spin(MessageText.chordTime / 2)
        type(text, "slow")
        key(text, MessageText.Key.escape, [], "\u{1b}")
        spin(AppModel.twice + 0.2)
        key(text, MessageText.Key.escape, [], "\u{1b}")
        story.expect(text.string, "slow", "two slow presses do not clear")
    }

    // MARK: What is seen

    func testTheHintsSpeakClaudeCodesKeys() {
        let story = Story()
        story.expect(EntryHints.line(working: false, queued: false, escapeAgain: false, inProject: false), nil, "idle: none")
        story.expect(EntryHints.line(working: true, queued: false, escapeAgain: false, inProject: false), "esc to interrupt", "working")
        story.expect(EntryHints.line(working: true, queued: true, escapeAgain: false, inProject: false),
            "esc to interrupt · ctrl+enter to send now · ↑ to edit queued", "working with a queue")
        story.expect(EntryHints.line(working: true, queued: false, escapeAgain: false, inProject: true), "⌘. to interrupt", "in a project Escape is the editor's")
        story.expect(EntryHints.line(working: false, queued: false, escapeAgain: true, inProject: false), "esc again to clear", "second Escape")
    }

    /// Command Period stops the agent whose page is shown, and says so in the menu.
    func testCommandPeriodStopsTheShownAgent() {
        let story = Story()
        let model = PictureTests().model(rows: CrewShotsTests.rows())
        story.expect(model.shownWorkingAgent == nil, true, "no page: the orchestrator")
        model.select("w1:p2")
        story.expect(model.shownWorkingAgent?.id, "w1:p2", "the working agent's page")
        model.select("w1:p4")
        story.expect(model.shownWorkingAgent == nil, true, "a done agent has nothing to stop")
    }

    /// The box while the orchestrator works with two messages queued: the queued pills
    /// with their actions, Stop in the place of Send, and the hints. Light and dark.
    func testTheQueueStopAndHintsAreDrawn() throws {
        let story = Story()
        Probes.on = true
        defer { Probes.on = false }
        let model = PictureTests().model(rows: CrewShotsTests.rows())
        model.feed.show(CrewShotsTests.conversation())
        model.feed.live.show([], waiting: [
            .init(id: "u1", text: "Also run the UI suite once the core suite passes."),
            .init(id: "u2", text: "And tell me which tests are slow."),
        ], hosted: true)
        let folder = Story.runFolder?.appendingPathComponent("composer-shots")
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, dark) in [("queue-light", false), ("queue-dark", true)] {
            let image = PictureTests.render(model, size: NSSize(width: 1280, height: 820), dark: dark)
            XCTAssertTrue(PictureTests.isDrawn(image))
            if let folder { try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png")) }
        }
        let names = Set(Probes.last.map(\.name))
        story.expect(names.contains("stop"), true, "Stop stands in the place of Send")
        story.expect(names.contains("send"), false, "Send is not there with nothing written")
        story.expect(Probes.last.filter { $0.name == "queued" }.count, 2, "both queued messages")
        story.expect(names.contains("hints"), true, "the hint line")
        model.draft = "more"
        model.select("w1:p2")
        let page = PictureTests.render(model, size: NSSize(width: 1280, height: 820), dark: false)
        if let folder { try page.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("agent-stop-light.png")) }
        story.expect(Set(Probes.last.map(\.name)).contains("agent-stop"), true, "an agent's page has Stop")
    }
}
