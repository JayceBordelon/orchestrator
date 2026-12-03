@testable import OrchestratorCore
import XCTest

/// The menu that stood in the way on December 2: Claude Code's computer use
/// permissions, which has no numbers, so a digit does nothing there.
final class UnnumberedMenuTests: XCTestCase {
    let screen = """
    ───────────────────────────────────────────────────────────────────────────
      Computer use needs macOS permissions


       Accessibility: ✘ not granted
       Screen Recording: ✘ not granted

       Grant the missing permissions in System Settings, then select "Try
       again". macOS may require you to restart Claude Code after granting
       Screen Recording.

       ❯ Open System Settings → Accessibility
         Open System Settings → Screen Recording
         Try again


      Enter to confirm · Esc to cancel
    """

    func testItIsReadAsAMenuWithoutNumbers() throws {
        let question = try XCTUnwrap(Question.detect(screen: screen))
        XCTAssertEqual(question.options, ["Open System Settings → Accessibility", "Open System Settings → Screen Recording", "Try again"])
        XCTAssertFalse(question.numbered)
        XCTAssertEqual(question.selected, 0)
    }

    func testItsAnswerIsArrowsAndReturnNotADigit() throws {
        let question = try XCTUnwrap(Question.detect(screen: screen))
        XCTAssertEqual(question.keys(for: 1), ["\r"])
        XCTAssertEqual(question.keys(for: 3), ["\u{1b}[B", "\u{1b}[B", "\r"])
    }

    func testFromAMarkerLowerDownItGoesUp() {
        let question = Question(text: ["Pick"], options: ["a", "b", "c"], numbered: false, selected: 2)
        XCTAssertEqual(question.keys(for: 1), ["\u{1b}[A", "\u{1b}[A", "\r"])
    }

    func testANumberedMenuStillTakesTheDigit() throws {
        let numbered = """
        Do you want to proceed?
        ❯ 1. Yes
          2. No
        """
        let question = try XCTUnwrap(Question.detect(screen: numbered))
        XCTAssertTrue(question.numbered)
        XCTAssertEqual(question.keys(for: 2), ["2"])
    }

    func testTheFingerprintDoesNotMoveWithTheMarker() {
        let a = Question(text: ["Pick"], options: ["a", "b"], numbered: false, selected: 0)
        let b = Question(text: ["Pick"], options: ["a", "b"], numbered: false, selected: 1)
        XCTAssertEqual(a.fingerprint, b.fingerprint)
    }

    func testTheWordClaudeCodeTurnsIsRead() {
        let working = """
        ⏺ Reading the file.

        ✻ Gestating… (12s · ↓ 1.2k tokens · esc to interrupt)

        ╭────────────╮
        │ >          │
        ╰────────────╯
        """
        XCTAssertEqual(Activity.live(screen: working), "Gestating…")
        XCTAssertNil(Activity.live(screen: "⏺ Done.\n"))
    }
}

/// What Claude Code writes into the transcript on its own is never a pill of the person.
final class ProgramTextTests: XCTestCase {
    func testTheCompactionSummaryIsNotSaidByThePerson() {
        var conversation = Conversation()
        conversation.take(["type": "user", "isCompactSummary": true, "uuid": "a",
            "message": ["role": "user", "content": "This session is being continued from a previous conversation that ran out of context."]])
        conversation.take(["type": "user", "uuid": "b",
            "message": ["role": "user", "content": "This session is being continued from a previous conversation. Summary: ..."]])
        XCTAssertTrue(conversation.messages.isEmpty)
    }

    func testARemindertAfterWhatWasTypedIsCut() {
        var conversation = Conversation()
        conversation.take(["type": "user", "uuid": "c",
            "message": ["role": "user", "content": "fix the app\n<system-reminder>\nsomething\n</system-reminder>"]])
        XCTAssertEqual(conversation.messages.map(\.text), ["fix the app"])
    }
}

final class UnfinishedTaskTests: XCTestCase {
    /// Dec 2: the desktop card said done with its bar at 4 of 7.
    func testAFinishedTurnBelowItsNOfMIsNotDone() throws {
        let json = #"{"pane_id":"w1:pM","terminal_id":"t","workspace_id":"w1","tab_id":"w1:tM","agent_status":"done","state_change_seq":1,"completion_seq":3,"revision":1,"progress":{"at_ms":1,"done":4,"now":"waiting","total":7}}"#
        let agent = try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8))
        XCTAssertEqual(RowBuilder.state(agent: agent, steps: []), .idle)
    }
}
