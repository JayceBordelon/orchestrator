import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Lays out every view in a matrix of sizes, text sizes and hostile content.
/// Fails on anything off its panel, overlapping, or shortened with no tooltip.
@MainActor
final class LayoutTests: XCTestCase {
    static let widths: [CGFloat] = [900, 1100, 1440, 1728, 2560]
    static let heights: [CGFloat] = [600, 900, 1440]
    static let scales: [CGFloat] = [0.85, 1, 1.3, 1.6]

    /// Names, sentences and places from nothing to 400 characters.
    static let samples: [(name: String, text: String, place: String)] = [
        ("a", "x", "r"),
        ("", "", ""),
        ("tests", "Run the full suite against the new renderer.", "vcer"),
        (String(repeating: "n", count: 32), String(repeating: "word ", count: 80),
            String(repeating: "deep/", count: 60)),
        (String(repeating: "W", count: 400), String(repeating: "W", count: 400),
            String(repeating: "W", count: 400)),
        ("日本語の名前", String(repeating: "長い文章です。", count: 50), "リポジトリ"),
        ("👩‍👩‍👧‍👦🚀", String(repeating: "👩‍👩‍👧‍👦 ", count: 60), "🏴‍☠️"),
        ("مراجع", String(repeating: "نص طويل جدا ", count: 30), "مستودع"),
        ("e\u{301}\u{302}\u{303}", "Zalgo e\u{301}\u{302}\u{303}\u{304}\u{306} text", "x"),
    ]

    static func rows(_ sample: (name: String, text: String, place: String)) -> [AgentRow] {
        // Ten. One that ended looks as one that is idle, with a shorter word.
        RowState.allCases.filter { $0 != .ended }.enumerated().flatMap { index, state in
            [0, 1].map { copy in
                AgentRow(
                    id: "w1:p\(index * 2 + copy + 2)", number: index * 2 + copy + 1, name: sample.name,
                    task: sample.text, prompt: sample.text, state: state, activity: sample.text,
                    since: PictureTests.now.addingTimeInterval(-86_400 * 400), repo: sample.place,
                    branch: sample.place,
                    question: state == .needsYou
                        ? Question(text: [sample.text, sample.text], options: [sample.text, sample.name, "No"])
                        : nil)
            }
        }
    }

    func model(_ sample: (name: String, text: String, place: String)) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let model = AppModel(
            store: store, pool: pool, defaults: UserDefaults(suiteName: "layout-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(
            phase: .live, rows: Self.rows(sample), journal: Self.journal(sample),
            master: PictureTests.master, masterState: .working)
        return model
    }

    static func journal(_ sample: (name: String, text: String, place: String)) -> [JournalEntry] {
        [JournalEntry.Kind.spawned, .prompted, .asked, .finished, .closed].enumerated().map {
            JournalEntry(
                seq: UInt64($0 + 1), atMs: UInt64($0), kind: $1, paneID: "w1:p4", name: sample.name,
                text: sample.text)
        }
    }

    /// The window laid out, with the probes of every host in it.
    func laidOut(
        _ model: AppModel, width: CGFloat, height: CGFloat, scale: CGFloat, _ look: (StageView) -> Void
    ) {
        autoreleasepool {
            Probes.hosts = [:]
            let view = NSHostingView(rootView: MainView(model: model, now: PictureTests.now, scale: scale))
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            for _ in 0..<3 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
            guard let stage = Self.find(in: view) else { return XCTFail("no stage") }
            stage.layoutSubtreeIfNeeded()
            look(stage)
        }
    }

    static func find(in view: NSView) -> StageView? {
        if let stage = view as? StageView { return stage }
        return view.subviews.lazy.compactMap(find).first
    }

