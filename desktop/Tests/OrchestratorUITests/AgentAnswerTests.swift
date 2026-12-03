import OrchestratorCore
import XCTest

@testable import OrchestratorUI

/// An agent's card answer goes to the orchestrator once. Dec 3: Claude Code's own
/// safety question counts down ("will automatically block this request in 1:56"), its
/// text changed each second, the card forgot its answer and offered its buttons again,
/// and three clicks reached the orchestrator, two after the question had ended.
@MainActor
final class AgentAnswerTests: XCTestCase {
    private func question(_ clock: String) -> Question {
        Question(
            text: ["Dangerous rm operation on possibly-empty variable path", "",
                "Claude Code will automatically block this request in \(clock), to avoid holding up an unattended session", "",
                "Do you want to proceed?"],
            options: ["Yes", "No"])
    }

    private func row(_ question: Question?) -> AgentRow {
        AgentRow(
            id: "w1:p7", number: 1, name: "streamfix", kind: "claude", task: "Fix the stream.",
            state: question == nil ? .working : .needsYou, since: Date(), repo: "orchestrator", branch: "stream-fix", cwd: "/tmp",
            question: question)
    }

    private func setUp(_ question: Question?, master: AgentState) -> (AppModel, SessionStore) {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        addTeardownBlock { pool.closeAll() }
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "agent-answer-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        store.show(phase: .live, rows: [row(question)], journal: [], master: PictureTests.master, masterState: master)
        return (model, store)
    }

    func testACountdownIsTheSameQuestionEachSecond() {
        XCTAssertEqual(question("1:56").fingerprint, question("1:55").fingerprint)
        XCTAssertEqual(question("9s").fingerprint, question("8s").fingerprint)
        XCTAssertEqual(question("10 seconds").fingerprint, question("9 seconds").fingerprint)
        // Other numbers still make another question.
        let one = Question(text: ["Delete file1 in 5 files?"], options: ["Yes", "No"])
        let two = Question(text: ["Delete file2 in 6 files?"], options: ["Yes", "No"])
        XCTAssertNotEqual(one.fingerprint, two.fingerprint)
    }

    func testTheCardKeepsItsAnswerAndASecondClickAddsNothing() {
        let (model, store) = setUp(question("1:56"), master: .working)
        model.answerAgent(store.rows[0], option: 1)
        XCTAssertEqual(model.outbox, ["Answer streamfix with 1 (Yes)."])
        // A second later the clock says another time: the card still shows it as sent.
        store.show(phase: .live, rows: [row(question("1:55"))], journal: [], master: PictureTests.master, masterState: .working)
        XCTAssertEqual(model.answered["w1:p7"], store.rows[0].question?.fingerprint, "the card should still say Answer sent")
        model.answerAgent(store.rows[0], option: 1)
        XCTAssertEqual(model.outbox, ["Answer streamfix with 1 (Yes)."], "the same answer should be queued once")
    }

    func testAQueuedAnswerWhoseQuestionEndedIsNotSent() {
        let (model, store) = setUp(question("1:56"), master: .working)
        model.answerAgent(store.rows[0], option: 1)
        // The question ends by itself while the orchestrator works, then it is free.
        store.show(phase: .live, rows: [row(nil)], journal: [], master: PictureTests.master, masterState: .idle)
        model.orchestratorChanged(to: .idle)
        XCTAssertTrue(model.outbox.isEmpty)
        XCTAssertNil(model.sending, "nothing should be sent")
        XCTAssertEqual(model.notice, "The question that answer was for has ended, so it was not sent.")
    }

    func testAQueuedAnswerWhoseQuestionStandsIsSent() {
        let (model, store) = setUp(question("1:56"), master: .working)
        model.answerAgent(store.rows[0], option: 1)
        store.show(phase: .live, rows: [row(question("1:40"))], journal: [], master: PictureTests.master, masterState: .idle)
        model.orchestratorChanged(to: .idle)
        XCTAssertEqual(model.sending, "Answer streamfix with 1 (Yes).", "it should go to the orchestrator")
    }
}
