import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// One test for each finding that was still open, by its number in BUGS.md.
@MainActor
final class OpenFindingsTests: XCTestCase {

    /// 114. A question is told once for each time an agent began to ask.
    func testAQuestionIsToldOnce() throws {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        var told: [String] = []
        store.onNewQuestion = { told.append("\($0.paneID) \($0.seq)") }
        func snapshot(_ agents: [(String, String, UInt64)]) throws -> SessionSnapshot {
            let object: [String: Any] = [
                "version": "1", "protocol": 22, "workspaces": [["workspace_id": "w1"]], "tabs": [["tab_id": "w1:t1", "workspace_id": "w1"]],
                "panes": [["pane_id": "w1:p1", "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "idle", "revision": 1]],
                "agents": agents.map { ["pane_id": $0.0, "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": $0.1, "state_change_seq": $0.2, "revision": 1, "launch_pending": false] as [String: Any] },
            ]
            return try JSONDecoder().decode(SessionSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        }
        for _ in 0..<5 { store.announce(try snapshot([("w1:p2", "blocked", 7)])) }
        XCTAssertEqual(told, ["w1:p2 7"], "once, however often it is looked")
        store.announce(try snapshot([("w1:p2", "working", 8)]))
        XCTAssertEqual(told.count, 1)
        for _ in 0..<3 { store.announce(try snapshot([("w1:p2", "blocked", 9), ("w1:p3", "blocked", 2)])) }
        XCTAssertEqual(told, ["w1:p2 7", "w1:p2 9", "w1:p3 2"])
        // The orchestrator's own question is not told, it is there.
        store.announce(try snapshot([("w1:p1", "blocked", 3), ("w1:p2", "blocked", 9), ("w1:p3", "blocked", 2)]))
        XCTAssertEqual(told.count, 3)
    }

    /// 120. An agent that is gone in the middle of work failed, whatever was noted after
    /// that, and one whose work was finished did not.
    func testADiedAgentFailedWhateverCameAfter() throws {
        func entry(_ kind: String) throws -> JournalEntry {
            try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: ["seq": 1, "at_ms": 1, "kind": kind, "pane_id": "w1:p2"] as [String: Any]))
        }
        // All there are, and one of a newer runtime.
        let all = JournalEntry.Kind.allCases.map(\.rawValue) + ["of_a_newer_runtime"]
        let says = ["working", "asked", "finished"]
        XCTAssertGreaterThan(all.count, 14)
        func state(_ kinds: [String]) throws -> RowState { RowBuilder.state(agent: nil, steps: try kinds.map(entry)) }
        for after in all {
            XCTAssertEqual(try state(["spawned", "prompted", "working", after]), after == "finished" ? .done : .failed, "working, then \(after)")
            XCTAssertEqual(try state(["working", "asked", after]), after == "finished" ? .done : .failed, "asked, then \(after)")
            XCTAssertEqual(try state(["working", "finished", after]), ["working", "asked"].contains(after) ? .failed : after == "prompted" ? .ended : .done, "finished, then \(after)")
            if !says.contains(after) { XCTAssertEqual(try state(["spawned", after]), after == "prompted" ? .ended : .done, "it never worked, \(after)") }
            // Two of them, as when it is read and told again.
            for second in all where !says.contains(after) && !says.contains(second) { XCTAssertEqual(try state(["working", after, second]), .failed, "working, \(after), \(second)") }
        }
        // One that is there and rests is done when it finished, also after it was read.
        func rests(_ kinds: [String]) throws -> RowState {
            let object: [String: Any] = ["pane_id": "w1:p2", "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "idle", "state_change_seq": 1, "revision": 1, "launch_pending": false]
            return RowBuilder.state(agent: try JSONDecoder().decode(AgentInfo.self, from: JSONSerialization.data(withJSONObject: object)), steps: try kinds.map(entry))
        }
        for after in all {
            let begins = ["working", "asked", "prompted", "answered", "spawned"].contains(after)
            XCTAssertEqual(try rests(["working", "finished", after]), begins ? .idle : .done, "rests, \(after)")
            XCTAssertEqual(try rests(["working", after]), after == "finished" ? .done : .idle, "rests, working, \(after)")
        }
    }

}

/// A model with no runtime.
@MainActor
enum BreakerRigless {
    static func model() throws -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        return AppModel(
            store: SessionStore(location: location, launcher: ServerLauncher(binary: nil)), pool: TerminalPool(location: location, metal: false),
            defaults: UserDefaults(suiteName: "breaker")!, messages: PictureTests.messages())
    }
}
