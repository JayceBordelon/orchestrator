import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Draws the conversation layout with stand-in content, light and dark, at the
/// sizes of the matrix. `ORCHESTRATOR_RT_UI_SHOTS=dir` keeps the pictures.
@MainActor
final class CrewShotsTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    static func trust() -> Question {
        Question(
            text: ["Do you trust the files in this folder?", "", "~/Personal/orchestrator", "",
                "Claude Code may read, write or run files here."],
            options: ["Yes, I trust this folder", "No, exit"])
    }

    static func rows() -> [AgentRow] {
        var desktop = AgentRow(
            id: "w1:p2", number: 1, name: "desktop", kind: "claude", task: "Fix the bugs on the finish list.",
            state: .working, activity: "Editing SessionStore.swift", since: now.addingTimeInterval(-1260),
            repo: "orchestrator-desktop", branch: "desktop", cwd: "/tmp")
        desktop.model = "Opus 5.5"
        desktop.progress = AgentProgress(
            done: 1, total: 6, now: "From master: fixing the trust prompt answer (B-answer, 93b09f21)",
            assignments: [
                .init(text: "Run the core suite against the new runtime", state: .done),
                .init(text: "Fix the trust prompt answer", state: .current),
                .init(text: "Logs of a test run stay in its own home", state: .open),
                .init(text: "Open the app and read its log", state: .open),
                .init(text: "Hand checks for Jayce", state: .open),
                .init(text: "Report to master", state: .open),
            ])
        var tests = AgentRow(
            id: "w1:p3", number: 2, name: "tests", kind: "claude", task: "Run the UI suite in a clean home.",
            state: .needsYou, since: now.addingTimeInterval(-47), repo: "orchestrator", branch: "redesign", cwd: "/tmp",
            question: trust())
        tests.model = "Sonnet 5.5"
        var breaker = AgentRow(
            id: "w1:p4", number: 3, name: "breaker", kind: "claude", task: "Break the new layout at every size.",
            state: .done, activity: "Cells running, 3 of 112 parts started at /Users/me/.local/state/breaker/cells.log",
            since: now.addingTimeInterval(-3100), repo: "orchestrator-breaker", branch: "breaker", cwd: "/tmp")
        breaker.model = "Opus 5.5"
        breaker.progress = AgentProgress(done: 4, total: 4, now: "Cells running, 3 of 112 parts started")
        var docs = AgentRow(
            id: "w1:p5", number: 4, name: "docs", kind: "claude", task: "Update the config reference.",
            state: .working, activity: "Reading docs/config-reference.json", since: now.addingTimeInterval(-300),
            repo: "orchestrator", branch: "docs", cwd: "/tmp")
        docs.model = "Haiku 5.5"
        return [tests, desktop, docs, breaker]
    }

    static func conversation(working: Bool = true) -> Conversation {
        var said = Conversation()
        func line(_ type: String, _ content: Any, _ seconds: Double, id: String = UUID().uuidString) -> [String: Any] {
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-seconds))
            return ["type": type, "uuid": id, "timestamp": stamp, "message": ["id": id, "content": content]]
        }
        said.take(line("user", "kill finished sessions please", 220))
        said.take(line("assistant", [["type": "tool_use", "name": "Bash", "input": ["command": "orchestrator agent list", "description": "List the agents"]]], 215))
        said.take(line("user", [["type": "tool_result", "tool_use_id": "x"]], 214))
        said.take(line("assistant", [["type": "text", "text": """
            None of the sessions are finished, so I didn't close anything.

            - **desktop** is working through its finish list, 1 of 6 done
            - **breaker** has its cells running, 3 of 112 parts started
            - **tests** waits for you to trust its folder
            """]], 210))
        said.take(line("user", "breaker: all four parts are done, the matrix is clean at every size.", 160), senders: senders)
        said.take(line("user", "good. have desktop look at the trust prompt next, and tell me when the suite is green", 40))
        if working {
            said.take(line("assistant", [["type": "tool_use", "name": "Bash", "input": ["command": "orchestrator agent prompt desktop", "description": "Pass the trust prompt to desktop"]]], 30))
            said.take(line("assistant", [["type": "tool_use", "name": "Read", "input": ["file_path": "/Users/me/Personal/orchestrator/STATE.md"]]], 22))
        }
        return said
    }

    static let senders: Conversation.Senders = {
        let json = """
            [{"seq":1,"at_ms":1,"kind":"prompted","pane_id":"w1:p1","from_pane_id":"w1:p4","text":"breaker: all four parts are done, the matrix is clean at every size."}]
            """
        let journal = try! JSONDecoder().decode([JournalEntry].self, from: Data(json.utf8))
        return Conversation.Senders(journal: journal, master: "w1:p1")
    }()

    static let journal: [JournalEntry] = {
        let json = """
            [{"seq":1,"at_ms":\(UInt64((now.timeIntervalSince1970 - 900) * 1000)),"kind":"prompted","pane_id":"w1:p1","from_pane_id":"w1:p2","text":"desktop: the core suite is green against the new runtime, 412 of 412. Next is the trust prompt answer."},
             {"seq":2,"at_ms":\(UInt64((now.timeIntervalSince1970 - 160) * 1000)),"kind":"prompted","pane_id":"w1:p1","from_pane_id":"w1:p4","text":"breaker: all four parts are done, the matrix is clean at every size."}]
            """
        return try! JSONDecoder().decode([JournalEntry].self, from: Data(json.utf8))
    }()

    func model(rows: [AgentRow], conversation: Conversation, state: AgentState = .working) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = ["w1:p1": PictureTests.masterScreen, "w1:p2": PictureTests.agentScreen]
        let defaults = UserDefaults(suiteName: "crew-\(UUID().uuidString)")!
        let model = AppModel(store: store, pool: pool, defaults: defaults, messages: PictureTests.messages())
        store.show(phase: .live, rows: rows, journal: Self.journal, master: PictureTests.master, masterState: state)
        model.feed.show(conversation)
        return model
    }

    /// The window's content drawn into a picture, as AppKit draws it.
    func render(_ model: AppModel, size: NSSize, dark: Bool) -> NSBitmapImageRep {
        let view = NSHostingView(rootView: MainView(model: model, now: Self.now, scale: 1))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = view.appearance
        window.contentView = view
        for _ in 0..<6 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        window.contentView = nil
        return image
    }

    func shoot(_ name: String, size: NSSize, _ make: () -> AppModel) throws {
        for dark in [false, true] {
            let image = render(make(), size: size, dark: dark)
            XCTAssertEqual(image.pixelsWide, Int(size.width) * Int(image.pixelsWide / Int(size.width)))
            let colors = Set(stride(from: 0, to: image.pixelsHigh, by: 31).flatMap { y in
                stride(from: 0, to: image.pixelsWide, by: 37).map { image.colorAt(x: $0, y: y)?.description ?? "" }
            })
            XCTAssertGreaterThan(colors.count, 1, "\(name) is blank")
            if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try Shots.write(image, "\(directory)/\(name)-\(dark ? "dark" : "light").png")
            }
        }
    }

    func testBusy() throws {
        try shoot("1-busy", size: NSSize(width: 1440, height: 900)) { model(rows: Self.rows(), conversation: Self.conversation()) }
    }

    func testEmpty() throws {
        try shoot("2-empty", size: NSSize(width: 1440, height: 900)) { model(rows: [], conversation: Conversation(), state: .idle) }
    }

    func testNarrow() throws {
        try shoot("3-narrow", size: NSSize(width: 820, height: 760)) { model(rows: Self.rows(), conversation: Self.conversation()) }
    }

    func testDetail() throws {
        try shoot("4-detail", size: NSSize(width: 1440, height: 900)) {
            let model = model(rows: Self.rows(), conversation: Self.conversation())
            model.show(open: ["w1:p2"])
            return model
        }
    }

    /// The reply while it is written: the live block under what was said, with the
    /// working line below it.
    func testLiveReply() throws {
        try shoot("5-live", size: NSSize(width: 1440, height: 900)) {
            let model = model(rows: Self.rows(), conversation: Self.conversation())
            model.feed.live.show([LiveReply.Block(id: "msg_live 1", text: Self.liveText)])
            return model
        }
    }

    static let liveText = """
        I passed the trust prompt to **desktop**. While it works on that:

        - the core suite is green, 412 of 412
        - breaker's matrix is clean at every size

        I will tell you when the UI suite
        """
}
