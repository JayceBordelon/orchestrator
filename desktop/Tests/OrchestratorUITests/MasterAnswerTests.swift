import OrchestratorCore
import XCTest

@testable import OrchestratorUI

/// The orchestrator's question card reads the transcript first and the screen after.
/// When both name the question, an answer picked on the card must still be sent.
@MainActor
final class MasterAnswerTests: XCTestCase {
    func testAnAnswerGoesWhenTranscriptAndScreenBothShowTheQuestion() throws {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        defer { pool.closeAll() }
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "answer-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        let options = ["Monaco in the app", "Fully native Swift editor", "CodeMirror 6 in the app"]
        let screen = Question(text: ["Which engine should we build on?"], options: options)
        store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .blocked, masterQuestion: screen)
        let asked = Conversation.Asked(id: "toolu_01", question: "Which engine should we build on?", options: options)
        model.feed.show(Conversation(asked: asked))

        XCTAssertEqual(model.shownMasterQuestion, asked.id)
        model.answerMaster(1, shown: asked.id)
        XCTAssertNotEqual(model.notice, "The question changed, so nothing was sent. Look at it again.")
        XCTAssertEqual(model.answered[store.master?.paneID ?? ""], asked.id)

        // A question that truly changed is still refused.
        model.answered = [:]
        model.answerMaster(1, shown: "toolu_00")
        XCTAssertEqual(model.notice, "The question changed, so nothing was sent. Look at it again.")
    }
}
