import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// What one window sees of a runtime with projects: its own orchestrator and its
/// own agents, and nothing of another project.
final class SessionScopeTests: XCTestCase {
    /// Home (w1) with its orchestrator and one agent, an old style extra workspace
    /// (w2) with one agent, and two projects (w3 alpha, w4 beta) with an orchestrator
    /// and one agent each.
    static func runtime(projects: Bool = true) throws -> SessionSnapshot {
        func pane(_ workspace: String, _ number: Int) -> String {
            #"{"pane_id":"\#(workspace):p\#(number)","terminal_id":"t-\#(workspace)-\#(number)","workspace_id":"\#(workspace)","tab_id":"\#(workspace):t\#(number)","agent_status":"idle","revision":1}"#
        }
        func agent(_ workspace: String, _ number: Int, _ name: String) -> String {
            #"{"pane_id":"\#(workspace):p\#(number)","terminal_id":"t-\#(workspace)-\#(number)","workspace_id":"\#(workspace)","tab_id":"\#(workspace):t\#(number)","name":"\#(name)","agent":"claude","agent_status":"working","state_change_seq":1,"revision":1,"focused":false}"#
        }
        func tabs(_ workspace: String, _ count: Int) -> String {
            (1...count).map { #"{"tab_id":"\#(workspace):t\#($0)","workspace_id":"\#(workspace)"}"# }.joined(separator: ",")
        }
        let alpha = projects ? #","project_root":"/projects/alpha""# : ""
        let beta = projects ? #","project_root":"/projects/beta""# : ""
        let json = """
            {"version":"0.9.5","protocol":22,
             "layouts":[{"panes":[{"pane_id":"w1:p1","rect":{"width":80,"height":24}},{"pane_id":"w3:p1","rect":{"width":100,"height":30}}]},
                        {"panes":[{"pane_id":"w4:p2","rect":{"width":90,"height":20}}]}],
             "workspaces":[{"workspace_id":"w1","label":"home"},{"workspace_id":"w2","label":"extra"},
                           {"workspace_id":"w3","label":"alpha"\(alpha)},{"workspace_id":"w4","label":"beta"\(beta)}],
             "tabs":[\(tabs("w1", 2)),\(tabs("w2", 1)),\(tabs("w3", 2)),\(tabs("w4", 2))],
             "panes":[\(pane("w1", 1)),\(pane("w1", 2)),\(pane("w2", 1)),\(pane("w3", 1)),\(pane("w3", 2)),\(pane("w4", 1)),\(pane("w4", 2))],
             "agents":[\(agent("w1", 1, "orchestrator")),\(agent("w1", 2, "home-helper")),\(agent("w2", 1, "extra-helper")),
                       \(agent("w3", 1, "alpha-orchestrator")),\(agent("w3", 2, "scout")),
                       \(agent("w4", 1, "beta-orchestrator")),\(agent("w4", 2, "fixer"))]}
            """
        return try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
    }

    func testAProjectWindowSeesOnlyItsOwnOrchestratorAndAgents() throws {
        let story = Story()
        story.given("a runtime with home, an extra workspace and the projects alpha (w3) and beta (w4)")
        let whole = try Self.runtime()
        for (workspace, master, agents) in [("w3", "w3:p1", ["w3:p1", "w3:p2"]), ("w4", "w4:p1", ["w4:p1", "w4:p2"])] {
            story.when("the snapshot is scoped to the project \(workspace)")
            let scoped = whole.scoped(to: .project(workspaceID: workspace))
            story.expect(scoped.workspaces.map(\.workspaceID), [workspace], "\(workspace): only its own workspace is left")
            story.expect(scoped.masterPane?.paneID, master, "\(workspace): the orchestrator of the window is the project's own first pane")
            story.expect(scoped.agents.map(\.paneID), agents, "\(workspace): only its own agents are left")
            story.expect(scoped.panes.map(\.paneID), agents, "\(workspace): only its own panes are left")
            story.expect(scoped.tabs.map(\.workspaceID), [workspace, workspace], "\(workspace): only its own tabs are left")
        }
        story.then("the sizes of panes follow the scope too")
        story.expect(whole.scoped(to: .project(workspaceID: "w3")).layouts?.map { $0.panes.map(\.paneID) }, [["w3:p1"]], "alpha keeps the size of its pane and no layout of another workspace")
        story.expect(whole.scoped(to: .project(workspaceID: "w4")).layouts?.map { $0.panes.map(\.paneID) }, [["w4:p2"]], "beta keeps the size of its pane")
    }

    func testTheHomeWindowSeesEverythingThatIsNoProject() throws {
        let story = Story()
        story.given("the same runtime")
        let whole = try Self.runtime()
        story.when("the snapshot is scoped to home")
        let home = whole.scoped(to: .home)
        story.expect(home.workspaces.map(\.workspaceID), ["w1", "w2"], "home keeps the first workspace and the one that is no project")
        story.expect(home.masterPane?.paneID, "w1:p1", "the home orchestrator is the first pane of the first workspace")
        story.expect(home.agents.map(\.paneID), ["w1:p1", "w1:p2", "w2:p1"], "home's agents, and none of a project")
        story.expect(home.layouts?.map { $0.panes.map(\.paneID) }, [["w1:p1"]], "home keeps only its own sizes")
    }

    func testWithoutProjectsHomeIsTheWholeRuntimeUnchanged() throws {
        let story = Story()
        story.given("a runtime of before, where no workspace has a folder")
        let whole = try Self.runtime(projects: false)
        story.expect(whole.projectWorkspaces, [], "no workspace is a project")
        story.then("scoping to home changes nothing at all")
        story.expect(whole.scoped(to: .home), whole, "home of a runtime without projects is the runtime as it is")
    }

    func testAProjectThatIsGoneLeavesAnEmptyWindowAndNoOtherOrchestrator() throws {
        let story = Story()
        let whole = try Self.runtime()
        story.when("the snapshot is scoped to a workspace that is not there")
        let gone = whole.scoped(to: .project(workspaceID: "w9"))
        story.expect(gone.masterPane?.paneID, nil, "no orchestrator: never the one of another project or of home")
        story.expect(gone.agents.map(\.paneID), [], "no agents")
    }

    func testAStepOfTheJournalBelongsToTheScopeOfItsPane() throws {
        let story = Story()
        let projects: Set<String> = ["w3", "w4"]
        func entry(_ pane: String) -> JournalEntry { JournalEntry(seq: 1, atMs: 1, kind: .prompted, paneID: pane) }
        // (pane, home, alpha, beta)
        let table: [(String, Bool, Bool, Bool)] = [
            ("w1:p2", true, false, false),
            ("w2:p1", true, false, false),
            ("w3:p2", false, true, false),
            ("w4:p1", false, false, true),
            // Of a workspace that was closed: no project now, so it is history of home.
            ("w7:p3", true, false, false),
            // The runtime's own steps have no pane and are told everywhere.
            ("", true, true, true),
        ]
        for (pane, home, alpha, beta) in table {
            let got = [
                SessionScope.home.holds(entry(pane), projects: projects),
                SessionScope.project(workspaceID: "w3").holds(entry(pane), projects: projects),
                SessionScope.project(workspaceID: "w4").holds(entry(pane), projects: projects),
            ]
            story.expect(got, [home, alpha, beta], "a step of the pane \(pane.debugDescription) is held by [home, alpha, beta]")
        }
        story.when("an agent of the home workspace (w2:p1) reports that it edited a file, and the window is on project w4")
        let edit = JournalEntry(seq: 7, atMs: 50, kind: .edited, paneID: "w2:p1")
        story.expect(SessionScope.project(workspaceID: "w4").holds(edit, projects: projects), false, "the step is not one of that window's own agents, so it is not listed there")
        story.expect(SessionStore.edits([entry("w4:p1"), edit]).map(\.seq), [7], "but the report of the edit is given to the window all the same: its editor shows who wrote its files, whoever they work for")
        story.expect(SessionStore.edits([edit], after: 50).isEmpty, "what happened before the app looked is not told as news")
        story.expect(SessionScope.workspace(ofPane: "w3:p2"), "w3", "the workspace is read from the pane's id")
        story.expect(SessionScope.workspace(ofPane: ":p2"), nil, "an id without a workspace has none")
    }

    func testEachOrchestratorHasALiveFileOfItsOwnNamedAsTheHostNamesIt() {
        let story = Story()
        // As `the_home_master_keeps_its_file_and_a_project_has_one_of_its_own` in src/stream_master/mod.rs.
        for (scope, expected) in [
            (SessionScope.home, "master-live.jsonl"),
            (.project(workspaceID: "w2"), "master-live-w2.jsonl"),
            (.project(workspaceID: "wAb9"), "master-live-wAb9.jsonl"),
            (.project(workspaceID: "../x"), "master-live.jsonl"),
            // A window that waits for its workspace reads a file no host writes, never home's.
            (.pending, "master-live-pending.jsonl"),
        ] {
            story.expect(scope.liveFile, expected, "the live file of \(scope)")
        }
    }

    func testTheRuntimesAnswerToProjectOpenIsRead() throws {
        let story = Story()
        story.given("the result of project.open as the server encodes it")
        let json = #"{"type":"project_opened","project":{"workspace_id":"w3","master_pane_id":"w3:p1","root":"/projects/alpha"},"created":true}"#
        struct Reply: Decodable { var project: OpenProject; var created: Bool }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
        story.expect(reply.project, OpenProject(root: "/projects/alpha", workspaceID: "w3", masterPaneID: "w3:p1"), "the project of the answer")
        story.expect(reply.created, true, "it was started now")
        story.expect(reply.project.scope, .project(workspaceID: "w3"), "its scope is its workspace")
        story.expect(reply.project.name, "alpha", "it is named after its folder")
    }

    func testARefusalOfTheRuntimeIsSaidInPlainWords() {
        let story = Story()
        for (code, expected) in [
            ("not_found", "There is no folder at /projects/alpha."),
            ("not_a_folder", "/projects/alpha is a file. A project is a folder."),
            ("no_master_command", "No orchestrator can be started: master_command in config.toml is empty."),
            ("not_allowed", "Only you or an orchestrator opens a project."),
            ("unknown_method", "This runtime is older than the app and has no projects yet. Restart the runtime to open folders with an orchestrator of their own."),
            ("project_open_failed", "The runtime could not open /projects/alpha: no pty"),
        ] {
            let refusal = ProjectRefusal.of(ApiFailure(code: code, message: "no pty"), path: "/projects/alpha")
            story.expect(refusal.message, expected, "what the person reads for the refusal \(code)")
            story.expect(refusal.message.contains("\u{2014}") || refusal.message.contains("\u{3B}"), false, "no dash and no semicolon in what the person reads for \(code)")
        }
    }
}