    func check(
        _ stage: StageView, _ size: CGSize, agents: Int, _ context: String, line: UInt = #line
    ) {
        let found = stage.frames
        let window = CGRect(origin: .zero, size: size)
        for (name, frame) in [("row", found.row), ("pane", found.pane), ("bar", found.bar)] {
            XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(name) \(frame) in \(context)", line: line)
        }
        XCTAssertLessThanOrEqual(found.row.maxY, found.pane.minY + 0.5, context, line: line)
        XCTAssertLessThanOrEqual(found.pane.maxY, found.bar.minY + 0.5, context, line: line)
        XCTAssertGreaterThan(found.pane.height, 40, context, line: line)
        // The program stands in its pane, whole.
        XCTAssertEqual(found.program, found.pane, context, line: line)
        XCTAssertEqual(found.cards.count, agents, context, line: line)
        let cards = found.cards.values.sorted { $0.minX < $1.minX }
        for (one, next) in zip(cards, cards.dropFirst()) {
            XCTAssertLessThanOrEqual(one.maxX, next.minX + 0.01, "cards overlap in \(context)", line: line)
        }
        // What fits is in the row, and only what does not fit scrolls.
        let needed = cards.reduce(0) { $0 + $1.width } + Stage.cardGap(cards.count) * CGFloat(max(cards.count - 1, 0))
        if needed <= found.row.width + 0.5 {
            for card in cards {
                XCTAssertTrue(
                    card.minX >= found.row.minX - 0.5 && card.maxX <= found.row.maxX + 0.5,
                    "\(card) leaves the row in \(context)", line: line)
            }
        }
        checkTexts(found, context, rowShows: stage.settings.layout?.row != .strip, line: line)
    }

    /// Nothing leaves its host sideways, and no word of state is under a text.
    private func checkTexts(
        _ found: (row: CGRect, pane: CGRect, program: CGRect, bar: CGRect, cards: [String: CGRect]), _ context: String,
        rowShows: Bool = true, line: UInt
    ) {
        // In the strip no card is drawn.
        for (host, probes) in Probes.hosts where rowShows || found.cards[host] == nil {
            let width = found.cards[host]?.width ?? found.pane.width
            for probe in probes where probe.name != "panel" {
                XCTAssertTrue(
                    probe.frame.minX >= -0.5 && probe.frame.maxX <= width + 0.5,
                    "\(probe.name) \(probe.frame) leaves \(host), \(width) wide, in \(context)", line: line)
            }
            let texts = probes.filter { $0.name == "text" }
            for fixed in probes where fixed.name == "state" || fixed.name == "time" {
                for text in texts {
                    XCTAssertFalse(
                        fixed.frame.insetBy(dx: 1, dy: 1).intersects(text.frame.insetBy(dx: 1, dy: 1)),
                        "\(fixed.name) \(fixed.frame) under \(text.frame) of \(host) in \(context)", line: line)
                }
            }
        }
    }

    override func setUp() { Probes.on = true }
    override func tearDown() { Probes.on = false }

    // In parts, so several can run at once. Together they are every one.
    func testEveryViewFits1() { everyViewFits(0) }
    func testEveryViewFits2() { everyViewFits(1) }
    func testEveryViewFits3() { everyViewFits(2) }
    func testEveryViewFits4() { everyViewFits(3) }
    func testEveryViewFits5() { everyViewFits(4) }
    func testEveryViewFits6() { everyViewFits(5) }

    private func everyViewFits(_ part: Int) {
        var number = 0
        for (index, sample) in Self.samples.enumerated() {
            for width in Self.widths {
                for scale in Self.scales {
                    for height in index == 1 ? Self.heights : [Self.heights[0]] {
                        number += 1
                        guard number % 6 == part else { continue }
                        let model = model(sample)
                        let size = CGSize(width: width, height: height)
                        let context = "sample \(index), \(Int(width)) by \(Int(height)), text \(scale)"
                        laidOut(model, width: width, height: height, scale: scale) {
                            check($0, size, agents: 10, "overview, " + context)
                        }
                        model.show(open: ["w1:p6"])
                        laidOut(model, width: width, height: height, scale: scale) {
                            check($0, size, agents: 10, "detail, " + context)
                        }
                        model.showsHistory = true
                        laidOut(model, width: width, height: height, scale: scale) {
                            check($0, size, agents: 10, "history, " + context)
                        }
                    }
                }
            }
        }
    }

    func testEveryNumberOfAgentsFits() {
        for count in [0, 1, 2, 3, 5, 8, 10, 11, 24, 40] {
            for width in Self.widths {
                let rows = (0..<count).map { index in
                    AgentRow(
                        id: "w1:p\(index + 2)", number: index + 1, name: "agent-\(index)", task: "Look at it.", prompt: "",
                        state: RowState.allCases[index % 5], activity: "Reading", since: PictureTests.now, repo: "r",
                        branch: "b")
                }
                let model = model(Self.samples[1])
                model.store.show(
                    phase: .live, rows: rows, journal: [], master: PictureTests.master, masterState: .working)
                laidOut(model, width: width, height: 900, scale: 1) { stage in
                    check(stage, CGSize(width: width, height: 900), agents: count, "\(count) agents, \(width)")
                    let hidden = stage.counts.left + stage.counts.right
                    if count >= 24, width <= 1440 { XCTAssertGreaterThan(hidden, 0, "\(count) at \(width)") }
                    if count <= 8 { XCTAssertEqual(hidden, 0, "\(count) at \(width)") }
                    if count == 0 { XCTAssertEqual(stage.frames.pane.minY, 49, "the room is the orchestrator's") }
                }
            }
        }
    }

