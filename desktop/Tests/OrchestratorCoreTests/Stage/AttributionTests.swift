import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// Which agent wrote a change: the runtime's `edited` entry for the same file, close in
/// time. Without one it changed on disk by someone else.
final class AttributionTests: XCTestCase {
    private let zero = Date(timeIntervalSince1970: 1_796_000_000)

    private func entry(_ seq: UInt64, _ pane: String, _ path: String, at seconds: Double, kind: String = "edited") -> JournalEntry {
        let ms = UInt64((zero.timeIntervalSince1970 + seconds) * 1000)
        let json = #"{"seq":\#(seq),"at_ms":\#(ms),"kind":"\#(kind)","pane_id":"\#(pane)","text":"\#(path)"}"#
        return try! JSONDecoder().decode(JournalEntry.self, from: Data(json.utf8))
    }

    private func at(_ seconds: Double) -> Date { zero.addingTimeInterval(seconds) }

    func testTheRuntimesEditedEntryIsRead() {
        let story = Story()
        let found = entry(7, "w1:p2", "/p/src/a.ts", at: 1.5)
        story.expect(found.kind, .edited, "the kind `edited` of the journal is known to the app")
        let report = EditReport(found)
        story.expect(report?.pane ?? "", "w1:p2", "the report has the pane that wrote")
        story.expect(report?.path ?? "", "/p/src/a.ts", "and the file")
        story.expect(report?.at ?? .distantPast, at(1.5), "and the time the runtime took it")
        story.expect(EditReport(entry(8, "w1:p2", "src/a.ts", at: 1)) == nil, "an entry with a path that is not absolute is no report", actual: "a report")
        story.expect(EditReport(entry(9, "w1:p2", "/p/a.ts", at: 1, kind: "prompted")) == nil, "an entry of another kind is no report", actual: "a report")
        story.expect(EditReport(entry(10, "", "/p/a.ts", at: 1)) == nil, "an entry without a pane is no report", actual: "a report")
    }

    func testAWriteWithAReportWithinTwoSecondsGoesToThatAgent() {
        let story = Story()
        var who = Attributor()
        story.given("the report of w1:p2 for /p/a.ts, and the change on disk 0.1 s before it")
        _ = who.take([entry(1, "w1:p2", "/p/a.ts", at: 5.0)])
        story.expect(who.changed("/p/a.ts", at: at(4.9)).pane, "w1:p2", "the change goes to the agent that reported it")
        story.given("a report 1.9 s after a change, and one 1.9 s before a change")
        var late = Attributor()
        _ = late.take([entry(1, "w1:p3", "/p/b.ts", at: 11.9)])
        story.expect(late.changed("/p/b.ts", at: at(10)).pane, "w1:p3", "1.9 s apart still belongs together")
        var early = Attributor()
        _ = early.take([entry(1, "w1:p4", "/p/c.ts", at: 8.1)])
        story.expect(early.changed("/p/c.ts", at: at(10)).pane, "w1:p4", "also when the report is the earlier one")
    }

    func testAChangeWithNoReportChangedOnDisk() {
        let story = Story()
        var who = Attributor()
        story.given("no report at all")
        story.expect(who.changed("/p/a.ts", at: at(1)).pane, nil, "a change is nobody's: it changed on disk")
        story.given("a report for another file at the same moment")
        _ = who.take([entry(1, "w1:p2", "/p/other.ts", at: 2)])
        story.expect(who.changed("/p/a.ts", at: at(2)).pane, nil, "a report for another file says nothing about this one")
    }

    func testAReportOlderThanTwoSecondsDoesNotMatch() {
        let story = Story()
        var who = Attributor()
        _ = who.take([entry(1, "w1:p2", "/p/a.ts", at: 0)])
        story.given("a report, and a change of the same file 2.1 s later")
        story.expect(who.changed("/p/a.ts", at: at(2.1)).pane, nil, "2.1 s apart is too far: the change is not the agent's")
        story.given("a change, and the report for it 2.1 s later")
        var other = Attributor()
        let change = other.changed("/p/b.ts", at: at(10))
        story.expect(change.pane, nil, "at first nobody claims it")
        story.expect(other.take([entry(1, "w1:p2", "/p/b.ts", at: 12.1)]), [], "and a report 2.1 s later does not claim it either")
    }

    func testAReportThatComesAfterItsChangeClaimsIt() {
        let story = Story()
        var who = Attributor()
        story.given("a change that is seen before the agent's report has arrived, as the disk is faster than the hook")
        let change = who.changed("/p/a.ts", at: at(1))
        story.expect(change.pane, nil, "at first it has no writer")
        story.when("the report arrives 80 ms later")
        let claims = who.take([entry(1, "w1:p2", "/p/a.ts", at: 1.08)])
        story.expect(claims, [Attributor.Claim(change: change.id, path: "/p/a.ts", pane: "w1:p2")], "it claims exactly that change, by its number")
        story.when("the same report is given again, as the journal is read again")
        story.expect(who.take([entry(1, "w1:p2", "/p/a.ts", at: 1.08)]), [], "it claims nothing a second time")
    }

