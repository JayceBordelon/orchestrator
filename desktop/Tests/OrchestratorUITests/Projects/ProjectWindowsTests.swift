import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Each project has a window of its own, with its own store and model. Two
/// projects are open at once and neither sees the other's orchestrator or agents.
@MainActor
final class ProjectWindowsTests: XCTestCase {
    private var base = URL(fileURLWithPath: "/tmp")
    private var made: [URL] = []
    /// What the runtime was asked to open, in order.
    private var asked: [String] = []
    private var started = 0
    private var windowsMade: [String] = []

    override func setUp() async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("windows-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        asked = []
        started = 0
        windowsMade = []
    }

    override func tearDown() async throws {
        for url in made + [base] { try? FileManager.default.removeItem(at: url) }
        made = []
        AppModel.windows = nil
    }

    private func folder() throws -> String {
        let url = try StageFixture.make()
        made.append(url.deletingLastPathComponent())
        return PathKey.canonical(url.path)
    }

    /// The runtime of the test: each folder is a workspace, named in the order asked.
    private func workspace(_ root: String) -> String { "w\(3 + (Array(Set(asked)).sorted().firstIndex(of: root) ?? 0))" }

    private func parts(window: Bool = false) -> ProjectWindowParts {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        return ProjectWindowParts(
            makeStore: { SessionStore(location: location, launcher: ServerLauncher(binary: nil)) },
            makePool: {
                let pool = TerminalPool(location: location, metal: false)
                pool.fixtures = [:]
                return pool
            },
            messages: { [base] root in MessageFile(directory: ProjectWindows.messageFolder(root, in: base)) },
            makeBridge: { nil },
            makeWindow: { [weak self] site in
                self?.windowsMade.append(site.root)
                guard window else { return nil }
                let made = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
                made.isReleasedWhenClosed = false
                return made
            },
            kept: KeptProjectsFile(url: base.appendingPathComponent("projects.json")),
            defaults: UserDefaults(suiteName: "windows-\(UUID().uuidString)")!,
            start: { [weak self] _ in self?.started += 1 },
            opener: { [weak self] path in
                guard let self else { throw CancellationError() }
                self.asked.append(path)
                let id = "w\(2 + self.asked.count)"
                return ApiClient.ProjectOpened(project: OpenProject(root: path, workspaceID: id, masterPaneID: "\(id):p1"), created: true)
            })
    }

