import OrchestratorCore
import XCTest

@testable import OrchestratorUI

/// The orchestrator's own question card, end to end on a real Claude Code in stream mode,
/// the way the person uses it: the card names the question, a pick on the card goes to
/// the master's hidden terminal as its key, and an ask of several questions moves the
/// card to the one on screen. Run by hand against a dev runtime whose master pane runs
/// `orchestrator master`: REAL_STREAM_DIR names its runtime folder, REAL_CLAUDE_HOME the
/// home whose transcripts it reads. Skipped without them.
@MainActor
final class RealCardTests: XCTestCase {
    private var model: AppModel!
    private var store: SessionStore!
    private var pool: TerminalPool!

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["REAL_STREAM_DIR"], let home = environment["REAL_CLAUDE_HOME"] else {
            throw XCTSkip("set REAL_STREAM_DIR and REAL_CLAUDE_HOME")
        }
        let location = RuntimeLocation(directory: URL(fileURLWithPath: directory))
        store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        store.claudeHome = ClaudeHome(home: URL(fileURLWithPath: home))
        pool = TerminalPool(location: location, metal: false)
        model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "realcard-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        await store.refresh()
        XCTAssertNotNil(store.master)
        if store.masterState == .blocked { model.dismissMasterQuestion() }
        let idle = await until { self.store.masterState == .idle }
        XCTAssertTrue(idle, "the orchestrator waits")
    }

    override func tearDown() async throws {
        pool?.closeAll()
    }

    /// Refreshes the store and reads the transcript until `done`.
    private func until(_ seconds: Double = 90, _ done: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await store.refresh()
            model.feed.read()
            try? await Task.sleep(for: .milliseconds(400))
            if done() { return true }
        }
        return false
    }

    private var lastReply: String {
        model.feed.conversation.messages.last { $0.kind == .reply }?.text ?? ""
    }

    private func pick(_ label: String) throws {
        let part = try XCTUnwrap(model.shownMasterAsk?.part, "the card shows a question")
        let index = try XCTUnwrap(part.options.firstIndex { $0.contains(label) }, "\(part.options)")
        let shown = try XCTUnwrap(model.shownMasterQuestion)
        model.notice = nil
        model.answerMaster(index + 1, shown: shown)
        XCTAssertNil(model.notice, "the card sent it")
    }

    func testTheCardAnswersItsQuestion() async throws {
        let told = await store.tellOrchestrator("Use the AskUserQuestion tool to ask me which fruit I like: Mango, Kiwi or Plum. Then reply one line with my pick and nothing else.")
        XCTAssertEqual(told, .sent)
        let asks = await until { self.store.masterState == .blocked && self.model.shownMasterAsk != nil }
        XCTAssertTrue(asks, "the card shows the question")
        try pick("Plum")
        let done = await until { self.store.masterState == .idle && self.lastReply.contains("Plum") }
        XCTAssertTrue(done, "the answer was taken: \(lastReply)")
        XCTAssertNotEqual(model.notice, "The orchestrator did not take that answer. Pick again, or dismiss the question.")
    }

    func testTheCardFollowsAnAskOfTwoQuestions() async throws {
        let told = await store.tellOrchestrator(
            "Call the AskUserQuestion tool ONCE with TWO questions in it: first \"Which fruit do you like?\" with options Mango, Kiwi, Plum, and second \"Which color do you like?\" with options Red, Blue, Green. Then reply one line naming both picks and nothing else.")
        XCTAssertEqual(told, .sent)
        let first = await until { self.store.masterState == .blocked && self.model.shownMasterAsk?.part.question.contains("fruit") == true }
        XCTAssertTrue(first, "the card shows the first question")
        let firstID = model.shownMasterQuestion
        try pick("Kiwi")
        let second = await until { self.model.shownMasterAsk?.part.question.contains("color") == true }
        XCTAssertTrue(second, "the card moved to the second question, it shows \(model.shownMasterAsk?.part.question ?? "none")")
        XCTAssertNotEqual(model.shownMasterQuestion, firstID)
        try pick("Blue")
        let done = await until { self.store.masterState == .idle && self.lastReply.contains("Kiwi") && self.lastReply.contains("Blue") }
        XCTAssertTrue(done, "both answers were taken: \(lastReply)")
        XCTAssertNotEqual(model.notice, "The orchestrator did not take that answer. Pick again, or dismiss the question.")
    }
}
