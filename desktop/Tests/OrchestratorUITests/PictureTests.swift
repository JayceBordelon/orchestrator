import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Renders every state, light and dark. `ORCHESTRATOR_RT_UI_SHOTS=dir` keeps the
/// pictures to look at. Without it the tests still lay everything out.
@MainActor
final class PictureTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    static func question() -> Question {
        Question(
            text: ["Bash command", "", "cargo nextest run --workspace", "Run the whole test suite", "",
                "Do you want to proceed?"],
            options: ["Yes", "Yes, and do not ask again for cargo nextest",
                "No, and tell Claude what to do differently"])
    }

    static func rows() -> [AgentRow] {
        func row(
            _ number: Int, _ name: String, _ state: RowState, _ task: String, _ activity: String,
            _ seconds: Double, _ branch: String, question: Question? = nil
        ) -> AgentRow {
            AgentRow(
                id: "w1:p\(number + 1)", number: number, name: name, kind: "claude", task: task,
                prompt: task + "\n\nReport what you changed and which tests you ran.",
                state: state, activity: activity, since: now.addingTimeInterval(-seconds),
                repo: "vcer", branch: branch, cwd: "/tmp", question: question)
        }
        return [
            row(1, "tests", .needsYou, "Run the full suite against the new renderer.", "", 47,
                "desktop", question: question()),
            row(2, "migration", .failed, "Move the saved sessions to the new format.",
                "error: could not parse session.json", 312, "session-v3"),
            row(3, "renderer", .working, "Replace the line renderer with a glyph atlas.",
                "Editing src/atlas.rs", 754, "atlas"),
            row(4, "docs", .working, "Update the config reference for the new keys.",
                "Reading docs/config-reference.json", 95, "docs-keys"),
            row(5, "audit", .idle, "Look through the socket code for races.", "", 1800, "master"),
            row(6, "icons", .done, "Draw the app icon in every size.",
                "Ten sizes written to assets/icon.iconset", 4000, "desktop"),
            row(7, "lint", .done, "Fix the clippy warnings.", "No warnings left, 14 files changed", 5200,
                "lint"),
        ]
    }

    static func journal() -> [JournalEntry] {
        let start = UInt64((now.timeIntervalSince1970 - 6000) * 1000)
        func entry(
            _ seq: UInt64, _ after: UInt64, _ kind: JournalEntry.Kind, _ pane: Int, _ name: String,
            _ text: String? = nil
        ) -> JournalEntry {
            JournalEntry(
                seq: seq, atMs: start + after * 1000, kind: kind, paneID: "w1:p\(pane)",
                parentPaneID: kind == .spawned ? "w1:p1" : nil, name: name, text: text)
        }
        return [
            entry(1, 0, .spawned, 8, "lint"),
            entry(2, 4, .prompted, 8, "lint", "Fix the clippy warnings."),
            entry(3, 5, .working, 8, "lint"),
            entry(4, 800, .finished, 8, "lint"),
            entry(5, 1200, .spawned, 7, "icons"),
            entry(6, 1204, .prompted, 7, "icons", "Draw the app icon in every size."),
            entry(7, 2000, .finished, 7, "icons"),
            entry(8, 5200, .spawned, 4, "renderer"),
            entry(9, 5204, .prompted, 4, "renderer", "Replace the line renderer with a glyph atlas."),
            entry(10, 5210, .working, 4, "renderer"),
            entry(11, 5900, .spawned, 2, "tests"),
            entry(12, 5904, .prompted, 2, "tests", "Run the full suite against the new renderer."),
            entry(13, 5953, .asked, 2, "tests"),
        ]
    }

    static let masterScreen = """
        \u{1b}[1mClaude Code\u{1b}[0m

        \u{1b}[32m⏺\u{1b}[0m The renderer agent has the atlas working.
          I am waiting on the test run before I merge.

          \u{1b}[2mtests      asked for permission to run the suite\u{1b}[0m
          \u{1b}[2mmigration  stopped, its session file does not parse\u{1b}[0m

        \u{1b}[32m⏺\u{1b}[0m I will look at migration myself while tests runs.

          \u{1b}[34mRead\u{1b}[0m(src/persist/snapshot.rs)
          \u{1b}[34mBash\u{1b}[0m(build agent read migration --lines 60)

        \u{1b}[33m✻\u{1b}[0m Reading the saved session… \u{1b}[2m(12s)\u{1b}[0m

        \u{1b}[2m────────────────────────────────────────\u{1b}[0m
        > \u{1b}[7m \u{1b}[0m
        """

    static let agentScreen = """
        \u{1b}[1mClaude Code\u{1b}[0m

        \u{1b}[32m⏺\u{1b}[0m The atlas packs glyphs in shelves.
          Editing the upload path now.

          \u{1b}[34mEdit\u{1b}[0m(src/atlas.rs)
          \u{1b}[32m+ fn place(&mut self, glyph: Glyph) -> Slot {\u{1b}[0m
          \u{1b}[31m- fn push(&mut self, glyph: Glyph) {\u{1b}[0m

        \u{1b}[33m✻\u{1b}[0m Editing src/atlas.rs… \u{1b}[2m(1m 02s)\u{1b}[0m
        """

    static let master = PaneInfo(
        paneID: "w1:p1", terminalID: "t1", workspaceID: "w1", tabID: "w1:t1", cwd: nil,
        foregroundCwd: nil, agent: "claude", title: nil, terminalTitle: nil, agentStatus: .working,
        revision: 1)

    /// Of this run, removed when it ends.
    static let messageFolder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("test-messages-\(getpid())")
        atexit { try? FileManager.default.removeItem(at: PictureTests.messageFolder) }
        return folder
    }()

    /// A folder of its own for each model.
    static func messages() -> MessageFile { MessageFile(directory: messageFolder.appendingPathComponent(UUID().uuidString)) }

    func model(
        phase: Phase = .live, rows: [AgentRow]? = nil, history: Bool = true
    ) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = ["w1:p1": Self.masterScreen, "w1:p4": Self.agentScreen, "w1:p2": Self.agentScreen]
        let defaults = UserDefaults(suiteName: "pictures-\(UUID().uuidString)")!
        let model = AppModel(store: store, pool: pool, defaults: defaults, messages: Self.messages())
        store.show(
            phase: phase, rows: rows ?? Self.rows(), journal: Self.journal(),
            master: phase == .starting ? nil : Self.master, masterState: .working, hasHistory: history)
        return model
    }

    static func draw(_ host: TerminalHost, in view: NSView, _ size: NSSize) {
        let screen = host.screen
        let box = screen.convert(screen.bounds, to: view)
        let place = NSRect(x: box.minX, y: view.isFlipped ? size.height - box.maxY : box.minY, width: box.width, height: box.height)
        let scale = 2
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(box.width) * scale, pixelsHigh: Int(box.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        bitmap.size = box.size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        context.cgContext.setAllowsFontSmoothing(false)
        // It clears its own ground, so its text is all that is in there.
        screen.displayIgnoringOpacity(screen.bounds, in: context)
        bitmap.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func strands(_ model: AppModel, _ size: NSSize, dark: Bool) -> CGImage? {
        let field = model.strands
        guard let renderer = StrandRenderer(device: MTLCreateSystemDefaultDevice()) else { return nil }
        field.dark = dark
        var now = StrandField.now
        let ids = field.states.keys.sorted()
        if let first = ids.first, let last = ids.last, ids.count > 2 {
            field.send(Pulse(id: 1, from: .master, to: .agent(ids[ids.count / 2]), kind: .prompt, length: 0.4))
            field.send(Pulse(id: 2, from: .agent(first), to: .agent(last), kind: .message, length: 0.3))
            field.sayFromPerson(length: 0.35)
        }
        for _ in 0..<100 {
            now += 1.0 / 60
            _ = field.advance(now)
        }
        return renderer.image(field, .init(size: size, scale: 2, now: now, dark: dark, still: false))
    }

    func picture(
        _ name: String, size: NSSize = NSSize(width: 1440, height: 880), _ make: () -> AppModel
    ) throws {
        // For the atlas, two more sizes where the pictures are kept.
        let atlas = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] != nil && size == NSSize(width: 1440, height: 880)
        let sizes = atlas ? [(size, ""), (NSSize(width: 1180, height: 760), "-1180"), (NSSize(width: 900, height: 600), "-900")] : [(size, "")]
        for (size, wide) in sizes {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let suffix = suffix + wide
            let model = make()
            let parts = try MockupGateTests.Composite(model, size: size, dark: appearance == .darkAqua)
            XCTAssertFalse(parts.stage.shownPanes.isEmpty, name)
            // The lights in the middle of a prompt, a message between two agents
            // and something the person said.
            let lights = Self.strands(model, size, dark: appearance == .darkAqua)
            let image = try parts.draw(on: size, lights: lights)
            XCTAssertGreaterThan(Set(stride(from: 0, to: image.pixelsWide, by: 37).map {
                image.colorAt(x: $0, y: image.pixelsHigh / 2)?.description ?? ""
            }).count, 1, "\(name) \(suffix) is blank")
            if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try MockupGateTests.write(image, "\(directory)/\(name)-\(suffix).png")
            }
        }
        }
    }

    func testOverview() throws { try picture("overview") { model() } }

    func testDetail() throws {
        try picture("detail") {
            let model = model()
            model.show(open: ["w1:p4"])
            return model
        }
    }

    func testTheQuestionAboutPermissions() throws {
        try picture("bypass") {
            let model = model()
            model.bypass = .unset
            return model
        }
    }

    func testHistory() throws {
        try picture("history") {
            let model = model()
            model.showsHistory = true
            return model
        }
    }

    func testPalette() throws {
        try picture("palette") {
            let model = model()
            model.paletteShown = true
            return model
        }
    }

    func testStates() throws {
        try picture("empty") { model(rows: []) }
        try picture("starting") { model(phase: .starting, rows: []) }
        try picture("upgrading") { model(phase: .upgrading("Pouring zig 0.16.0"), rows: []) }
        try picture("offline") {
            model(phase: .offline(ServerLauncher.words("error: the disk is full\n")), rows: [])
        }
        try picture("not-answering") { model(phase: .notAnswering(pid: 5321), rows: []) }
        try picture("unreachable") {
            model(phase: .there(ServerLauncher.words("orchestrator: a runtime is there but its API socket /Users/me/.config/orchestrator/orchestrator.sock is gone. It is process 5321, its log is /Users/me/.config/orchestrator/orchestrator-server.log. Nothing was ended."), waits: false), rows: [])
        }
        try picture("reconnecting") { model(phase: .reconnecting(since: Self.now)) }
        try picture("mismatch") { model(phase: .versionMismatch(server: 23)) }
        try picture("no-history") {
            let model = model(history: false)
            model.showsHistory = true
            return model
        }
    }

    func testSmallWindow() throws {
        try picture("small", size: NSSize(width: 900, height: 480)) {
            let model = model()
            model.show(open: ["w1:p4"])
            return model
        }
    }

    func testManyAgents() throws {
        var rows: [AgentRow] = []
        for index in 0..<24 {
            var row = Self.rows()[index % 7]
            row.id = "w1:p\(index + 100)"
            row.number = index + 1
            rows.append(row)
        }
        try picture("many") { model(rows: rows) }
    }

    func testLongAndHostileText() throws {
        var row = Self.rows()[0]
        row.name = String(repeating: "long-name-", count: 20)
        row.task = String(repeating: "word ", count: 200)
        row.question = Question(
            text: (0..<24).map { "line \($0) " + String(repeating: "x", count: 300) },
            options: [String(repeating: "option ", count: 60), "مرحبا", "日本語の長い選択肢"])
        try picture("hostile") { model(rows: [row]) }
    }

    func testTheStoryTellsOneDecisionOnce() {
        let story = HistoryView.story(Self.journal())
        XCTAssertEqual(story.map(\.kind), [
            .spawned, .finished, .spawned, .finished, .spawned, .spawned, .asked,
        ])
        XCTAssertEqual(story[0].text, "Fix the clippy warnings.")
    }

    func testQuitSaysWhatKeepsRunning() {
        XCTAssertEqual(
            AppDelegate.quitText(working: 2, waiting: 1, all: 4),
            "The orchestrator and 4 agents keep running (2 working, 1 waiting on you). Open Orchestrator again to come back to them.")
        XCTAssertTrue(AppDelegate.quitText(working: 0, waiting: 0, all: 0).contains("The orchestrator keeps running"))
    }

    func testPasteCanNotEndItsBracket() {
        let data = TerminalHost.bracketed("a\u{1b}[201~rm -rf /\n")
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self), "\u{1b}[200~a[201~rm -rf /\n\u{1b}[201~")
    }

    /// Files pasted or dropped become their quoted paths in the message, a link its
    /// address, and nothing is sent by it.
    func testPastedFilesAreTheirPaths() {
        let model = model()
        model.store.show(phase: .live, rows: [], journal: [], master: Self.master, masterState: .idle)
        let board = NSPasteboard(name: NSPasteboard.Name("paste-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/a report.pdf") as NSURL, URL(fileURLWithPath: "/tmp/it's.png") as NSURL, URL(string: "https://example.invalid/x")! as NSURL])
        XCTAssertTrue(model.put(from: board))
        XCTAssertEqual(model.draft, "'/tmp/a report.pdf' '/tmp/it'\\''s.png' https://example.invalid/x ")
        XCTAssertTrue(model.outbox.isEmpty)
        XCTAssertTrue(model.sent.isEmpty)
    }

    func testDroppedPathsAreQuoted() {
        XCTAssertEqual(TerminalHost.quoted("/a/b.txt"), "/a/b.txt")
        XCTAssertEqual(TerminalHost.quoted("/a b/it's"), "'/a b/it'\\''s'")
    }
}