    func testTwoAgentsThatWriteTheSameFileThreeHundredMillisecondsApartEachGetTheirOwnChange() {
        let story = Story()
        story.given("scout writes /p/a.ts at 1.00 s and fixer at 1.30 s, each report 50 ms after its write")
        story.when("both reports are there before the changes are seen")
        var first = Attributor()
        _ = first.take([entry(1, "scout", "/p/a.ts", at: 1.05), entry(2, "fixer", "/p/a.ts", at: 1.35)])
        story.expect(first.changed("/p/a.ts", at: at(1.0)).pane, "scout", "the change at 1.00 s is scout's")
        story.expect(first.changed("/p/a.ts", at: at(1.3)).pane, "fixer", "the change at 1.30 s is fixer's")
        story.when("the changes are seen before the reports")
        var second = Attributor()
        let a = second.changed("/p/a.ts", at: at(1.0)), b = second.changed("/p/a.ts", at: at(1.3))
        let claims = second.take([entry(1, "scout", "/p/a.ts", at: 1.05), entry(2, "fixer", "/p/a.ts", at: 1.35)])
        story.expect(claims.map { "\($0.change) \($0.pane)" }.sorted(), ["\(a.id) scout", "\(b.id) fixer"].sorted(), "each report claims the change closest to it")
        story.when("they come interleaved: change, report, change, report")
        var third = Attributor()
        let c = third.changed("/p/a.ts", at: at(1.0))
        let one = third.take([entry(1, "scout", "/p/a.ts", at: 1.05)])
        let d = third.changed("/p/a.ts", at: at(1.3))
        let two = third.take([entry(2, "fixer", "/p/a.ts", at: 1.35)])
        story.expect((one + two).map { "\($0.change) \($0.pane)" }, ["\(c.id) scout", "\(d.id) fixer"], "each still gets its own")
        story.when("one agent writes twice and reports twice")
        var fourth = Attributor()
        _ = fourth.take([entry(1, "scout", "/p/a.ts", at: 1.05), entry(2, "scout", "/p/a.ts", at: 1.35)])
        story.expect([fourth.changed("/p/a.ts", at: at(1.0)).pane, fourth.changed("/p/a.ts", at: at(1.3)).pane, fourth.changed("/p/a.ts", at: at(1.6)).pane],
            ["scout", "scout", nil], "two reports stand for two changes, and a third change within the window is nobody's")
    }

    func testAPathIsTheSameFileHoweverItIsWritten() throws {
        let story = Story()
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("who-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("src/File.ts"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: root.appendingPathComponent("src").path)
        let real = PathKey.canonical(root.appendingPathComponent("src/File.ts").path)
        story.given("the file \(real), and reports that name it in other ways")
        let ways = [
            ("with .. in it", root.path + "/src/deep/../File.ts"), ("with a dot and two slashes", root.path + "/./src//File.ts"),
            ("through a link to its folder", root.path + "/link/File.ts"), ("in another case, on a volume that does not tell case apart", root.path + "/SRC/file.ts"),
            ("through /private or without it", real.hasPrefix("/private") ? String(real.dropFirst(8)) : "/private" + real),
        ]
        for (index, (name, written)) in ways.enumerated() {
            var who = Attributor()
            _ = who.take([entry(UInt64(index + 1), "w1:p2", written, at: 1)])
            story.expect(who.changed(real, at: at(1)).pane, "w1:p2", "a report that names the file \(name) is for that file")
        }
        story.when("the change itself is named by a path with .. and the report by the plain one")
        var who = Attributor()
        _ = who.take([entry(1, "w1:p2", real, at: 1)])
        story.expect(who.changed(root.path + "/src/deep/../File.ts", at: at(1)).pane, "w1:p2", "it is the same file")
        story.when("a report names a file by a path that is not absolute")
        var relative = Attributor()
        _ = relative.take([entry(1, "w1:p2", "src/File.ts", at: 1)])
        story.expect(relative.changed(real, at: at(1)).pane, nil, "it is passed over, as nothing says which folder it is from. The hook makes paths absolute before it reports")
    }

    func testAChangeInALaneIsTheAgentsAndIsShownOnTheProjectsPath() throws {
        let story = Story()
        story.given("the project /repo, and scout working in the worktree /repo-scout")
        let lanes = LaneSet(
            project: "/repo", checkouts: [Checkout(path: "/repo", branch: "main", isMain: true), Checkout(path: "/repo-scout", branch: "scout", isMain: false)],
            workers: [LaneWorker(paneID: "w1:p2", name: "scout", cwd: "/repo-scout")])
        var who = Attributor()
        _ = who.take([entry(1, "w1:p2", "/repo-scout/src/a.ts", at: 1.05)])
        story.when("/repo-scout/src/a.ts changes")
        story.expect(who.changed("/repo-scout/src/a.ts", at: at(1)).pane, "w1:p2", "the change is scout's, by the lane's own path")
        let place = lanes.place(of: "/repo-scout/src/a.ts")
        story.expect(place?.projectPath ?? "", "/repo/src/a.ts", "and it is shown on the project's src/a.ts")
        story.expect(place?.lanes.map(\.agent) ?? [], ["scout"], "as scout's copy")
    }
}
