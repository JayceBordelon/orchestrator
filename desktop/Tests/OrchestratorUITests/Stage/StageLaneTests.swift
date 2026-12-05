import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Lanes through the whole app: an agent works in a git worktree of its own, writes a
/// file there, and the real editor shows that copy live, named as the agent's, while
/// his own checkout stays what it was.
@MainActor
final class StageLaneTests: XCTestCase {
    private var made: [URL] = []

    override func tearDown() async throws {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made = []
    }

    @discardableResult
    private func git(_ folder: String, _ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@t.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM": "1"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        process.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) in \(folder) failed: \(text)")
        return text
    }

    /// The fixture project as a git repository, with a worktree beside it per name.
    private func repository(worktrees: [String]) throws -> (root: URL, lanes: [String: String]) {
        let root = try StageFixture.make()
        made.append(root.deletingLastPathComponent())
        try git(root.path, "init", "-q", "-b", "main")
        try git(root.path, "add", ".")
        try git(root.path, "commit", "-q", "-m", "first")
        var lanes: [String: String] = [:]
        for name in worktrees {
            let path = root.deletingLastPathComponent().appendingPathComponent("checkout-web-\(name)").path
            try git(root.path, "worktree", "add", "-q", "-b", name, path)
            lanes[name] = PathKey.canonical(path)
        }
        return (URL(fileURLWithPath: PathKey.canonical(root.path)), lanes)
    }

    private func agent(_ pane: String, _ name: String, in folder: String) -> AgentRow {
        AgentRow(id: pane, number: 1, name: name, kind: "claude", task: "Add tax to the total.", state: .working, since: Date(), cwd: folder)
    }

    /// The window on the project, with these agents, once the lanes are found and watched.
    private func rig(_ story: Story, _ root: URL, _ rows: [AgentRow], lanes: Int, dark: Bool = false) -> StageRig {
        let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), dark: dark, rows: rows, state: .working)
        rig.ready()
        story.wait(for: "the window to know its \(lanes) lane\(lanes == 1 ? "" : "s")", seconds: 10) { rig.bench.lanes.lanes.count == lanes }
        // The system needs a moment before it listens to a new folder.
        rig.turn(0.8)
        return rig
    }

    /// UX-13: a new file an agent makes in its own worktree opens like any other.
    func testANewFileAnAgentMakesInItsWorktreeOpensByItself() throws {
        let story = Story()
        let (root, lanes) = try repository(worktrees: ["scout"])
        let lane = try XCTUnwrap(lanes["scout"])
        let rig = rig(story, root, [agent("w1:p2", "scout", in: lane)], lanes: 1)
        defer { rig.close() }
        rig.bench.isWorking = { _ in false }
        rig.bench.workers = { [] }
        rig.open("README.md")
        story.given("README.md open by him, scout in a worktree of its own")
        story.when("scout makes src/newfile.ts there, and its report comes a moment after the write, as the hook's does")
        let made = lane + "/src/newfile.ts"
        try write(made, "export const lane = 1;\n")
        rig.turn(0.3)
        rig.bench.heard([StageLiveTests.edited(1, "w1:p2", made)])
        story.wait(for: "the new file of the lane to open in front", seconds: 6) { rig.bench.active == made && rig.bench.tabs.first { $0.id == made }?.body == .text }
        story.expect(text(rig, made), "export const lane = 1;\n", "the editor shows it")
        story.expect(rig.bench.laneLabels[made], "scout's copy", "its tab says whose copy it is")
        story.when("scout makes an empty file there too")
        rig.turn(Stage.Motion.stay)
        let empty = lane + "/src/empty.ts"
        try write(empty, "")
        rig.turn(0.3)
        rig.bench.heard([StageLiveTests.edited(2, "w1:p2", empty)])
        story.wait(for: "the empty file to open too", seconds: 6) { rig.bench.tabs.contains { $0.id == empty } }
    }

    private func text(_ rig: StageRig, _ path: String) -> String { rig.ask(.state(id: path)).string("text") ?? "<the page does not have the file>" }
    private func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }

    func testAnAgentsWriteInItsOwnWorktreeOpensItsCopyLiveAndHisOwnFileIsUntouched() throws {
        let story = Story()
        let (root, lanes) = try repository(worktrees: ["scout"])
        let lane = try XCTUnwrap(lanes["scout"])
        story.given("the project open, and the agent scout (pane w1:p2) working in a git worktree of its own beside it")
        let rig = rig(story, root, [agent("w1:p2", "scout", in: lane + "/src")], lanes: 1)
        defer { rig.close() }
        story.expect(rig.bench.lanes.lanes.map { "\($0.agent) in \($0.root)" }, ["scout in \(lane)"], "the window found scout's lane by itself, from where scout works")
        story.expect(rig.bench.watcher?.alsoWatched, [lane], "scout's folder is watched beside the project's")
        let mine = root.appendingPathComponent("src/cart.ts").path, theirs = lane + "/src/cart.ts"
        rig.open("src/cart.ts")
        let before = try String(contentsOfFile: mine, encoding: .utf8)
        story.expect(rig.bench.copies.map { "\($0.label): \($0.isShown ? "shown" : $0.isThere ? "there" : "absent")" }, ["Your copy: shown", "scout: there"], "under the tabs: his own copy is shown, scout's is a click away")
        story.expect(rig.frames("lanes").count, 1, "the line that says whose copy is shown is there")
        story.expect(rig.frames("lane").count, 2, "with one choice per checkout")

        story.when("scout writes src/cart.ts in its worktree, and the runtime's journal says so")
        let after = before.replacingOccurrences(of: "  return subtotal(items);\n", with: "  const sub = subtotal(items);\n  return sub + Math.round(sub * 0.0825 * 100) / 100;\n")
        try write(theirs, after)
        rig.turn(0.8)
        story.expect(rig.bench.unseen[theirs], nil, "a change nobody has said to be theirs is not marked as an agent's")
        story.expect(rig.bench.active, mine, "and nothing moved yet, as nobody is known to have written")
        rig.bench.heard([StageLiveTests.edited(1, "w1:p2", theirs)])
        story.wait(for: "the editor to follow scout into its copy", seconds: 10) { rig.bench.active == theirs && rig.bench.tabs.first { $0.id == theirs }?.body == .text }
        rig.turn(0.4)
        story.expect(text(rig, theirs), after, "the editor shows scout's copy, byte for byte what scout wrote")
        story.expect(rig.bench.laneLabels, [theirs: "scout's copy"], "the tab says whose copy it is, and his own tab says nothing")
        story.expect(rig.frames("lane-chip").count, 1, "one tab carries the chip")
        story.expect(rig.bench.copies.map { "\($0.label): \($0.isShown ? "shown" : "there")" }, ["Your copy: there", "scout: shown"], "under the tabs scout's copy is the one shown now")
        story.expect(try String(contentsOfFile: mine, encoding: .utf8), before, "his own file on disk is untouched")
        story.expect(text(rig, mine), before, "and so is his own file in the editor")
        try rig.keep("lane-1-scouts-copy")

        story.when("scout writes the same file again while its copy is in front")
        let again = after.replacingOccurrences(of: "// The sum of what is in the cart, before tax.", with: "// The sum of what is in the cart, before tax (8.25 percent).")
        try write(theirs, again)
        story.wait(for: "the second change to be in the editor", seconds: 5) { self.text(rig, theirs) == again }
        story.expect(rig.bench.unseen[theirs], nil, "a change to the copy in front is seen, not marked")

        story.when("he clicks Your copy under the tabs")
        rig.bench.show(try XCTUnwrap(rig.bench.copies.first))
        story.wait(for: "his own file to be in front", seconds: 5) { rig.bench.active == mine }
        story.expect(rig.bench.copies.map { "\($0.label): \($0.isShown ? "shown" : "there")" }, ["Your copy: shown", "scout: there"], "his own copy is shown again")
        story.expect(text(rig, mine), before, "with his own text")
        story.expect(rig.bench.tabs.map(\.id), [mine, theirs], "both copies stay open as tabs of their own")
    }

    func testWhatHeTypesInAnAgentsCopyIsWrittenToThatCopyAndNotToHisOwn() throws {
        let story = Story()
        let (root, lanes) = try repository(worktrees: ["scout"])
        let lane = try XCTUnwrap(lanes["scout"])
        let rig = rig(story, root, [agent("w1:p2", "scout", in: lane)], lanes: 1)
        defer { rig.close() }
        let mine = root.appendingPathComponent("src/types.ts").path, theirs = lane + "/src/types.ts"
        let before = try String(contentsOfFile: mine, encoding: .utf8)
        story.given("scout's copy of src/types.ts open through the choice under the tabs")
        rig.open("src/types.ts")
        rig.bench.show(try XCTUnwrap(rig.bench.copies.last))
        story.wait(for: "scout's copy to be in front as text", seconds: 10) { rig.bench.active == theirs && rig.bench.tabs.first { $0.id == theirs }?.body == .text }
        rig.turn(0.3)
        story.when("he types a line at its top and saves with Command S")
        _ = rig.ask(.focus)
        _ = rig.ask(.type("// he was here\n"))
        _ = rig.ask(.save(id: theirs))
        story.wait(for: "the lane's file to hold his line", seconds: 5) { (try? String(contentsOfFile: theirs, encoding: .utf8))?.contains("// he was here") == true }
        story.expect(try String(contentsOfFile: theirs, encoding: .utf8), "// he was here\n" + before, "scout's copy on disk is his text")
        story.expect(try String(contentsOfFile: mine, encoding: .utf8), before, "his own checkout is untouched")
        story.expect(rig.bench.writeFailures, [], "nothing failed to be written")
    }

    func testAFileThatOnlyALaneHasIsMarkedWhereItWouldBeAndAnAbsentCopyCanNotBeChosen() throws {
        let story = Story()
        let (root, lanes) = try repository(worktrees: ["scout", "fixer"])
        let scout = try XCTUnwrap(lanes["scout"]), fixer = try XCTUnwrap(lanes["fixer"])
        story.given("two agents in two worktrees, nobody followed, src/format.ts in front")
        let rig = rig(story, root, [agent("w1:p2", "scout", in: scout), agent("w1:p3", "fixer", in: fixer)], lanes: 2)
        defer { rig.close() }
        rig.bench.toggleFollow()
        rig.open("src/format.ts")
        story.expect(rig.bench.copies.map(\.label), ["Your copy", "scout", "fixer"], "three copies, his own first and the lanes in the order of the agents")
        story.when("fixer deletes its copy of the file, and scout makes a new file src/tax.ts")
        try FileManager.default.removeItem(atPath: fixer + "/src/format.ts")
        rig.bench.heard([StageLiveTests.edited(1, "w1:p2", scout + "/src/tax.ts")])
        try write(scout + "/src/tax.ts", "export const rate = 0.0825;\n")
        story.wait(for: "scout's new file to be marked", seconds: 5) { rig.bench.marks[root.path + "/src/tax.ts"] == 1 }
        story.expect(rig.bench.marks[root.path + "/src/tax.ts"], 1, "it is marked at the project's path, where it would be")
        let folder = FileRow(entry: FileEntry(path: root.path + "/src", name: "src", isFolder: true), depth: 0, isOpen: false)
        story.expect(FileTreeView.changes(folder, rig.bench.marks), 1, "so the closed folder src shows one change in the tree")
        story.wait(for: "fixer's copy to be known as gone", seconds: 5) { rig.bench.copies.last?.isThere == false }
        story.expect(rig.bench.copies.map { "\($0.label): \($0.isShown ? "shown" : $0.isThere ? "there" : "absent")" }, ["Your copy: shown", "scout: there", "fixer: absent"], "fixer's copy is absent and faint")
        story.when("he clicks the absent copy")
        rig.bench.show(try XCTUnwrap(rig.bench.copies.last))
        rig.turn(0.2)
        story.expect(rig.bench.active, root.path + "/src/format.ts", "nothing happens, his own file stays in front")
        story.expect(rig.bench.tabs.count, 1, "and no tab is opened for a file that is not there")
        try rig.keep("lane-2-two-lanes-one-absent")
    }

    func testALanesCopyInTheDarkKeepsTheTreeOnTheProjectsOwnRow() throws {
        let story = Story()
        let (root, lanes) = try repository(worktrees: ["scout"])
        let lane = try XCTUnwrap(lanes["scout"])
        story.given("the same project in a dark window, scout in its worktree")
        let rig = rig(story, root, [agent("w1:p2", "scout", in: lane)], lanes: 1, dark: true)
        defer { rig.close() }
        let mine = root.appendingPathComponent("src/cart.ts").path, theirs = lane + "/src/cart.ts"
        rig.open("src/cart.ts")
        story.when("scout's copy is chosen under the tabs")
        rig.bench.show(try XCTUnwrap(rig.bench.copies.last))
        story.wait(for: "scout's copy to be in front as text", seconds: 10) { rig.bench.active == theirs && rig.bench.tabs.first { $0.id == theirs }?.body == .text }
        rig.turn(0.4)
        story.expect(rig.bench.frontInProject, mine, "the tree keeps the project's own src/cart.ts as the row he is in")
        story.expect(rig.frames("lane-chip").count, 1, "the tab carries its chip")
        let choices = rig.frames("lane"), line = rig.frames("lanes").first ?? .zero
        story.expect(choices.count, 2, "two choices under the tabs")
        story.expect(choices.allSatisfy { line.contains($0) }, "every choice lies inside the line, nothing is clipped", actual: "\(choices) in \(line)")
        story.expect(zip(choices, choices.dropFirst()).allSatisfy { $0.maxX <= $1.minX }, "and they do not lie over each other", actual: "\(choices)")
        try rig.keep("lane-3-scouts-copy-dark")
    }

    func testWithoutLanesNothingOfThemIsShownAndTheMarksAreTheOldOnes() throws {
        let story = Story()
        let (root, _) = try repository(worktrees: [])
        story.given("an agent that works in the project folder itself")
        let rig = rig(story, root, [agent("w1:p2", "inplace", in: root.path)], lanes: 0)
        defer { rig.close() }
        rig.open("src/cart.ts")
        story.expect(rig.frames("lanes").count, 0, "no line under the tabs: the editor has all its height")
        story.expect(rig.bench.copies, [], "no copies")
        story.expect(rig.bench.laneLabels, [:], "no tab is named as a copy")
        story.expect(rig.bench.watcher?.alsoWatched, [], "nothing is watched beside the project")
        rig.bench.show(unseen: [root.path + "/README.md": 2])
        story.expect(rig.bench.marks, [root.path + "/README.md": 2], "the tree's marks are the unseen changes as they are")
    }

    func testTheCopiesOfAFileAreSaidRightForEveryCase() {
        let story = Story()
        let project = "/p/shop"
        let checkouts = [Checkout(path: project, branch: "main", isMain: true), Checkout(path: "/w/scout", branch: "scout", isMain: false), Checkout(path: "/w/fixer", branch: "fixer", isMain: false)]
        let workers = [LaneWorker(paneID: "w1:p2", name: "scout", cwd: "/w/scout"), LaneWorker(paneID: "w1:p3", name: "fixer", cwd: "/w/fixer"), LaneWorker(paneID: "w1:p4", name: "reviewer", cwd: "/w/scout/src")]
        let lanes = LaneSet(project: project, checkouts: checkouts, workers: workers)
        func said(_ path: String?, there: Set<String>) -> [String] {
            Workbench.copies(of: path, in: lanes) { there.contains($0) }.map { "\($0.label)|\($0.id)|\($0.isShown ? "shown" : $0.isThere ? "there" : "absent")" }
        }
        let all: Set<String> = ["/p/shop/a.ts", "/w/scout/a.ts", "/w/fixer/a.ts"]
        story.expect(said("/p/shop/a.ts", there: all), ["Your copy|/p/shop/a.ts|shown", "scout and reviewer|/w/scout/a.ts|there", "fixer|/w/fixer/a.ts|there"], "his own file in front: two agents that share a worktree are one copy")
        story.expect(said("/w/fixer/a.ts", there: all), ["Your copy|/p/shop/a.ts|there", "scout and reviewer|/w/scout/a.ts|there", "fixer|/w/fixer/a.ts|shown"], "fixer's copy in front")
        story.expect(said("/w/scout/new.ts", there: ["/w/scout/new.ts"]), ["Your copy|/p/shop/new.ts|absent", "scout and reviewer|/w/scout/new.ts|shown", "fixer|/w/fixer/new.ts|absent"], "a file only scout has: the others are absent")
        story.expect(said("/elsewhere/x.ts", there: all), [], "a file outside every checkout has no copies")
        story.expect(said(nil, there: all), [], "no file in front, no copies")
        story.expect(Workbench.copies(of: "/p/shop/a.ts", in: .none), [], "without lanes there are no copies")
        story.expect(Workbench.label(Array(lanes.lanes.prefix(1))), "scout", "one agent")
        story.expect(Workbench.label(lanes.lanes), "scout, fixer and reviewer", "three agents are said with commas and one and")
    }
}