    /// The program in the pane is resized once, when the row stands.
    func testTheProgramIsResizedOnceWhenTheRowOpens() {
        let model = model(Self.samples[1])
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let stage = StageView(model: model, settings: StageSettings(scale: 1, now: PictureTests.now))
        stage.isShown = { true }
        stage.frame = window.contentLayoutRect
        // In another view, as in the app, where its layer is flipped as it is.
        let around = NSView(frame: stage.frame)
        around.wantsLayer = true
        around.addSubview(stage)
        window.contentView = around
        around.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(stage.layer?.isGeometryFlipped, true, "as in the app")
        let before = stage.frames.program.size
        model.store.show(
            phase: .live, rows: Self.rows(Self.samples[2]), journal: [], master: PictureTests.master, masterState: .idle)
        var sizes: Set<String> = []
        var steps = 0
        while stage.step(1.0 / 120), steps < 1200 {
            steps += 1
            sizes.insert("\(Int(stage.frames.program.width.rounded())) by \(Int(stage.frames.program.height.rounded()))")
            let found = stage.frames
            XCTAssertEqual(found.program.minY, found.pane.minY, accuracy: 0.01, "what is at its top stays in sight")
            // Its layer is where it is said to be, also on the way.
            XCTAssertEqual(stage.layers.program.minY, found.program.minY, accuracy: 0.6)
            XCTAssertEqual(stage.layers.shown.minY, found.pane.minY, accuracy: 0.6)
            XCTAssertEqual(stage.layers.shown.height, found.pane.height, accuracy: 0.6)
            // What the strands end at is where the cards are.
            for (id, card) in found.cards {
                XCTAssertEqual(model.strands.ends[id]!.midX, card.midX, accuracy: 0.001)
                XCTAssertEqual(model.strands.ends[id]!.maxY, card.maxY, accuracy: 0.001)
            }
        }
        XCTAssertGreaterThan(steps, 30, "it moves")
        XCTAssertLessThan(stage.frames.program.height, before.height)
        XCTAssertLessThanOrEqual(sizes.count, 2, "\(sizes)")
        window.contentView = nil
    }

    /// Text gets the wider card when the card is there, and the narrower at once.
    func testTextFollowsTheWidthOfItsCard() {
        let model = model(Self.samples[1])
        let all = Self.rows(Self.samples[1])
        func show(_ count: Int) {
            model.store.show(
                phase: .live, rows: Array(all.prefix(count)), journal: [], master: PictureTests.master, masterState: .idle)
        }
        show(10)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let stage = StageView(model: model, settings: StageSettings(scale: 1, now: PictureTests.now))
        stage.isShown = { true }
        stage.frame = window.contentLayoutRect
        window.contentView = stage
        stage.layoutSubtreeIfNeeded()
        let narrow = stage.textIsLaidOutFor
        XCTAssertEqual(narrow, (1402 - 72) / 10, accuracy: 0.5)
        show(3)
        var steps = 0
        while stage.step(1.0 / 120), steps < 2000 {
            steps += 1
            for card in stage.frames.cards.values where card.width > 20 {
                XCTAssertLessThanOrEqual(stage.textIsLaidOutFor, narrow + 0.5 + (stage.frames.cards.count == 3 ? 400 : 0))
            }
        }
        XCTAssertEqual(stage.textIsLaidOutFor, 330, accuracy: 0.5, "it has the room in the end")
        show(10)
        XCTAssertEqual(stage.textIsLaidOutFor, narrow, accuracy: 0.5, "at once")
        window.contentView = nil
    }

