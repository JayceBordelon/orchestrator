import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A page that was replaced is let go, with its web view and all its memory.
@MainActor
final class StagePageLifeTests: XCTestCase {
    /// Each turn of the loop in a pool of its own, as in the app. Inside a test what is
    /// let go in a turn would else wait for the end of the test, and nothing would ever
    /// look gone.
    private func spin(_ length: Double) {
        let end = Date().addingTimeInterval(length)
        while Date() < end { autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
    }

    func testAfterFiveRenewalsOnePageIsAliveAndTheFirstIsGone() throws {
        let story = Story()
        let (after, rest) = (Stage.renewAfter, Stage.renewRest)
        (Stage.renewAfter, Stage.renewRest) = (3, 0.2)
        defer { (Stage.renewAfter, Stage.renewRest) = (after, rest) }
        let body = (1...50).map { "const l\($0) = \($0);" }.joined(separator: "\n") + "\n"
        let root = try StageFixture.make(["src/a.ts": body])
        let path = root.appendingPathComponent("src/a.ts").path
        story.given("the stage with a file open, and a page that is renewed after 3 changes and 0.2 s of rest")
        weak var view: NSView?
        weak var bridge: EditorBridge?
        var rig: StageRig?
        // What the test itself reads of the first page is let go at the end of this pool.
        autoreleasepool {
            let made = StageRig(story, project: root, size: NSSize(width: 1200, height: 800), rows: CrewShotsTests.rows(), state: .working)
            rig = made
            while made.bench.bridge?.isReady != true { autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
            made.bench.open(path, focus: false)
            spin(1)
            view = made.bench.bridge?.view
            bridge = made.bench.bridge
        }
        defer { rig?.close() }
        let pid = ProcessInfo.processInfo.processIdentifier
        spin(0.5)
        let before = StageGrowthTests.footprint(pid) ?? 0
        story.when("an agent changes the file until the page was renewed five times")
        var round = 0
        while (rig?.bench.renewals ?? 9) < 5, round < 200 {
            round += 1
            autoreleasepool { try? ("const changed = \(round);\n" + body).write(toFile: path, atomically: false, encoding: .utf8) }
            spin(0.3)
        }
        spin(2)
        story.expect(rig?.bench.renewals ?? 0, 5, "the page was renewed five times")
        story.expect(bridge == nil, "nothing holds the first page any more", actual: "it is still held")
        story.expect(view == nil, "nor its web view, so its memory is given back", actual: "the first web view is still held")
        story.expect(StageGrowthTests.pages(pid), 1, "the app holds one page, the one that is shown")
        let now = StageGrowthTests.footprint(pid) ?? 0
        story.expect(now <= before + 8, "the app's footprint is where it was (\(before) MB before, at most 8 more allowed)", actual: "\(now) MB")
    }
}