    func testTwoFoldersAreTwoWindowsEachOnItsOwnProjectAndNeitherSeesTheOther() throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts()), alpha = try folder(), beta = try folder()
        story.when("alpha and then beta are opened")
        let first = try XCTUnwrap(windows.open(alpha).site), second = try XCTUnwrap(windows.open(beta).site)
        story.wait(for: "both to be the runtime's") { first.model.runtimeProject != nil && second.model.runtimeProject != nil }
        story.expect(windows.sites.map(\.root), [alpha, beta], "two sites, in the order they were opened")
        story.expect(windowsMade, [alpha, beta], "a window was made for each, once")
        story.expect(started, 2, "each store was started once")
        story.expect(first.store === second.store, false, "the two windows do not share a store")
        story.expect(first.model === second.model, false, "nor a model")
        story.expect(first.pool === second.pool, false, "nor their terminals")
        story.expect(asked.map(PathKey.canonical), [alpha, beta], "the runtime was asked to open each folder once")
        story.expect(first.store.scope, .project(workspaceID: "w3"), "alpha's window is about alpha's workspace")
        story.expect(second.store.scope, .project(workspaceID: "w4"), "beta's window is about beta's workspace")
        story.expect(first.model.workbench.map { PathKey.canonical($0.project.root.path) }, alpha, "alpha's window shows alpha's files")
        story.expect(second.model.workbench.map { PathKey.canonical($0.project.root.path) }, beta, "beta's window shows beta's files")
        story.then("what each window sees of one runtime with both projects")
        let runtime = try SessionScopeTestsRuntime.make(alpha: alpha, beta: beta)
        let seenByAlpha = runtime.scoped(to: first.store.scope), seenByBeta = runtime.scoped(to: second.store.scope)
        story.expect(seenByAlpha.masterPane?.paneID, "w3:p1", "alpha's window talks to alpha's orchestrator")
        story.expect(seenByAlpha.agents.map(\.name), ["alpha-orchestrator", "scout"], "and sees only alpha's agents")
        story.expect(seenByBeta.masterPane?.paneID, "w4:p1", "beta's window talks to beta's orchestrator")
        story.expect(seenByBeta.agents.map(\.name), ["beta-orchestrator", "fixer"], "and sees only beta's agents")
    }

    func testAWindowNeverShowsTheHomeOrchestratorWhileItWaitsForItsWorkspace() throws {
        let story = Story()
        var parts = parts()
        story.given("a runtime that does not answer yet")
        parts.opener = { _ in throw WireError.io(ECONNREFUSED) }
        let windows = ProjectWindows(parts: parts), alpha = try folder()
        let site = try XCTUnwrap(windows.open(alpha).site)
        story.expect(site.store.scope, .pending, "the window is about nothing of the runtime yet")
        let runtime = try SessionScopeTestsRuntime.make(alpha: alpha, beta: "/projects/beta")
        story.expect(runtime.scoped(to: site.store.scope).masterPane?.paneID, nil, "so it shows no orchestrator, least of all home's or another project's")
        story.expect(site.store.scope.liveFile, "master-live-pending.jsonl", "and reads no one's reply")
    }

    func testAFolderThatHasAWindowBringsItForwardAndOpensNothingTwice() throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts(window: true)), alpha = try folder()
        let first = try XCTUnwrap(windows.open(alpha).site)
        story.when("the same folder is asked for again, written with ..")
        let again = windows.open(alpha + "/src/..")
        guard case let .focused(site) = again else { return XCTFail("expected the window to be brought forward, got \(again)") }
        story.expect(site === first, true, "it is the same site")
        story.expect(windows.sites.count, 1, "there is one window")
        story.expect(windowsMade, [alpha], "no second window was made")
        story.expect(started, 1, "and no second store was started")
    }

    func testAFileOrAMissingFolderOpensNothingAndSaysWhy() throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts()), alpha = try folder()
        for (path, expected) in [
            (alpha + "/README.md", "\(Project.shown(alpha + "/README.md")) is a file. A project is a folder."),
            (alpha + "/missing", "There is no folder at \(Project.shown(alpha + "/missing"))."),
        ] {
            guard case let .refused(why) = windows.open(path) else { return XCTFail("expected a refusal for \(path)") }
            story.expect(why, expected, "what the person reads for \(path)")
        }
        story.expect(windows.sites.count, 0, "nothing was opened")
        story.expect(windows.kept, KeptProjects(), "and nothing is remembered of it")
        story.expect(asked, [], "the runtime was not asked")
    }

    func testClosingAWindowEndsItsOwnPartsAndNothingOfTheOtherOrOfTheRuntime() throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts(window: true)), alpha = try folder(), beta = try folder()
        let first = try XCTUnwrap(windows.open(alpha).site), second = try XCTUnwrap(windows.open(beta).site)
        story.wait(for: "both to be the runtime's") { first.model.runtimeProject != nil && second.model.runtimeProject != nil }
        var closed: [String] = []
        windows.onClosed = { closed.append($0.root) }
        let window = try XCTUnwrap(first.window)
        story.when("alpha's window is closed")
        story.expect(windows.closed(window: window), true, "the window is known as a project's")
        story.expect(windows.sites.map(\.root), [beta], "only beta is left")
        story.expect(closed, [alpha], "the shell is told that alpha is gone, once")
        story.expect(first.window == nil, true, "alpha's site holds no window any more")
        story.expect(second.store.scope, .project(workspaceID: "w4"), "beta's window is untouched")
        story.expect(asked.map(PathKey.canonical), [alpha, beta], "the runtime was asked nothing: closing a window ends no session")
        story.expect(windows.kept.open, [beta], "alpha is not open any more")
        story.expect(windows.kept.recent, [beta, alpha], "and stays recent")
        story.expect(windows.closed(window: NSWindow()), false, "a window that is no project's is not taken for one")
    }

    func testTheFoldersThatWereOpenComeBackAtLaunchAndOneThatIsGoneIsNamed() throws {
        let story = Story()
        let alpha = try folder(), beta = try folder(), gone = PathKey.canonical(base.path) + "/gone"
        story.given("an app that had alpha, a folder that is deleted since, and beta open when it ended")
        do {
            let before = ProjectWindows(parts: parts())
            try FileManager.default.createDirectory(atPath: gone, withIntermediateDirectories: true)
            for path in [alpha, gone, beta] { before.open(path) }
            before.stopAll()
            try FileManager.default.removeItem(atPath: gone)
        }
        asked = []
        windowsMade = []
        started = 0
        story.when("the app starts again")
        let windows = ProjectWindows(parts: parts())
        story.expect(windows.sites.count, 0, "before restore nothing has a window")
        let missing = windows.restore()
        story.expect(windows.sites.map(\.root), [alpha, beta], "alpha and beta have their windows again, in their order")
        story.expect(windowsMade, [alpha, beta], "one window each")
        story.expect(missing, [gone], "the folder that is gone is named, and opens no window")
        story.expect(windows.kept.open, [alpha, beta], "the kept list holds what is really open")
        story.expect(windows.recent.contains(gone), true, "the folder that is gone stays recent, so it is not lost if it comes back")
        story.wait(for: "the runtime to be asked for both") { asked.count == 2 }
        story.expect(asked.map(PathKey.canonical).sorted(), [alpha, beta].sorted(), "each is opened in the runtime again, which answers with the workspace that still runs")
        story.expect(windows.restore(), [], "a second restore does nothing")
        story.expect(windows.sites.count, 2, "and opens nothing twice")
    }

    func testQuittingKeepsTheFoldersOpenForTheNextLaunch() throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts()), alpha = try folder()
        windows.open(alpha)
        story.when("the app ends")
        windows.stopAll()
        story.expect(windows.sites.count, 0, "every site is ended")
        story.expect(KeptProjectsFile(url: base.appendingPathComponent("projects.json")).load().open, [alpha], "the file still names alpha as open")
    }

    func testOrchestratorOpenGoesToTheFoldersOwnWindow() async throws {
        let story = Story()
        let windows = ProjectWindows(parts: parts()), alpha = try folder()
        story.given("the app's own model, on the home orchestrator, and the windows of the projects")
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let home = AppModel(
            store: SessionStore(location: location, launcher: ServerLauncher(binary: nil)), pool: pool,
            defaults: UserDefaults(suiteName: "windows-home-\(UUID().uuidString)")!, messages: PictureTests.messages())
        AppModel.windows = windows
        story.when("orchestrator open asks the app's socket for alpha")
        let answer = await home.openFromOutside(alpha + "/.")
        story.expect(answer, .opened(path: alpha), "the answer names the folder, canonical")
        story.expect(windows.sites.map(\.root), [alpha], "alpha has a window of its own")
        story.expect(home.workbench == nil, true, "the home window is not turned into the project")
        story.expect(home.store.scope, .home, "and stays on the home orchestrator")
        let file = await home.openFromOutside(alpha + "/README.md")
        story.expect(file, .refused(code: "not_a_folder", message: "\(Project.shown(alpha + "/README.md")) is a file. A project is a folder."), "a file is refused as before")
    }

    func testEachProjectKeepsItsUnsentTextInAFolderOfItsOwnThatIsTheSameAtEveryLaunch() {
        let story = Story()
        let base = URL(fileURLWithPath: "/state")
        let alpha = ProjectWindows.messageFolder("/projects/alpha", in: base), beta = ProjectWindows.messageFolder("/projects/beta", in: base)
        story.expect(alpha.path, "/state/projects/875b61f8ea0be217", "alpha's folder: the FNV-1a hash of its path in hex, which does not change between launches")
        story.expect(alpha == beta, false, "beta's is another")
        story.expect(ProjectWindows.messageFolder("/projects/alpha", in: base), alpha, "asked again it is the same")
    }
}