    func testPhasesAndProblemsFit() {
        for phase in [
            Phase.starting, .notAnswering(pid: 99_999), .there(String(repeating: "its words ", count: 60), waits: true), .offline(String(repeating: "reason ", count: 60)), .versionMismatch(server: 99),
            .upgrading(String(repeating: "Pouring something long ", count: 8)), .reconnecting(since: PictureTests.now),
        ] {
            for width in Self.widths {
                for scale in Self.scales {
                    let model = model(Self.samples[3])
                    model.store.show(
                        phase: phase, rows: [], journal: [], master: PictureTests.master, masterState: .unknown,
                        problem: String(repeating: "problem ", count: 40))
                    laidOut(model, width: width, height: 600, scale: scale) {
                        check($0, CGSize(width: width, height: 600), agents: 0, "\(phase) \(width) \(scale)")
                    }
                }
            }
        }
    }

    /// A window that is gone leaves nothing behind.
    func testAClosedViewTreeIsReleased() {
        weak var kept: NSView?
        weak var keptModel: AppModel?
        autoreleasepool {
            let model = model(Self.samples[1])
            let view = NSHostingView(rootView: MainView(model: model, now: PictureTests.now))
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            model.pool.closeAll()
            kept = view
            keptModel = model
        }
        // Held heights wait a few seconds before they shrink.
        let end = Date().addingTimeInterval(8)
        while (kept != nil || keptModel != nil), Date() < end {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        XCTAssertNil(kept)
        XCTAssertNil(keptModel)
    }

    /// No view of ours may cut text. A growing input is the one use of a
    /// line count, and it scrolls.
    func testNothingCutsText() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OrchestratorUI")
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                for cut in [".lineLimit(", ".truncationMode(", ".minimumScaleFactor(", "lineBreakMode"] {
                    XCTAssertFalse(line.contains(cut), "\(file.lastPathComponent): \(line)")
                }
            }
        }
    }

    /// Text gets the height it needs at the width it has.
    func testWrappedTextHasItsFullHeight() {
        for sample in Self.samples where !sample.text.isEmpty {
            for width in [120, 240, 400] as [CGFloat] {
                let view = NSHostingView(rootView: Fit(sample.text).frame(width: width))
                let drawn = view.fittingSize
                let storage = NSTextStorage(
                    string: Fit.breakable(sample.text),
                    attributes: [.font: NSFont.systemFont(ofSize: 12.5)])
                let manager = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                manager.addTextContainer(container)
                storage.addLayoutManager(manager)
                manager.ensureLayout(for: container)
                let needed = manager.usedRect(for: container).height
                XCTAssertGreaterThan(drawn.height, needed * 0.85, "\(sample.name.prefix(8)) at \(width)")
            }
        }
    }

    // MARK: Contrast

    private func luminance(_ c: (Double, Double, Double)) -> Double {
        func part(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(c.0) + 0.7152 * part(c.1) + 0.0722 * part(c.2)
    }

    private func rgb(_ color: NSColor, _ appearance: NSAppearance) -> (Double, Double, Double) {
        var found = (0.0, 0.0, 0.0)
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            found = (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        }
        return found
    }

    /// The app owns what is behind its text, so every ground there can be is
    /// drawn and the worst of it counts.
    func testTextKeepsItsContrastOnEveryPane() throws {
        guard let renderer = WorldRenderer(device: MTLCreateSystemDefaultDevice()) else { throw XCTSkip("no GPU") }
        let size = CGSize(width: 1368, height: 810)
        // Where each can stand: cards in the row, at its tallest, the bar at the foot.
        let row = CGRect(x: 19, y: 83, width: 1330, height: 240), field = CGRect(x: 19, y: 738, width: 1330, height: 53)
        let over = CGRect(x: 19, y: 690, width: 1330, height: 45)
        for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
            let appearance = NSAppearance(named: name)!
            func card(_ ask: Double, _ failed: Double, _ done: Double, _ selected: Double) -> PaneLook {
                Theme.Glass.card(dark: dark, solid: false, ask: ask, failed: failed, done: done, selected: selected)
            }
            let states = RowState.allCases.map { ($0.word, Theme.nsColor($0)) }
            let words = [("text", Theme.textNS), ("muted", Theme.mutedNS)]
            let looks: [(String, PaneLook, [(String, NSColor)], Double)] = [
                ("card", card(0, 0, 0, 0), words + states, 1), ("selected", card(0, 0, 0, 1), words + states, 1),
                ("ask", card(1, 0, 0, 0), words + [("needs", Theme.warmNS)], 1),
                ("failed", card(0, 1, 0, 0), words + [("failed", Theme.badNS)], 1),
                ("done", card(0, 0, 1, 0), words + [("done", Theme.okNS)], Theme.doneInk(dark)),
                ("bar", Theme.Glass.bar(dark: dark, solid: false, focus: 1, waits: 0), words, 1),
                ("window", PaneLook(sheen: .zero, body: .zero, border: .zero, highlight: 0, shadow: 0), [("question", Theme.warmNS)], 1),
            ]
            for (what, look, texts, ink) in looks {
                let frame = what == "bar" ? field : what == "window" ? over : row
                let picture = try XCTUnwrap(renderer.image(
                    [PanePart(frame: frame, look: look)], .init(size: size, scale: 1, dark: dark)))
                let bitmap = NSBitmapImageRep(cgImage: picture)
                var grounds: [(Double, Double, Double)] = []
                for x in stride(from: 40, to: 1330, by: 43) {
                    for y in stride(from: Int(frame.minY) + 6, to: Int(frame.maxY) - 6, by: 11) {
                        guard let c = bitmap.colorAt(x: x, y: y) else { continue }
                        grounds.append((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)))
                    }
                }
                for (label, color) in texts {
                    let c = rgb(color, appearance)
                    let worst = grounds.map { ground -> Double in
                        let mixed = (
                            c.0 * ink + ground.0 * (1 - ink), c.1 * ink + ground.1 * (1 - ink), c.2 * ink + ground.2 * (1 - ink))
                        let (a, b) = (luminance(mixed), luminance(ground))
                        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
                    }.min()!
                    XCTAssertGreaterThanOrEqual(worst, 4.5, "\(label) on \(what) in \(name.rawValue): \(worst)")
                }
            }
        }
    }

    /// A window that is too small for larger text grows, its top stays.
    func testLargerTextNeverLeavesTheWindowTooSmall() {
        let window = MainWindow(contentRect: NSRect(x: 100, y: 300, width: 440, height: 298), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        window.setFrame(NSRect(x: 100, y: 300, width: 440, height: 326), display: false)
        for scale in [1, 1.3, 1.6, 2, 0.8] as [CGFloat] {
            let top = window.frame.maxY
            window.fitText(scale)
            let least = WindowLayout.least(scale)
            XCTAssertGreaterThanOrEqual(window.frame.height, least.height)
            XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5)
            XCTAssertEqual(window.minSize, least)
            for (agents, asks) in [(1, 0), (1, 1), (10, 1), (40, 2)] {
                let layout = WindowLayout(size: least, agents: agents, asks: asks, scale: scale, bar: 0) { _, _ in CGSize(width: 100, height: 100) }
                XCTAssertNotEqual(layout.row, .none, "text \(scale), \(agents) agents")
            }
        }
    }

    func testAWindowComesBackFromAScreenThatIsGone() {
        let screen = NSRect(x: 0, y: 0, width: 1728, height: 1079), least = WindowLayout.least(1)
        for frame in [NSRect(x: 4000, y: 200, width: 1200, height: 800), NSRect(x: -3000, y: -900, width: 3000, height: 2000), NSRect(x: 5000, y: 5000, width: 440, height: 326)] {
            let now = MainWindow.frame(frame, on: screen, least: least)
            XCTAssertTrue(screen.contains(now), "\(now)")
            XCTAssertEqual(now.midX, screen.midX, accuracy: 1)
            XCTAssertEqual(now.midY, screen.midY, accuracy: 1)
            XCTAssertEqual(now.width, min(frame.width, screen.width))
        }
        for frame in [NSRect(x: 1500, y: 200, width: 1200, height: 800), NSRect(x: -400, y: -300, width: 1200, height: 800), NSRect(x: 100, y: 100, width: 1200, height: 800)] {
            let now = MainWindow.frame(frame, on: screen, least: least)
            XCTAssertTrue(screen.contains(now), "\(now)")
            XCTAssertEqual(now.size, frame.size)
        }
        XCTAssertEqual(MainWindow.frame(NSRect(x: 100, y: 100, width: 1200, height: 800), on: screen, least: least).origin, CGPoint(x: 100, y: 100))
        let small = MainWindow.frame(NSRect(x: 4000, y: 0, width: 900, height: 700), on: NSRect(x: 0, y: 0, width: 400, height: 300), least: least)
        XCTAssertEqual(small.size, least)
    }
}
