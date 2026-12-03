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
    /// One ask with several questions: after the first is answered the screen shows the
    /// second, and the card must show and answer the second, not the first again.
    func testTheCardFollowsAnAskOfSeveralQuestionsToTheOneOnScreen() throws {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        defer { pool.closeAll() }
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "answer-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        let engine = Conversation.Asked.Part(question: "For the code editor inside Orchestrator, which engine should we build on?",
            options: ["Monaco in the app (Recommended)", "Fully native Swift editor", "CodeMirror 6 in the app"])
        let layout = Conversation.Asked.Part(question: "How should the window be laid out once it is an IDE?",
            options: ["Editor center, chat side (Recommended)", "Chat center, editor opens beside", "Switchable modes"])
        let asked = Conversation.Asked(id: "toolu_07", question: engine.question, options: engine.options, parts: [engine, layout])
        model.feed.show(Conversation(asked: asked))
        func screen(_ lines: [String], _ options: [String]) {
            store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .blocked,
                masterQuestion: Question(text: lines, options: options))
        }

        // The first question is on screen. Its text wraps over two lines there.
        screen(["For the code editor inside Orchestrator, which", "engine should we build on?"], engine.options)
        XCTAssertEqual(model.shownMasterAsk?.part, engine, "the first question should be shown while it is on screen")
        XCTAssertEqual(model.shownMasterQuestion, "toolu_07#0")
        model.answerMaster(1, shown: "toolu_07#0")
        XCTAssertEqual(model.answered[store.master?.paneID ?? ""], "toolu_07#0", "the first answer should be sent")

        // The screen moves on to the second question: the card follows it.
        screen(["How should the window be laid out once it is an IDE?"], layout.options)
        XCTAssertEqual(model.shownMasterAsk?.part, layout, "the card should show the question now on screen, not the first again")
        XCTAssertEqual(model.shownMasterQuestion, "toolu_07#1")
        XCTAssertNotEqual(model.answered[store.master?.paneID ?? ""], model.shownMasterQuestion,
            "the second question should not show as answered")
        model.notice = nil
        model.answerMaster(2, shown: "toolu_07#1")
        XCTAssertNil(model.notice, "an answer to the question on screen should go")
        // An answer picked on the old card is refused, it would land on the wrong question.
        model.answerMaster(1, shown: "toolu_07#0")
        XCTAssertEqual(model.notice, "The question changed, so nothing was sent. Look at it again.")

        // The review at the end matches no part: the card reads the screen.
        screen(["Review your answers", "Ready to submit your answers?"], ["Submit answers", "Cancel"])
        XCTAssertNil(model.shownMasterAsk, "the review screen is none of the questions")
        XCTAssertEqual(model.shownMasterQuestion, store.masterQuestion?.fingerprint)
    }
}