/// One runtime with home and two projects, as `session.snapshot` tells it.
enum SessionScopeTestsRuntime {
    static func make(alpha: String, beta: String) throws -> SessionSnapshot {
        func pane(_ workspace: String, _ number: Int) -> String {
            #"{"pane_id":"\#(workspace):p\#(number)","terminal_id":"t-\#(workspace)-\#(number)","workspace_id":"\#(workspace)","tab_id":"\#(workspace):t\#(number)","agent_status":"idle","revision":1}"#
        }
        func agent(_ workspace: String, _ number: Int, _ name: String) -> String {
            #"{"pane_id":"\#(workspace):p\#(number)","terminal_id":"t-\#(workspace)-\#(number)","workspace_id":"\#(workspace)","tab_id":"\#(workspace):t\#(number)","name":"\#(name)","agent":"claude","agent_status":"working","state_change_seq":1,"revision":1,"focused":false}"#
        }
        func tabs(_ workspace: String) -> String { (1...2).map { #"{"tab_id":"\#(workspace):t\#($0)","workspace_id":"\#(workspace)"}"# }.joined(separator: ",") }
        let json = """
            {"version":"0.9.5","protocol":22,"layouts":[],
             "workspaces":[{"workspace_id":"w1","label":"home"},
                           {"workspace_id":"w3","label":"alpha","project_root":\(String(reflecting: alpha))},
                           {"workspace_id":"w4","label":"beta","project_root":\(String(reflecting: beta))}],
             "tabs":[\(tabs("w1")),\(tabs("w3")),\(tabs("w4"))],
             "panes":[\(pane("w1", 1)),\(pane("w1", 2)),\(pane("w3", 1)),\(pane("w3", 2)),\(pane("w4", 1)),\(pane("w4", 2))],
             "agents":[\(agent("w1", 1, "orchestrator")),\(agent("w1", 2, "home-helper")),
                       \(agent("w3", 1, "alpha-orchestrator")),\(agent("w3", 2, "scout")),
                       \(agent("w4", 1, "beta-orchestrator")),\(agent("w4", 2, "fixer"))]}
            """
        return try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
    }
}
