import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The visual bugs of master's chat on Dec 2 (kept/desktop/chat-bugs), each kept fixed.
@MainActor
final class ChatBugTests: XCTestCase {
    /// A card leaves out Claude Code's own "Type something." and "Chat about this",
    /// and every other option keeps its own number for the keys that answer it.
    func testACardShowsOnlyTheAnswersWithTheirNumbers() throws {
        let asker = try XCTUnwrap(Question.detect(screen: try ChatReplayTests.fixture("question-tool-described")))
        let choices = QuestionCard.choices(asker.options)
        XCTAssertEqual(choices.map(\.text), ["Ember", "Tide", "Moss"])
        XCTAssertEqual(choices.map(\.number), [1, 2, 3])
    }

    /// An agent at work shows Claude Code's own turning word, read from its screen.
    func testAWorkingAgentShowsItsTurningWord() throws {
        let screen = try ChatReplayTests.fixture("compacting")
        XCTAssertEqual(Activity.live(screen: screen), "Compacting conversation…")
        var row = AgentRow(id: "w1:p2", number: 1, name: "a", kind: "claude", task: "t", state: .working,
            activity: "Editing a file", since: Date(), repo: "r", branch: "b", cwd: "/tmp")
        row.live = Activity.live(screen: screen)
        XCTAssertEqual(AgentRowView.liveWord(row), "Compacting conversation…")
        row.state = .idle
        XCTAssertNil(AgentRowView.liveWord(row))
    }
}
