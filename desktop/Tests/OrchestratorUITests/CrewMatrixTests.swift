import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The conversation layout at every window size of the matrix, with every count of
/// agents, every text size and text of every shape. Each case is laid out in the
/// real window's view and judged from where its parts are.
@MainActor
final class CrewMatrixTests: XCTestCase {
    /// The parts of one case, by probe.
    struct Laid {
        var size: CGSize
        var probes: [ProbeFrame]
        func all(_ name: String) -> [CGRect] { probes.filter { $0.name == name }.map(\.frame) }
        func one(_ name: String) -> CGRect? { all(name).first }
    }

    static func rows(_ count: Int, shape: String = "plain") -> [AgentRow] {
        let base = CrewShotsTests.rows()
        return (0..<count).map { index in
            var row = base[index % base.count]
            row.id = "w1:p\(index + 2)"
            row.number = index + 1
            switch shape {
            case "long": row.name = "an-agent-whose-name-goes-on-and-on-\(index)"
                row.task = String(repeating: "A very long task sentence that does not stop. ", count: 8)
                row.progress = AgentProgress(done: 3, total: 112, now: String(repeating: "many words in a row ", count: 20))
            case "wide": row.name = "設計レビュー\(index)"
                row.task = "新しいレイアウトをすべてのサイズで確認する。"
                row.progress = AgentProgress(done: 1, total: 4, now: "サイドバーとチップの両方を確認しています。")
            case "emoji": row.name = "🚀 rocket \(index)"
            default: row.name = "\(row.name)\(index > 3 ? String(index) : "")"
            }
            return row
        }
    }

