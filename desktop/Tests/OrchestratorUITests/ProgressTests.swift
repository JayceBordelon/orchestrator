import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// How far an agent says it is, and nothing the app makes up.
@MainActor
final class ProgressTests: XCTestCase {
    private func row(_ progress: AgentProgress?, _ state: RowState = .working, activity: String = "Reading a file.") -> AgentRow {
        var row = AgentRow(id: "w1:p2", number: 1, name: "tests", task: "Run the tests.", prompt: "Run the tests.", state: state, activity: activity, since: PictureTests.now)
        row.progress = progress
        return row
    }

    func testItIsReadFromTheRuntimeAndCleaned() throws {
        let json = #"{"done":3,"total":8,"now":"fix \u001b[31mthe test","at_ms":5,"assignments":[{"text":"a\u0007","state":"done"},{"text":"b","state":"newer"}],"more":1}"#
        let progress = try JSONDecoder().decode(AgentProgress.self, from: Data(json.utf8))
        XCTAssertEqual(progress.words, "3/8")
        XCTAssertFalse((progress.now + progress.assignments[0].text).unicodeScalars.contains { $0.value < 32 })
        XCTAssertEqual(progress.assignments.map(\.state), [.done, .unknown])
        let least = try JSONDecoder().decode(AgentProgress.self, from: Data(#"{"done":1,"total":2}"#.utf8))
        XCTAssertEqual(least.assignments, [])
    }

    func testWhoNeverSaidHasNoNumber() {
        XCTAssertEqual(row(nil).word, "working")
        XCTAssertEqual(row(AgentProgress(done: 0, total: 0)).word, "working")
        XCTAssertEqual(row(AgentProgress(done: 3, total: 8)).word, "working 3/8")
        XCTAssertEqual(row(AgentProgress(done: 8, total: 8), .done).word, "done")
        XCTAssertEqual(AgentCardText.note(row(nil), showsTask: true), "Reading a file.")
    }

    func testTheCurrentAssignmentIsTheNoteAndStandingStillIsSaid() {
        let now = Date(timeIntervalSince1970: 100_000)
        func told(_ minutes: Int, _ state: RowState = .working, done: Int = 3) -> AgentProgress {
            RowBuilder.progress(for: AgentProgress(done: done, total: 8, now: "fixing the parser", atMs: UInt64((100_000 - minutes * 60) * 1000)), state: state, now: now)
        }
        XCTAssertEqual(AgentCardText.note(row(told(3)), showsTask: true), "fixing the parser")
        XCTAssertEqual(AgentCardText.note(row(told(23)), showsTask: true), "fixing the parser. Not moved for 20 min.")
        XCTAssertEqual(told(14).still, 0)
        XCTAssertEqual(told(15).still, 15)
        XCTAssertEqual(told(90, .idle).still, 0, "only while it works")
        XCTAssertEqual(told(90, done: 8).still, 0, "not when it is through")
        // One text for five minutes, so a card is not drawn anew each second.
        XCTAssertEqual(told(21).still, told(24).still)
        // Its question comes first.
        var asks = row(told(3), .needsYou)
        asks.question = Question.detect(screen: BreakerRigScreens.asks)
        XCTAssertEqual(AgentCardText.note(asks, showsTask: true), asks.question?.gist ?? "")
    }

    func testTheLineHasASegmentForEachOrIsOneWhereTheyWouldBeTooFine() {
        XCTAssertEqual(AgentProgress(done: 2, total: 4).steps(most: 20), [.done, .done, .current, .open])
        XCTAssertEqual(AgentProgress(done: 2, total: 60).steps(most: 20), [])
        XCTAssertEqual(AgentProgress(done: 0, total: 0).steps(most: 20), [])
        XCTAssertEqual(AgentProgress(done: 9, total: 4).steps(most: 20), [.done, .done, .done, .done])
        let own = AgentProgress(done: 1, total: 2, assignments: [.init(text: "a", state: .done), .init(text: "b", state: .blocked)])
        XCTAssertEqual(own.steps(most: 20), [.done, .blocked])
    }

    /// It is no state of its own: an agent that reports and ends did not fail for it.
    func testAReportDoesNotChangeWhatAStateIsReadFrom() {
        let steps = [JournalEntry(seq: 1, atMs: 1, kind: .working, paneID: "p"), JournalEntry(seq: 2, atMs: 2, kind: .finished, paneID: "p"), JournalEntry(seq: 3, atMs: 3, kind: .progress, paneID: "p", text: "8/8")]
        XCTAssertEqual(RowBuilder.state(agent: nil, steps: steps), .done)
        XCTAssertEqual(RowBuilder.state(agent: nil, steps: Array(steps.prefix(1)) + [steps[2]]), .failed)
        let told = JournalEntry(seq: 4, atMs: 4, kind: .progress, paneID: "p", text: "1/2")
        XCTAssertEqual(Traffic.pulse(told, master: "m")?.to, .master)
        XCTAssertEqual(HistoryView.story([told]).count, 1)
    }

    /// The line stands in the inset, so a card with it is as tall as one without.
    func testACardIsAsTallWithIt() {
        for width in [88, 126, 200, 331] as [CGFloat] {
            let without = AgentCardText.natural(row(nil), width: width, scale: 1)
            let with = AgentCardText.natural(row(AgentProgress(done: 3, total: 8, now: "Reading a file.")), width: width, scale: 1)
            XCTAssertLessThanOrEqual(with - without, width < 200 ? 22.5 : 0, "\(width)")
        }
    }
}

enum BreakerRigScreens {
    static let asks = "Do you want to run the tests?\n❯ 1. Yes\n  2. No\n\nEsc to cancel"

    /// Whose agent it is is one small line, counted in the card's height and said.
    func testAChildSaysWhoseAgentItIs() {
        var row = AgentRow(id: "w1:p4", name: "kid", task: "Write the parser tests", state: .working, since: Date())
        let alone = AgentCardText.natural(row, width: 240, scale: 1)
        row.parentName = "docs"
        XCTAssertEqual(AgentCardText.made(row), "agent of docs")
        XCTAssertEqual(AgentCardText.natural(row, width: 240, scale: 1) - alone, Lines.lineHeight(.small), accuracy: 0.5)
    }
}
