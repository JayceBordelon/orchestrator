import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What the window on a project does: opening a folder, the tree, the tabs, the keys.
@MainActor
final class WorkbenchTests: XCTestCase {
    private func model() -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "bench-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
        return model
    }

    func testOpeningAFolderShowsTheStageAndAFileOrAMissingFolderIsRefusedInWords() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        story.given("a window on no project")
        story.expect(model.workbench == nil, "there is no stage yet", actual: "a stage")
        story.when("a file is opened as a project")
        story.expect(model.openProject(root.appendingPathComponent("README.md"), bridge: nil), false, "a file is not opened as a project")
        story.expect(model.notice?.contains("is a file") ?? false, "the person is told that it is a file", actual: model.notice ?? "no notice")
        story.expect(model.workbench == nil, "and the window stays as it was", actual: "a stage")
        story.when("a folder that is not there is opened")
        model.notice = nil
        story.expect(model.openProject(root.appendingPathComponent("gone"), bridge: nil), false, "a missing folder is not opened")
        story.expect(model.notice?.contains("There is no folder") ?? false, "the person is told that it is not there", actual: model.notice ?? "no notice")
        story.when("the folder itself is opened")
        model.notice = nil
        story.expect(model.openProject(root, bridge: nil), true, "the folder is opened")
        story.expect(model.workbench?.project.root.path ?? "", root.path, "the stage is on that folder")
        story.expect(model.notice, nil, "nothing is said, it just opens")
        let first = model.workbench
        story.when("the same folder is opened again, by a path with a dot and a slash more")
        story.expect(model.openProject(URL(fileURLWithPath: root.path + "/./"), bridge: nil), true, "it is taken")
        story.expect(model.workbench === first, "it is the same stage with its tabs, not a new one", actual: "a new stage")
        story.when("the project is closed")
        model.closeProject()
        story.expect(model.workbench == nil, "the window is the plain conversation again", actual: "a stage")
    }

    func testTabsOpenOnceSwitchCloseAndStepAround() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        func names() -> [String] { bench.tabs.map(\.name) }
        func settle() { story.wait(for: "every tab to have its file read", seconds: 10) { bench.tabs.allSatisfy { $0.body != .loading } } }
        story.given("the project open with no file")
        story.when("three files are opened, one of them twice")
        bench.open(path("src/cart.ts"))
        bench.open(path("README.md"))
        bench.open(path("src/cart.ts"))
        bench.open(path("src/api/checkout.ts"))
        settle()
        story.expect(names(), ["cart.ts", "README.md", "checkout.ts"], "each file has one tab, in the order it was first opened")
        story.expect(bench.active ?? "", path("src/api/checkout.ts"), "the last one opened is shown")
        story.expect(bench.tabs.map(\.body), [.text, .text, .text], "each is text")
        story.when("the tabs are stepped forward once, over the end")
        bench.step(1)
        story.expect(bench.active ?? "", path("src/cart.ts"), "after the last comes the first")
        bench.step(-1)
        story.expect(bench.active ?? "", path("src/api/checkout.ts"), "and back before the first is the last")
        story.when("the one shown is closed")
        bench.closeActive()
        story.expect(names(), ["cart.ts", "README.md"], "its tab is gone")
        story.expect(bench.active ?? "", path("README.md"), "the one beside it is shown")
        story.when("a tab that is not shown is closed")
        bench.close(path("src/cart.ts"))
        story.expect(bench.active ?? "", path("README.md"), "the shown one stays shown")
        bench.closeActive()
        story.expect(bench.active, nil, "with the last tab closed nothing is shown")
        story.expect(names(), [], "and no tab is left")
    }

    func testAFileThatIsNoTextGetsATabThatSaysWhy() throws {
        let story = Story()
        let root = try StageFixture.make()
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: root.appendingPathComponent("logo.png"))
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        story.given("a project with a binary file")
        story.when("it is opened")
        bench.open(root.appendingPathComponent("logo.png").path)
        story.wait(for: "the file to be looked at", seconds: 10) { bench.tabs.first?.body != .loading }
        story.expect(bench.tabs.first?.body, .refused("This file is not text, so it is not shown."), "its tab says that it is no text, and the editor is not given it")
    }

    func testTheTreeOpensFoldersInPlaceAndShowsTheWayToAnOpenedFile() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        func names() -> [String] { bench.tree.rows.map { String(repeating: "  ", count: $0.depth) + $0.entry.name } }
        story.wait(for: "the root to be listed", seconds: 10) { bench.tree.phase == .shown }
        story.expect(names(), ["src", "tests", "package.json", "README.md", "tsconfig.json"], "at first only the root's entries are rows")
        story.when("src is opened")
        bench.tree.toggle(root.appendingPathComponent("src").path)
        story.wait(for: "src to be listed", seconds: 10) { bench.tree.rows.count == 9 }
        story.expect(names(), ["src", "  api", "  cart.ts", "  format.ts", "  types.ts", "tests", "package.json", "README.md", "tsconfig.json"], "its entries stand under it")
        story.when("a file deep in a closed folder is opened by its path, as quick open does")
        bench.open(root.appendingPathComponent("src/api/checkout.ts").path)
        story.wait(for: "the way to it to be opened", seconds: 10) { bench.tree.rows.contains { $0.entry.name == "checkout.ts" } }
        story.expect(names().prefix(3).map { $0 }, ["src", "  api", "    checkout.ts"], "every folder on the way is open, so its row is there")
        story.when("src is closed again")
        bench.tree.toggle(root.appendingPathComponent("src").path)
        story.expect(names(), ["src", "tests", "package.json", "README.md", "tsconfig.json"], "its rows are gone, and those of the folder inside it")
    }

    func testTheFilesThatWereOpenOpenAgainWithTheProject() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        var bench = try XCTUnwrap(model.workbench)
        bench.open(root.appendingPathComponent("src/cart.ts").path)
        bench.open(root.appendingPathComponent("README.md").path)
        bench.open(root.appendingPathComponent("src/types.ts").path)
        bench.select(root.appendingPathComponent("README.md").path)
        story.given("three files open and the second one shown, one of which is then deleted, and the project closed")
        try FileManager.default.removeItem(at: root.appendingPathComponent("src/types.ts"))
        model.closeProject()
        story.when("the project is opened again")
        model.openProject(root, bridge: nil)
        bench = try XCTUnwrap(model.workbench)
        story.expect(bench.tabs.map(\.name), ["cart.ts", "README.md"], "the files that are still there have their tabs again")
        story.expect(bench.active ?? "", root.appendingPathComponent("README.md").path, "and the one that was shown is shown")
    }

    func testTheKeysOfThePageDoWhatTheMenuDoes() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        bench.open(root.appendingPathComponent("src/cart.ts").path)
        bench.open(root.appendingPathComponent("README.md").path)
        story.given("two files open, and keys that the editor page gives back to the app")
        model.editorKey(.quickOpen, nil)
        story.expect(bench.quickOpenShown, true, "Command P shows quick open")
        bench.quickOpenShown = false
        model.editorKey(.tree, nil)
        story.expect(bench.treeShown, false, "Command B hides the files")
        model.editorKey(.previousTab, nil)
        story.expect(bench.active ?? "", root.appendingPathComponent("src/cart.ts").path, "Command Shift [ shows the file before")
        model.editorKey(.nextTab, nil)
        story.expect(bench.active ?? "", root.appendingPathComponent("README.md").path, "Command Shift ] shows the file after")
        model.editorKey(.closeTab, nil)
        story.expect(bench.tabs.map(\.name), ["cart.ts"], "Command W closes the file that is shown")
        bench.railShown = false
        model.editorKey(.reference, nil)
        story.expect(bench.railShown, true, "Command L brings the rail back, for the entry box in it")
    }

    /// UX-5, UX-6, UX-31: what agents changed stays listed after their tabs are gone, git's
    /// marks are in the tree, and a change nobody claimed has only git's mark.
    func testWhatAgentsChangedStaysListedAndTheTreeShowsWhatGitSays() throws {
        let story = Story()
        let root = try StageFixture.make()
        let environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM": "1"]
        for arguments in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t.invalid", "commit", "-q", "-m", "first"]] {
            _ = Shell.output("/usr/bin/git", ["-C", root.path] + arguments, environment: environment, timeout: 20)
        }
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        func path(_ name: String) -> String { PathKey.canonical(root.appendingPathComponent(name).path) }
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path(name))) }
        func hears(_ pane: String, _ name: String, seq: UInt64, kind: DiskChange.Kind = .touched) {
            let now = Date()
            bench.heard([StageLiveTests.edited(seq, pane, path(name), at: now)])
            bench.take(DiskBatch(changes: [DiskChange(path: path(name), kind: kind, at: now)], folders: [], skipped: [], heard: now))
        }
        story.given("a project in a git repository with one commit, and following switched off so no tab opens")
        bench.toggleFollow()
        story.when("scout changes cart.ts twice, makes src/tax.ts, and removes src/format.ts")
        try write("src/cart.ts", "// changed\n")
        hears("scout", "src/cart.ts", seq: 1)
        hears("scout", "src/cart.ts", seq: 2)
        try write("src/tax.ts", "export const rate = 0.08;\n")
        hears("scout", "src/tax.ts", seq: 3)
        try FileManager.default.removeItem(atPath: path("src/format.ts"))
        bench.take(DiskBatch(changes: [DiskChange(path: path("src/format.ts"), kind: .gone, at: Date())], folders: [], skipped: [], heard: Date()))
        story.when("and README.md is changed by nobody that says so, as a formatter does")
        try write("README.md", "# other\n")
        let now = Date()
        bench.take(DiskBatch(changes: [DiskChange(path: path("README.md"), kind: .touched, at: now)], folders: [], skipped: [], heard: now))
        bench.refreshGit(soon: true)
        story.wait(for: "git's status to be read", seconds: 10) { bench.live.git[path("README.md")] != nil && bench.live.gitGone.contains(path("src/format.ts")) }
        let list = ChangesList.rows(bench.changes(of: "scout"), bench).map { "\($0.letter) \($0.folder)/\($0.name) \($0.detail)" }
        story.expect(list, ["N src/tax.ts new", "M src/cart.ts changed, 2 writes"], "scout's list has what it wrote, the newest first, with the new file as new")
        story.expect(bench.unseen[path("README.md")], nil, "the change nobody claimed is not counted as an agent's: no dot and no number (UX-6)")
        story.expect(bench.live.git[path("README.md")], .modified, "it has git's quiet mark instead")
        story.expect(bench.live.git[path("src/cart.ts")], .modified, "cart.ts is marked as changed since the last commit")
        story.expect(bench.live.git[path("src/tax.ts")], .untracked, "tax.ts as new")
        story.expect(bench.live.gitMark(path("src"), folderClosed: true), .modified, "the closed folder src says that something in it changed")
        let since = ChangesList.rows(git: bench.live.git, gone: bench.live.gitGone, bench).map { "\($0.letter) \($0.folder.isEmpty ? "" : $0.folder + "/")\($0.name)" }
        story.expect(since, ["M README.md", "M src/cart.ts", "D src/format.ts", "N src/tax.ts"], "the list since the last commit has all four, the deleted file too, which has no row in the tree")
        story.when("he asks for what scout changed in cart.ts")
        bench.show(bench.changes(of: "scout")[1], of: "scout")
        story.expect(bench.active, path("src/cart.ts"), "the file opens")
        let row = CompactAgentRow(row: CrewShotsTests.rows()[0], selected: false, scale: 1, file: "src/tax.ts", changed: 2) {}
        _ = row
    }

    /// The words git's answer is read from.
    func testGitsStatusIsReadWithRenamesAndFoldersThatAreNew() {
        let story = Story()
        let raw = " M src/cart.ts\0?? docs/\0R  src/money.ts\0src/format.ts\0D  old.md\0A  new.md\0"
        let found = GitStatus.parse(Data(raw.utf8), root: "/p").map { "\($0.mark.rawValue) \($0.path)\($0.from.map { " from " + $0 } ?? "")" }
        story.expect(found, ["M /p/src/cart.ts", "N /p/docs", "R /p/src/money.ts from /p/src/format.ts", "D /p/old.md", "A /p/new.md"], "each entry with its mark, a rename with its old name, a new folder as one entry")
    }

    func testTheTreeAndTheRailGiveWayToTheEditorInANarrowWindow() {
        let story = Story()
        func widths(_ window: CGFloat, tree: Bool = true, rail: Bool = true) -> String {
            let found = StageView.widths(window: window, tree: Double(Stage.tree), rail: Double(Stage.rail), treeShown: tree, railShown: rail)
            return "tree \(Int(found.tree)), rail \(Int(found.rail)), editor \(Int(window - found.tree - found.rail))"
        }
        story.expect(widths(1440), "tree 232, rail 344, editor 864", "a wide window has the tree, the rail and the editor between them")
        story.expect(widths(1440, tree: false), "tree 0, rail 344, editor 1096", "hidden files give their room to the editor")
        story.expect(widths(1440, rail: false), "tree 232, rail 0, editor 1208", "a hidden rail gives its room to the editor")
        story.expect(widths(900), "tree 191, rail 304, editor 405", "at 900 points the rail and the tree narrow so the editor keeps \(Int(Stage.editorShare * 100)) parts in a hundred of the window (UX-15: it had 324)")
        story.expect(widths(899), "tree 0, rail 304, editor 595", "under \(Int(Stage.narrow)) points the tree goes and the rail is at its least")
        story.expect(widths(700), "tree 0, rail 304, editor 396", "a window of 700 points gives the editor all the rail can spare (UX-15: it had 355)")
        story.expect(widths(640), "tree 0, rail 304, editor 336", "at the least window the editor still has more than its least")
        for window in stride(from: CGFloat(640), through: 3000, by: 37) {
            let found = StageView.widths(window: window, tree: 400, rail: 520, treeShown: true, railShown: true)
            if window - found.tree - found.rail < Stage.editorLeast - 0.5 {
                story.expect(false, "the editor keeps \(Int(Stage.editorLeast)) points at every width", actual: "at \(window): tree \(found.tree), rail \(found.rail)")
                return
            }
        }
        story.then("with the widest tree and rail, the editor keeps its least at every window width from 640 to 3000")
    }

    func testFollowingStaysWithOneFileForAMomentWhenSeveralAgentsWriteAtOnce() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        func path(_ name: String) -> String { PathKey.canonical(root.appendingPathComponent(name).path) }
        let start = Date()
        /// An agent's report and the change on disk it belongs to, so long after the start.
        func writes(_ pane: String, _ name: String, at seconds: Double, seq: UInt64) {
            let when = start.addingTimeInterval(seconds)
            bench.heard([StageLiveTests.edited(seq, pane, path(name), at: when)])
            bench.take(DiskBatch(changes: [DiskChange(path: path(name), kind: .touched, at: when)], folders: [], skipped: [], heard: when))
        }
        story.given("following whoever writes, and no file open")
        story.when("scout writes cart.ts")
        writes("scout", "src/cart.ts", at: 0, seq: 1)
        story.expect(bench.active ?? "", path("src/cart.ts"), "the editor goes to cart.ts")
        story.when("fixer writes types.ts 0.2 s later, and scout writes format.ts 0.4 s after the start")
        writes("fixer", "src/types.ts", at: 0.2, seq: 2)
        writes("scout", "src/format.ts", at: 0.4, seq: 3)
        story.expect(bench.active ?? "", path("src/cart.ts"), "the editor stays with cart.ts: it does not jump between files several times a second")
        story.expect(bench.unseen[path("src/types.ts")], 1, "the file it did not go to is marked as changed instead")
        story.expect(bench.lastEdit["fixer"]?.path ?? "", path("src/types.ts"), "and the agent's row still knows where it wrote")
        story.expect(bench.waiting, [path("src/types.ts"), path("src/format.ts")], "both files wait in line for the front, the one written first before the other")
        story.when("\(Stage.Motion.stay) s have passed since the editor last moved")
        story.wait(for: "the first file in line to come to the front", seconds: Stage.Motion.stay + 2) { bench.active == path("src/types.ts") }
        let came = Date().timeIntervalSince(start)
        story.expect(came >= Stage.Motion.stay - 0.1, "it came after the editor had stayed \(Stage.Motion.stay) s with cart.ts, not sooner", actual: String(format: "%.2f s", came))
        story.wait(for: "the second file in line to come after it", seconds: Stage.Motion.stay + 2) { bench.active == path("src/format.ts") }
        let second = Date().timeIntervalSince(start)
        story.expect(second - came >= Stage.Motion.stay - 0.1, "and that one after another \(Stage.Motion.stay) s", actual: String(format: "%.2f s after the first", second - came))
        story.expect(bench.waiting, [], "nobody waits any more")
    }

    func testATextIsFoundInTheProjectsFilesAndItsLineOpens() throws {
        let story = Story()
        let root = try StageFixture.make()
        let model = model()
        model.openProject(root, bridge: nil)
        let bench = try XCTUnwrap(model.workbench)
        story.given("the project, and find in files shown")
        bench.showSearch()
        story.expect(bench.searchShown, true, "the search is shown")
        story.wait(for: "the files of the project to be known", seconds: 10) { !bench.index.isEmpty }
        story.when("subtotal is looked for")
        bench.search("subtotal")
        story.wait(for: "the lines that have it", seconds: 10) { !bench.hits.isEmpty && !bench.searching }
        story.expect(bench.hits.map { "\($0.path):\($0.line)" }, ["src/cart.ts:4", "src/cart.ts:11"], "both lines of cart.ts that have it are found, with their numbers")
        story.when("one letter is written")
        bench.search("s")
        story.expect(bench.hits.count, 0, "nothing is looked for under two letters")
        story.when("the second line is opened")
        bench.search("subtotal")
        story.wait(for: "the lines again", seconds: 10) { bench.hits.count == 2 }
        bench.open(bench.hits[1])
        story.expect(bench.active ?? "", PathKey.canonical(root.appendingPathComponent("src/cart.ts").path), "cart.ts is in front")
        story.expect(bench.searchShown, false, "and the search is gone")
    }
}