    func lay(_ size: CGSize, rows: [AgentRow], scale: CGFloat = 1, conversation: Conversation? = nil,
             state: AgentState = .working, open: String? = nil, dark: Bool = false, keep: String? = nil) throws -> Laid {
        Probes.on = true
        Probes.last = []
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "matrix-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: rows, journal: CrewShotsTests.journal, master: PictureTests.master, masterState: state)
        model.feed.show(conversation ?? CrewShotsTests.conversation())
        if let open { model.show(open: [open]) }
        let view = NSHostingView(rootView: MainView(model: model, now: CrewShotsTests.now, scale: scale))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        for _ in 0..<4 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        if let keep, let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try FileManager.default.createDirectory(atPath: "\(directory)/matrix", withIntermediateDirectories: true)
            try Shots.write(image, "\(directory)/matrix/\(keep).png")
        }
        let laid = Laid(size: size, probes: Probes.last)
        window.contentView = nil
        model.pool.closeAll()
        return laid
    }

    /// What is wrong with a case, in words.
    static func faults(_ laid: Laid, rows: Int, empty: Bool = false, page: Bool = false) -> [String] {
        var out: [String] = []
        let window = CGRect(origin: .zero, size: laid.size)
        let narrow = laid.size.width < Crew.narrow
        // Nothing runs out of the window sideways.
        for probe in laid.probes where probe.frame.width > 0 {
            if probe.frame.minX < -0.5 || probe.frame.maxX > window.maxX + 0.5 { out.append("\(probe.name) out of the window at \(probe.frame)") }
        }
        if !page {
            guard let entry = laid.one("entry") else { return out + ["no entry box"] }
            if entry.maxY > window.maxY - 8 || entry.minY < 0 { out.append("entry box not wholly in sight: \(entry)") }
            if entry.width > Crew.column + 0.5 { out.append("entry box wider than the column: \(entry.width)") }
            if entry.width < min(260, laid.size.width - 80) { out.append("entry box too narrow: \(entry.width)") }
        }
        if let column = laid.one("column"), column.width > Crew.column + 0.5 { out.append("column wider than \(Crew.column): \(column.width)") }
        let sidebar = laid.one("sidebar"), chips = laid.one("chips")
        if empty {
            if sidebar != nil || chips != nil { out.append("an empty window shows more than the entry box") }
        } else if rows > 0 && !page {
            if narrow {
                if sidebar != nil { out.append("a sidebar under \(Crew.narrow) pt") }
                if chips == nil { out.append("no chips under \(Crew.narrow) pt") }
            } else {
                if chips != nil { out.append("chips in a wide window") }
                if let sidebar {
                    if sidebar.width < Crew.sidebarLeast - 0.5 || sidebar.width > Crew.sidebarMost + 0.5 { out.append("sidebar \(sidebar.width) wide") }
                    if let entry = laid.one("entry"), entry.maxX > sidebar.minX { out.append("entry box under the sidebar") }
                    for row in laid.all("row") where row.minX < sidebar.minX - 0.5 || row.maxX > sidebar.maxX + 0.5 {
                        out.append("a row outside the sidebar: \(row)")
                    }
                } else {
                    out.append("no sidebar at \(Int(laid.size.width)) pt")
                }
            }
        }
        // A card lies in the column, as wide as the entry box at most.
        if let entry = laid.one("entry"), !page {
            for card in laid.all("question") where card.minX < entry.minX - 0.5 || card.maxX > entry.maxX + 0.5 {
                out.append("question card out of the column: \(card), entry \(entry)")
            }
        }
        return out
    }

    func testEveryWindowSize() throws {
        let cells = BreakerMatrix.cells(least: Crew.least(1))
        XCTAssertGreaterThan(cells.count, 100)
        var faults: [String] = []
        for (cell, name) in cells {
            let size = CGSize(width: cell.width, height: cell.height)
            let laid = try lay(size, rows: Self.rows(4), keep: cell.width % 7 == 0 ? "size-\(cell.width)x\(cell.height)" : nil)
            faults += Self.faults(laid, rows: 4).map { "\(cell.width)x\(cell.height) (\(name)): \($0)" }
        }
        XCTAssertTrue(faults.isEmpty, faults.prefix(30).joined(separator: "\n"))
    }

    func testEveryCountOfAgents() throws {
        var faults: [String] = []
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 820, height: 700), Crew.least(1), CGSize(width: 2560, height: 1440)] {
            for count in BreakerMatrix.agents {
                let laid = try lay(size, rows: Self.rows(count), keep: "agents-\(count)-\(Int(size.width))")
                faults += Self.faults(laid, rows: count).map { "\(Int(size.width))x\(Int(size.height)), \(count) agents: \($0)" }
            }
        }
        XCTAssertTrue(faults.isEmpty, faults.prefix(30).joined(separator: "\n"))
    }

    func testEveryTextSize() throws {
        var faults: [String] = []
        for scale in BreakerMatrix.scales {
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 860, height: 640), CGSize(width: 1024, height: 665)] {
                let least = Crew.least(scale)
                let size = CGSize(width: max(size.width, least.width), height: max(size.height, least.height))
                let laid = try lay(size, rows: Self.rows(7), scale: scale, keep: "scale-\(Int(scale * 100))-\(Int(size.width))")
                faults += Self.faults(laid, rows: 7).map { "\(Int(size.width)) at \(scale): \($0)" }
            }
        }
        XCTAssertTrue(faults.isEmpty, faults.prefix(30).joined(separator: "\n"))
    }

    func testTextOfEveryShape() throws {
        var faults: [String] = []
        var long = Conversation()
        long.take(["type": "user", "uuid": "a", "message": ["content": String(repeating: "a long question with no end ", count: 40)]])
        long.take(["type": "assistant", "uuid": "b", "message": ["id": "b", "content": [["type": "text", "text":
            "```\n" + String(repeating: "x", count: 600) + "\n```\n\n| a | b |\n|---|---|\n| " + String(repeating: "wide ", count: 80) + "| c |\n\n"
            + "https://example.invalid/" + String(repeating: "path/", count: 60)]]]])
        for shape in ["plain", "long", "wide", "emoji"] {
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 820, height: 700), Crew.least(1)] {
                let laid = try lay(size, rows: Self.rows(5, shape: shape), conversation: shape == "long" ? long : CrewShotsTests.conversation(),
                    keep: "shape-\(shape)-\(Int(size.width))")
                faults += Self.faults(laid, rows: 5).map { "\(shape) at \(Int(size.width)): \($0)" }
            }
        }
        XCTAssertTrue(faults.isEmpty, faults.prefix(30).joined(separator: "\n"))
    }

    func testEmptyAndDetailAtEverySize() throws {
        var faults: [String] = []
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 820, height: 700), Crew.least(1), CGSize(width: 3440, height: 1440)] {
            let empty = try lay(size, rows: [], conversation: Conversation(), state: .idle, keep: "empty-\(Int(size.width))")
            faults += Self.faults(empty, rows: 0, empty: true).map { "empty at \(Int(size.width)): \($0)" }
            let detail = try lay(size, rows: Self.rows(4), open: "w1:p3", keep: "detail-\(Int(size.width))")
            faults += Self.faults(detail, rows: 4, page: true).map { "detail at \(Int(size.width)): \($0)" }
            if detail.one("page") == nil { faults.append("detail at \(Int(size.width)): no page") }
            if detail.one("column") != nil { faults.append("detail at \(Int(size.width)): the conversation is still there") }
        }
        XCTAssertTrue(faults.isEmpty, faults.joined(separator: "\n"))
    }

    /// Frames: an event that adds to a long conversation is laid out within a frame's
    /// budget many times over, and never near the 250 ms an event may take.
    func testAnEventIsLaidOutQuickly() throws {
        var said = Conversation()
        for index in 0..<Conversation.most {
            said.take(["type": index % 2 == 0 ? "user" : "assistant", "uuid": "\(index)", "message": ["id": "\(index)", "content": index % 2 == 0
                ? "question \(index)" as Any : [["type": "text", "text": "Answer \(index) with **bold** and `code` and a list:\n\n- one\n- two"]]]])
        }
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let model = AppModel(store: store, pool: TerminalPool(location: location, metal: false), defaults: UserDefaults(suiteName: "frames-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: Self.rows(10), journal: [], master: PictureTests.master, masterState: .working)
        model.feed.show(said)
        let view = NSHostingView(rootView: MainView(model: model, now: CrewShotsTests.now, scale: 1))
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        var times: [Double] = []
        for index in 0..<20 {
            said.take(["type": "assistant", "uuid": "n\(index)", "message": ["id": "n\(index)", "content": [["type": "text", "text": "New \(index)"]]]])
            let begin = CFAbsoluteTimeGetCurrent()
            model.feed.show(said)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            times.append(CFAbsoluteTimeGetCurrent() - begin)
        }
        window.contentView = nil
        let sorted = times.sorted()
        XCTAssertLessThan(sorted[sorted.count / 2], 0.050, "\(sorted)")
        XCTAssertLessThan(sorted.last!, 0.25, "\(sorted)")
    }
}
