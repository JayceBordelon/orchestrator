import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A window on a folder is a window on that project's own orchestrator: the folder
/// is opened in the runtime, and the store shows that workspace and nothing else.
@MainActor
final class ProjectAttachTests: XCTestCase {
    /// What the runtime was asked, and what it answers.
    private final class Runtime {
        var asked: [String] = []
        var answer: (String) throws -> ApiClient.ProjectOpened = { path in
            ApiClient.ProjectOpened(project: OpenProject(root: path, workspaceID: "w3", masterPaneID: "w3:p1"), created: true)
        }
    }

    private func model(_ runtime: Runtime) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "attach-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
        model.projectOpener = { path in
            runtime.asked.append(path)
            return try runtime.answer(path)
        }
        return model
    }

    private var made: [URL] = []

    private func folder() throws -> URL {
        let url = try StageFixture.make()
        made.append(url.deletingLastPathComponent())
        return url
    }

    override func tearDown() {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made = []
    }

    func testOpeningAFolderOpensItInTheRuntimeAndTurnsTheWindowToItsOrchestrator() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        story.given("a window on the home orchestrator")
        story.expect(model.store.scope, .home, "before: the scope is home")
        story.when("the folder \(root.lastPathComponent) is opened")
        XCTAssertTrue(model.openProject(root, bridge: nil))
        story.wait(for: "the project to be the runtime's") { model.runtimeProject != nil }
        story.expect(runtime.asked, [root.path], "the runtime was asked once, for exactly this folder")
        story.expect(model.runtimeProject, OpenProject(root: root.path, workspaceID: "w3", masterPaneID: "w3:p1"), "the window knows the project's workspace and its orchestrator's pane")
        story.expect(model.store.scope, .project(workspaceID: "w3"), "the store is about that workspace now, so rows and the entry box are the project's")
        story.expect(model.notice, nil, "nothing is said to the person")
    }

    func testClosingTheProjectGivesTheWindowBackToTheHomeOrchestratorAndEndsNothing() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        XCTAssertTrue(model.openProject(root, bridge: nil))
        story.wait(for: "the project to be the runtime's") { model.runtimeProject != nil }
        story.when("the project is closed")
        model.closeProject()
        story.expect(model.store.scope, .home, "the scope is home again")
        story.expect(model.runtimeProject, nil, "the window has no project")
        story.expect(runtime.asked, [root.path], "the runtime was asked nothing more: closing a window ends no session")
    }

    func testARefusalOfTheRuntimeIsSaidOnceAndTheWindowStaysOnHome() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        runtime.answer = { _ in throw ApiFailure(code: "unknown_method", message: "unknown method") }
        story.given("a runtime that is older than the app and has no projects")
        story.when("a folder is opened")
        XCTAssertTrue(model.openProject(root, bridge: nil))
        story.wait(for: "the person to be told") { model.notice != nil }
        story.expect(
            model.notice, "This runtime is older than the app and has no projects yet. Restart the runtime to open folders with an orchestrator of their own.",
            "what the person reads")
        story.expect(model.store.scope, .home, "the window stays on the home orchestrator, so the chat still works")
        story.expect(model.workbench?.project.root, root, "the files of the folder are shown all the same")
        story.expect(runtime.asked.count, 1, "it is not asked again and again")
    }

    func testARuntimeThatIsNotThereYetIsAskedAgainOnceItIsLive() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        var fails = true
        runtime.answer = { path in
            if fails { throw WireError.io(ECONNREFUSED) }
            return ApiClient.ProjectOpened(project: OpenProject(root: path, workspaceID: "w5", masterPaneID: "w5:p1"), created: true)
        }
        story.given("no runtime answers, as at launch before it is up")
        model.store.show(phase: .starting, rows: [], journal: [], master: nil, masterState: .unknown)
        story.when("the folder of the last time is opened again")
        XCTAssertTrue(model.openProject(root, bridge: nil))
        story.wait(for: "the first try") { runtime.asked.count == 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        story.expect(runtime.asked.count, 1, "while nothing is live it is not asked again by a clock")
        story.expect(model.store.scope, .home, "and the window is on home meanwhile")
        story.when("the runtime comes up")
        fails = false
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
        story.wait(for: "the project to be the runtime's", seconds: 5) { model.runtimeProject != nil }
        story.expect(model.store.scope, .project(workspaceID: "w5"), "the window is on the project's orchestrator")
        story.expect(model.notice, nil, "nothing was said to the person about the wait")
    }

    func testOnlyTheFolderThatIsOpenNowCounts() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), first = try folder(), second = try folder()
        runtime.answer = { path in
            ApiClient.ProjectOpened(project: OpenProject(root: path, workspaceID: path == first.path ? "w3" : "w4", masterPaneID: "x:p1"), created: true)
        }
        story.when("one folder is opened and at once another")
        XCTAssertTrue(model.openProject(first, bridge: nil))
        XCTAssertTrue(model.openProject(second, bridge: nil))
        story.wait(for: "the second project to be the runtime's") { model.runtimeProject?.root == second.path }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        story.expect(model.store.scope, .project(workspaceID: "w4"), "the window is on the second project, whatever order the answers came in")
        story.expect(runtime.asked.last, second.path, "the runtime was asked for the second folder last")
    }

    func testAnotherRuntimeIsAskedForTheProjectAgain() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        XCTAssertTrue(model.openProject(root, bridge: nil))
        story.wait(for: "the project to be the runtime's") { model.runtimeProject != nil }
        story.when("the runtime is started anew, and calls the project w8 now")
        runtime.answer = { path in ApiClient.ProjectOpened(project: OpenProject(root: path, workspaceID: "w8", masterPaneID: "w8:p1"), created: true) }
        model.store.onNewServer?()
        story.wait(for: "the window to be on the new workspace") { model.store.scope == .project(workspaceID: "w8") }
        story.expect(runtime.asked, [root.path, root.path], "the same folder was opened in the new runtime")
    }

    func testTheLanesOfTheWindowFollowWhereItsAgentsWorkAndGitIsAskedOnlyForAChange() throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        let project = PathKey.canonical(root.path)
        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var _folders: [String] = []
            var folders: [String] { lock.withLock { _folders } }
            func add(_ folder: String) { lock.withLock { _folders.append(folder) } }
        }
        let asked = Asked()
        story.given("a project whose repository has the worktrees scout and fixer, as git would list them")
        model.checkoutsOf = { folder in
            asked.add(folder)
            return [
                Checkout(path: project, branch: "main", isMain: true),
                Checkout(path: "/worktrees/shop-scout", branch: "scout", isMain: false),
                Checkout(path: "/worktrees/shop-fixer", branch: "fixer", isMain: false),
            ]
        }
        func row(_ id: String, _ name: String, _ cwd: String?, state: RowState = .working) -> AgentRow {
            AgentRow(id: id, name: name, kind: "claude", state: state, since: Date(timeIntervalSince1970: 0), cwd: cwd)
        }
        func show(_ rows: [AgentRow]) { model.store.show(phase: .live, rows: rows, journal: [], master: PictureTests.master, masterState: .idle) }
        XCTAssertTrue(model.openProject(root, bridge: nil))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        story.expect(asked.folders, [], "with no agent anywhere git is not started at all")
        story.expect(model.lanes.lanes, [], "and there are no lanes")
        story.when("scout works in its worktree and another agent in the project folder itself")
        show([row("w3:p2", "scout", "/worktrees/shop-scout/src"), row("w3:p3", "inplace", root.path)])
        story.wait(for: "scout's lane") { model.lanes.lanes.count == 1 }
        story.expect(
            model.lanes.lanes, [Lane(id: "w3:p2", agent: "scout", checkout: "/worktrees/shop-scout", branch: "scout", root: "/worktrees/shop-scout")],
            "scout is the one lane. The agent in the project folder edits his checkout and has none")
        story.expect(asked.folders, [root.path], "git was asked once, for the project's folder")
        story.when("the same agents are told again, with another activity but the same folders")
        var same = [row("w3:p2", "scout", "/worktrees/shop-scout/src"), row("w3:p3", "inplace", root.path)]
        same[0].activity = "writing tests"
        show(same)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        story.expect(asked.folders, [root.path], "git was not asked again: nothing about who works where changed")
        story.when("fixer starts in its own worktree")
        show(same + [row("w3:p4", "fixer", "/worktrees/shop-fixer")])
        story.wait(for: "fixer's lane") { model.lanes.lanes.count == 2 }
        story.expect(model.lanes.lanes.map(\.agent), ["scout", "fixer"], "both lanes, in the order of the agents")
        story.expect(model.lanes.place(of: "/worktrees/shop-fixer/src/cart.ts")?.projectPath, project + "/src/cart.ts", "a file fixer writes is shown on the project's src/cart.ts")
        story.expect(asked.folders.count, 2, "git was asked once more, for the change")
        story.when("scout has ended")
        show([row("w3:p2", "scout", "/worktrees/shop-scout/src", state: .ended), row("w3:p4", "fixer", "/worktrees/shop-fixer")])
        story.wait(for: "only fixer's lane to be left") { model.lanes.lanes.map(\.agent) == ["fixer"] }
        story.when("the project is closed")
        model.closeProject()
        story.expect(model.lanes, .none, "a window without a project has no lanes")
    }

    func testAFolderAskedForFromOutsideIsCheckedAndAFileIsRefusedInPlainWords() async throws {
        let story = Story()
        let runtime = Runtime(), model = model(runtime), root = try folder()
        var front: [URL] = []
        model.onOpenFromOutside = { front.append($0) }
        story.when("orchestrator open names a file")
        let file = root.appendingPathComponent("README.md").path
        let refused = await model.openFromOutside(file)
        story.expect(refused, .refused(code: "not_a_folder", message: "\(Project.shown(file)) is a file. A project is a folder."), "a file is refused, with the reason")
        story.when("it names a folder that is not there")
        let missing = await model.openFromOutside(root.path + "/missing")
        story.expect(missing, .refused(code: "not_a_folder", message: "There is no folder at \(Project.shown(root.path + "/missing"))."), "a missing folder is refused, with the reason")
        story.expect(model.workbench == nil, true, "nothing was opened")
        story.expect(front, [], "and the window was not brought forward for a refusal")
        story.expect(runtime.asked, [], "the runtime was not asked")
    }
}
