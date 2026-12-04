import AppKit
import OrchestratorTestSupport
import QuartzCore
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Every change of state in the stage moves on the one curve of `Stage.Motion` in a
/// time of its scale, and nothing jumps. Each test draws three frames of its change:
/// before, in the middle (every motion held at half its time, `Stage.Motion.held`) and
/// after, kept as `pictures/motion-<nn>-<what>-<1|2|3>.png`. The middle must be neither
/// the frame before nor the one after. Then the same change where motion may not ease
/// (nobody sees the window, which is the same switch as motion reduced: `mayEase`) must
/// show its end at once.
///
/// A screen recording is not made: it needs a permission prompt, and the window is
/// never on the screen.
@MainActor
final class StageMotionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            Stage.Motion.held = nil
            Stage.Motion.heldEnds = []
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            Stage.Motion.letGo()
            Stage.Motion.still = false
        }
        super.tearDown()
    }

    // MARK: The rig

    /// How many pixels of two pictures differ in a part of the window, by more than the
    /// noise of drawing one frame twice.
    static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in region: CGRect? = nil) -> Int {
        let wide = min(a.pixelsWide, b.pixelsWide), high = min(a.pixelsHigh, b.pixelsHigh)
        let factor = CGFloat(a.pixelsWide) / max(CGFloat(a.size.width), 1)
        let box = region.map { CGRect(x: $0.minX * factor, y: $0.minY * factor, width: $0.width * factor, height: $0.height * factor) }
            ?? CGRect(x: 0, y: 0, width: wide, height: high)
        var count = 0
        // Every second pixel each way: a dot of six points is still 36 of them.
        for y in stride(from: max(Int(box.minY), 0), to: min(Int(box.maxY), high), by: 2) {
            for x in stride(from: max(Int(box.minX), 0), to: min(Int(box.maxX), wide), by: 2) {
                guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if max(abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent), abs(p.blueComponent - q.blueComponent)) > 0.02 { count += 1 }
            }
        }
        return count
    }

    /// How much two pictures differ, from 0 (the same) to 1, on average.
    static func mean(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in region: CGRect? = nil) -> Double {
        let wide = min(a.pixelsWide, b.pixelsWide), high = min(a.pixelsHigh, b.pixelsHigh)
        let factor = CGFloat(a.pixelsWide) / max(CGFloat(a.size.width), 1)
        let box = region.map { CGRect(x: $0.minX * factor, y: $0.minY * factor, width: $0.width * factor, height: $0.height * factor) }
            ?? CGRect(x: 0, y: 0, width: wide, height: high)
        var sum = 0.0, count = 0
        for y in stride(from: max(Int(box.minY), 0), to: min(Int(box.maxY), high), by: 2) {
            for x in stride(from: max(Int(box.minX), 0), to: min(Int(box.maxX), wide), by: 2) {
                guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += max(abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent), abs(p.blueComponent - q.blueComponent))
                count += 1
            }
        }
        return count == 0 ? 0 : sum / Double(count)
    }

    /// The least count of pixels that is a change.
    static let seen = 4

    func keep(_ image: NSBitmapImageRep, _ name: String, _ story: Story) throws {
        guard let folder = Story.runFolder?.appendingPathComponent("pictures") else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Shots.write(image, folder.appendingPathComponent("\(name).png").path)
        story.note("picture kept: pictures/\(name).png")
    }

    struct Three {
        let before, middle, after: NSBitmapImageRep
    }

    /// The frames of one change: before, held in the middle, and after. The middle is
    /// neither of the others, so the change moves and does not jump.
    @discardableResult
    func frames(_ rig: StageRig, _ name: String, region: () -> CGRect?, settle: Double = 0.3,
                _ change: () throws -> Void, wait: (() -> Void)? = nil) throws -> Three {
        let story = rig.story
        rig.turn(settle)
        let before = rig.picture()
        let box = region()
        story.when("\(name), held at half its time")
        Stage.Motion.held = 0.5
        try change()
        wait?()
        rig.turn(0.15)
        let middle = rig.picture()
        Stage.Motion.letGo()
        rig.turn(0.5)
        let after = rig.picture()
        let whole = region() ?? box
        let union = [box, whole].compactMap { $0 }.reduce(CGRect.null) { $0.union($1) }
        let area = union.isNull ? nil : union
        try keep(before, "\(name)-1", story)
        try keep(middle, "\(name)-2", story)
        try keep(after, "\(name)-3", story)
        let changed = Self.difference(before, after, in: area), fromBefore = Self.difference(before, middle, in: area), toAfter = Self.difference(middle, after, in: area)
        story.expect(changed > Self.seen, "\(name): the frame after is not the frame before", actual: "\(changed)")
        story.expect(fromBefore > Self.seen, "\(name): the middle frame has left the frame before, it moves", actual: "\(fromBefore)")
        story.expect(toAfter > Self.seen, "\(name): the middle frame is not yet the frame after, nothing jumps to its end", actual: "\(toAfter)")
        return Three(before: before, middle: middle, after: after)
    }

    /// The same kind of change where nobody sees the window, or motion is reduced: with
    /// every motion held, its end is there at once.
    func atOnce(_ rig: StageRig, _ what: String, region: () -> CGRect?, _ change: () throws -> Void, wait: (() -> Void)? = nil) throws {
        let story = rig.story
        rig.model.isSeen = false
        rig.turn(0.2)
        story.when("\(what) where motion may not ease, with every motion held")
        Stage.Motion.held = 0.5
        try change()
        wait?()
        rig.turn(0.15)
        let held = rig.picture()
        Stage.Motion.letGo()
        rig.turn(0.4)
        let end = rig.picture()
        let left = Self.difference(held, end, in: region())
        story.expect(left < Self.seen, "\(what): with motion reduced or unseen the end is there at once", actual: "\(left)")
        rig.model.isSeen = true
    }

    func rig(_ story: Story, rows: [AgentRow] = [], conversation: Conversation = Conversation(), page: Bool = false, project: URL? = nil) throws -> StageRig {
        let root = try project ?? StageFixture.make()
        story.given("the project \(root.lastPathComponent) in a 1440 by 900 window, light, \(rows.count) agents\(page ? ", with the page" : "")")
        let rig = StageRig(story, project: root, rows: rows, conversation: conversation, state: .idle, page: page)
        // A rig without the page holds everything still for layout. Here it moves.
        Stage.Motion.still = false
        if page { rig.ready() }
        rig.turn(0.3)
        return rig
    }

    static func agent(_ name: String, _ number: Int, state: RowState = .idle, done: Int = 0, total: Int = 0, question: Question? = nil) -> AgentRow {
        var row = AgentRow(
            id: "w1:p\(number + 1)", number: number, name: name, kind: "claude", task: "Make the totals right.", state: state,
            activity: "Reading src/cart.ts", since: CrewShotsTests.now.addingTimeInterval(-300), repo: "checkout-web", branch: name, cwd: "/tmp",
            question: question)
        row.model = "Opus 5.5"
        if total > 0 { row.progress = AgentProgress(done: done, total: total, now: "Adding tax to the total") }
        return row
    }

    func show(_ rig: StageRig, _ rows: [AgentRow]) {
        rig.model.store.show(phase: .live, rows: rows, journal: CrewShotsTests.journal, master: PictureTests.master, masterState: .idle)
    }

    func agents(_ rig: StageRig) -> CGRect? {
        rig.frames("rail").first.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: min($0.height, 260)) }
    }

    // MARK: 0. One vocabulary

    func testTheOneCurveIsTheCSSCurveAndTheScaleIsThePlansScale() {
        let story = Story()
        story.given("the motion tokens")
        story.expect(Stage.Motion.curve, [0.2, 0.7, 0.2, 1], "the curve is cubic-bezier(0.2, 0.7, 0.2, 1)")
        story.expect([Stage.Motion.quick, Stage.Motion.panel, Stage.Motion.hunk, Stage.Motion.wash], [0.12, 0.22, 0.4, 2.4], "fades 120 ms, panels 220 ms, a hunk 400 ms, the wash 2.4 s")
        story.when("the curve is read at shares of its time, against Newton's method on the same bezier")
        for t in stride(from: 0.05, through: 0.95, by: 0.15) {
            // x(s) = t solved by Newton, then y(s).
            var s = t
            for _ in 0..<20 {
                let x = 3 * 0.2 * s * (1 - s) * (1 - s) + 3 * 0.2 * s * s * (1 - s) + s * s * s
                let dx = 3 * 0.2 * (1 - s) * (1 - s) + 6 * (0.2 - 0.2) * s * (1 - s) + 3 * (1 - 0.2) * s * s
                s -= (x - t) / dx
            }
            let y = 3 * 0.7 * s * (1 - s) * (1 - s) + 3 * 1 * s * s * (1 - s) + s * s * s
            story.expect(abs(Stage.Motion.progress(t) - y) < 0.001, "at \(String(format: "%.2f", t)) of its time the curve is at \(String(format: "%.3f", y))", actual: "\(Stage.Motion.progress(t))")
        }
        story.expect(Stage.Motion.progress(0), 0, "it starts at its start")
        story.expect(Stage.Motion.progress(1), 1, "it ends at its end")
        story.then("reduced motion gives no animation at all, a fade too, and the curve's own animation otherwise")
        story.expect(Stage.Motion.ease(Stage.Motion.quick, reduced: true) == nil, "a fade with motion reduced is at once")
        story.expect(Stage.Motion.ease(Stage.Motion.panel, reduced: true) == nil, "a panel with motion reduced is at once")
        story.expect(Stage.Motion.ease(Stage.Motion.panel) == Animation(Stage.Motion.Glide(duration: Stage.Motion.panel)), "a panel moves on the curve for 220 ms")
        var points: [Float] = [0, 0]
        let timing = Stage.Motion.timing
        var found: [Float] = []
        for index in 1...2 {
            timing.getControlPoint(at: index, values: &points)
            found += points
        }
        story.expect(found, [0.2, 0.7, 0.2, 1], "Core Animation's timing is the same curve")
    }

    func testNoSourceOfTheAppNamesACurveOrADurationOfItsOwn() throws {
        let story = Story()
        let desktop = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        story.given("every Swift source of the app, and the editor page's CSS and script")
        let curves = try NSRegularExpression(pattern: "\\.(easeOut|easeIn|easeInOut|linear|spring|interactiveSpring|smooth|snappy|bouncy|timingCurve)\\b|withAnimation *\\{|withAnimation\\(\\)|CAMediaTimingFunction\\(|\\.animation\\(\\.default")
        var found: [String] = []
        let files = FileManager.default.enumerator(at: desktop.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)!
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "Tokens.swift" {
            for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                // The working dot and the turning glyph loop, and stay as they are.
                if code.contains("repeatForever") { continue }
                if curves.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil {
                    found.append("\(file.lastPathComponent):\(number + 1) \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        story.expect(found, [], "every animation is Stage.Motion's curve with a duration of its scale")
        let css = try String(contentsOf: desktop.appendingPathComponent("web/editor.css"), encoding: .utf8)
        let literal = try NSRegularExpression(pattern: "[0-9.]+m?s\\b|cubic-bezier|ease-in|ease-out|linear\\b")
        let cssFound = css.components(separatedBy: "\n").filter { line in
            let code = line.components(separatedBy: "/*").first ?? ""
            return literal.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }
        story.expect(cssFound, [], "the page's CSS names no time and no curve, only the app's variables")
        let script = try String(contentsOf: desktop.appendingPathComponent("web/editor.js"), encoding: .utf8)
        story.expect(script.contains("revealLineInCenterIfOutsideViewport"), false, "following never uses Monaco's own smooth scroll, which has a curve and a time of its own")
    }

    // MARK: 1. An agent's state

    func testAnAgentThatComesToNeedYouCrossesItsDotAndRowOver() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)])
        defer { rig.close() }
        try frames(rig, "motion-01-agent-state", region: { rig.frames("agent").first }) {
            story.when("scout goes from idle to needing you")
            show(rig, [Self.agent("scout", 1, state: .needsYou)])
        }
        try frames(rig, "motion-01-agent-state-done", region: { rig.frames("agent").first }) {
            story.when("scout goes from needing you to done")
            show(rig, [Self.agent("scout", 1, state: .done)])
        }
        try atOnce(rig, "scout goes back to idle", region: { rig.frames("agent").first }) {
            show(rig, [Self.agent("scout", 1, state: .idle)])
        }
    }

    // MARK: 2. The n of m bar

    func testTheProgressBarEasesToItsNewLength() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1, done: 1, total: 4)])
        defer { rig.close() }
        let three = try frames(rig, "motion-02-progress", region: { rig.frames("agent").first }) {
            story.when("scout says it is 3 of 4 done, after 1 of 4")
            show(rig, [Self.agent("scout", 1, done: 3, total: 4)])
        }
        guard let row = rig.frames("agent").first else { return XCTFail("no agent row") }
        func filled(_ image: NSBitmapImageRep) -> Int {
            // The bar's filled part, in the accent, along the lowest lines of the row.
            let factor = CGFloat(image.pixelsWide) / image.size.width
            var count = 0
            for y in Int(row.minY * factor)..<min(Int(row.maxY * factor), image.pixelsHigh) {
                for x in Int(row.minX * factor)..<min(Int(row.maxX * factor), image.pixelsWide) {
                    guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    // Teal and dark, as the accent is and nothing else in the row.
                    if c.greenComponent > c.redComponent + 0.15, c.blueComponent > c.redComponent + 0.1, c.greenComponent < 0.6 { count += 1 }
                }
            }
            return count
        }
        let before = filled(three.before), middle = filled(three.middle), after = filled(three.after)
        story.note("the bar's filled pixels: \(before) before, \(middle) in the middle, \(after) after")
        story.expect(before < middle && middle < after, "the bar grows through the middle, it does not jump", actual: "\(before), \(middle), \(after)")
        let expected = Double(before) + Stage.Motion.progress(0.5) * Double(after - before)
        story.expect(abs(Double(middle) - expected) <= max(8, 0.1 * Double(after)), "at half its time it is where the curve is (\(Int(expected)) pixels)", actual: "\(middle)")
        try atOnce(rig, "scout says it is 4 of 4 done", region: { rig.frames("agent").first }) {
            show(rig, [Self.agent("scout", 1, done: 4, total: 4)])
        }
    }

    // MARK: 3. A row comes and goes

    func testAnAgentRowFadesInAndOutWhileTheOthersMakeRoom() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)])
        defer { rig.close() }
        try frames(rig, "motion-03-row-comes", region: { agents(rig) }) {
            story.when("fixer comes beside scout")
            show(rig, [Self.agent("scout", 1), Self.agent("fixer", 2)])
        }
        try frames(rig, "motion-03-row-goes", region: { agents(rig) }) {
            story.when("fixer goes")
            show(rig, [Self.agent("scout", 1)])
        }
        try atOnce(rig, "fixer comes again", region: { agents(rig) }) {
            show(rig, [Self.agent("scout", 1), Self.agent("fixer", 2)])
        }
    }

    // MARK: 4. Tabs

    func testATabOpensClosesAndSwitchesOnTheCurve() throws {
        let story = Story()
        let rig = try rig(story)
        defer { rig.close() }
        let root = rig.bench.project.root
        let bar = { rig.frames("editor").first.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: Stage.tabs) } }
        rig.open("README.md")
        try frames(rig, "motion-04-tab-opens", region: bar) {
            story.when("package.json opens in a second tab")
            rig.bench.open(root.appendingPathComponent("package.json").path, focus: false)
        }
        try frames(rig, "motion-04-tab-switches", region: bar) {
            story.when("README.md comes to the front again")
            rig.bench.select(root.appendingPathComponent("README.md").path, focus: false)
        }
        try frames(rig, "motion-04-tab-closes", region: bar) {
            story.when("package.json closes")
            rig.bench.close(root.appendingPathComponent("package.json").path)
        }
        try atOnce(rig, "tsconfig.json opens", region: bar) {
            rig.bench.open(root.appendingPathComponent("tsconfig.json").path, focus: false)
        }
    }

    // MARK: 5. The tree's dot

    func testTheDotOfAChangeInTheTreeFadesInAndOut() throws {
        let story = Story()
        let rig = try rig(story)
        defer { rig.close() }
        let readme = rig.bench.project.root.appendingPathComponent("README.md").path
        try frames(rig, "motion-05-tree-dot-in", region: { rig.frames("tree").first }) {
            story.when("an agent writes README.md, which he has not seen")
            rig.bench.show(unseen: [readme: 1])
        }
        try frames(rig, "motion-05-tree-dot-out", region: { rig.frames("tree").first }, settle: Stage.Motion.wash + 0.3) {
            story.when("he has seen it")
            rig.bench.show(unseen: [:])
        }
        try atOnce(rig, "an agent writes README.md again", region: { rig.frames("tree").first }) {
            rig.bench.show(unseen: [readme: 1])
        }
    }

    // MARK: 6. The rail and the tree

    func testTheRailAndTheTreeCollapseAndExpandOnTheCurve() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)])
        defer { rig.close() }
        try frames(rig, "motion-06-rail-collapses", region: { nil }) {
            story.when("the rail is hidden")
            rig.bench.railShown = false
        }
        try frames(rig, "motion-06-rail-expands", region: { nil }) {
            story.when("the rail is shown again")
            rig.bench.railShown = true
        }
        try frames(rig, "motion-06-tree-collapses", region: { nil }) {
            story.when("the tree is hidden, as Command B does")
            rig.bench.treeShown = false
        }
        try atOnce(rig, "the tree is shown again", region: { nil }) {
            rig.bench.treeShown = true
        }
    }

    // MARK: 7. A question card

    func testAQuestionCardFadesInAndRisesAndGoesWhenAnswered() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)])
        defer { rig.close() }
        let rail = { rig.frames("rail").first }
        try frames(rig, "motion-07-question-in", region: rail) {
            story.when("scout asks whether to trust its folder")
            show(rig, [Self.agent("scout", 1, state: .needsYou, question: CrewShotsTests.trust())])
        }
        try frames(rig, "motion-07-question-out", region: rail) {
            story.when("the question is answered and scout works again")
            show(rig, [Self.agent("scout", 1, state: .idle)])
        }
        try atOnce(rig, "scout asks again", region: rail) {
            show(rig, [Self.agent("scout", 1, state: .needsYou, question: CrewShotsTests.trust())])
        }
    }

    // MARK: 8. A chip in the entry box

    func testAChipInTheEntryBoxFadesInAndOut() throws {
        let story = Story()
        let rig = try rig(story, conversation: CrewShotsTests.conversation(working: false))
        defer { rig.close() }
        let root = rig.bench.project.root
        let lines = FileReference.make(path: root.appendingPathComponent("src/cart.ts").path, from: 4, to: 8)
        let entry = { rig.frames("rail").first }
        try frames(rig, "motion-08-chip-in", region: entry) {
            story.when("lines 4 to 8 of cart.ts go into the message, as Command L does")
            rig.model.attach(lines)
        }
        try frames(rig, "motion-08-chip-out", region: entry) {
            story.when("the chip comes off with its x")
            rig.model.detach(lines)
        }
        try atOnce(rig, "README.md is dropped on the entry box", region: entry) {
            rig.model.attach(root.appendingPathComponent("README.md").path)
        }
    }

    // MARK: 9. The live reply settles

    static func said(_ reply: String?) -> Conversation {
        var said = Conversation()
        func line(_ type: String, _ content: Any, _ seconds: Double, id: String = UUID().uuidString) -> [String: Any] {
            let stamp = ISO8601DateFormatter().string(from: CrewShotsTests.now.addingTimeInterval(-seconds))
            return ["type": type, "uuid": id, "timestamp": stamp, "message": ["id": id, "content": content]]
        }
        said.take(line("user", "add tax to the total", 40))
        if let reply { said.take(line("assistant", [["type": "text", "text": reply]], 5, id: "msg-tax")) }
        return said
    }

    func testTheLiveReplyBecomesTheFinishedOneWithNoFadeAndNoFlash() throws {
        let story = Story()
        let words = "Done. The total now adds tax after the subtotal, and **checkout** sends that amount."
        let rig = try rig(story, conversation: Self.said(nil))
        defer { rig.close() }
        let rail = { rig.frames("rail").first }
        rig.model.feed.live.show([LiveReply.Block(id: "msg-tax 0", text: words)])
        rig.turn(0.4)
        let before = rig.picture()
        story.when("the transcript has the reply, while every motion is held at half its time")
        Stage.Motion.held = 0.5
        rig.model.feed.show(Self.said(words))
        rig.model.feed.live.show([])
        rig.turn(0.15)
        let middle = rig.picture()
        Stage.Motion.letGo()
        rig.turn(0.4)
        let after = rig.picture()
        try keep(before, "motion-09-live-settles-1", story)
        try keep(middle, "motion-09-live-settles-2", story)
        try keep(after, "motion-09-live-settles-3", story)
        let swap = Self.difference(middle, after, in: rail())
        story.expect(swap < Self.seen, "no fade between the two: the frame in the middle is the finished reply already", actual: "\(swap)")
        story.expect(Self.mean(before, after, in: rail()) < 0.01, "the finished reply stands where the live one stood, with the same look", actual: "\(Self.mean(before, after, in: rail()))")
    }

    // MARK: 10. The bars over the editor

    func testTheBarsOverTheEditorComeDownAndGoUpAndTheEditorMovesWithThem() throws {
        let story = Story()
        let rig = try rig(story, page: true)
        defer { rig.close() }
        let editor = { rig.frames("editor").first }
        rig.open("src/types.ts")
        try frames(rig, "motion-10-notice-in", region: editor) {
            story.when("a notice comes: a file could not be saved")
            rig.bench.notice = "types.ts could not be saved: the disk is full."
        }
        try frames(rig, "motion-10-notice-out", region: editor) {
            story.when("he dismisses it")
            rig.bench.notice = nil
        }
        let path = rig.bench.project.root.appendingPathComponent("src/types.ts").path
        _ = rig.ask(.focus)
        _ = rig.ask(.type("// mine "))
        story.wait(for: "his typing to be known", seconds: 3) { rig.bench.conflicts[path]?.dirty == true }
        try frames(rig, "motion-10-choice-in", region: editor, {
            story.when("an agent writes types.ts while he has unsaved text in it")
            rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path)])
            try Data("export type Item = { name: string };\n".utf8).write(to: URL(fileURLWithPath: path))
        }, wait: { story.wait(for: "the bar", seconds: 5) { rig.bench.conflicts[path]?.asks == true } })
        try atOnce(rig, "a notice comes", region: editor) {
            rig.bench.notice = "types.ts could not be saved: the disk is full."
        }
    }

    // MARK: 11. Following

    func testFollowingGlidesToItsLineOnTheCurveInThePage() throws {
        let story = Story()
        let long = (1...400).map { "export const line\($0) = \($0);" }.joined(separator: "\n") + "\n"
        let rig = try rig(story, page: true, project: StageFixture.make(["src/long.ts": long]))
        defer { rig.close() }
        rig.open("src/long.ts")
        let path = rig.bench.project.root.appendingPathComponent("src/long.ts").path
        story.when("following goes to line 300, far out of view")
        _ = rig.ask(.reveal(id: path, line: 300))
        story.wait(for: "the glide to end", seconds: 3) { rig.ask(.state()).values["gliding"] as? Bool == false }
        let glide = rig.ask(.state()).values["glide"] as? [String: Any] ?? [:]
        let frames = (glide["frames"] as? [NSNumber] ?? []).map(\.intValue)
        story.note("the glide: \(glide["from"] ?? "?") to \(glide["to"] ?? "?") in \(frames.count) frames: \(frames)")
        story.expect((glide["duration"] as? NSNumber)?.doubleValue ?? 0, Stage.Motion.panel * 1000, "it takes the time of a panel, 220 ms")
        story.expect((glide["ease"] as? [NSNumber] ?? []).map(\.doubleValue), Stage.Motion.curve, "on the app's curve")
        story.expect(frames.count >= 3, "it goes through frames between, it does not jump", actual: "\(frames.count) frames")
        story.expect(zip(frames, frames.dropFirst()).allSatisfy { $0 <= $1 }, "every frame is further down than the one before", actual: "\(frames)")
        story.expect(abs((frames.last ?? 0) - ((glide["to"] as? NSNumber)?.intValue ?? -9)) <= 1, "it ends at line 300 in the middle of the view", actual: "\(frames.last ?? 0)")
        story.when("following goes to line 302, which is in view already")
        _ = rig.ask(.reveal(id: path, line: 302))
        let again = rig.ask(.state()).values["glide"] as? [String: Any] ?? [:]
        story.expect((again["line"] as? NSNumber)?.intValue, 300, "a line in view is not moved to")
        story.then("three frames of a glide to line 40, held at half its time")
        rig.turn(0.3)
        let first = rig.picture()
        rig.script("window.__ocHeld = 0.5")
        _ = rig.ask(.reveal(id: path, line: 40))
        rig.turn(0.2)
        let middle = rig.picture()
        rig.script("delete window.__ocHeld")
        story.wait(for: "the glide to end", seconds: 3) { rig.ask(.state()).values["gliding"] as? Bool == false }
        rig.turn(0.2)
        let last = rig.picture()
        try keep(first, "motion-11-follow-1", story)
        try keep(middle, "motion-11-follow-2", story)
        try keep(last, "motion-11-follow-3", story)
        let editor = rig.frames("editor").first
        story.expect(Self.difference(first, middle, in: editor) > Self.seen && Self.difference(middle, last, in: editor) > Self.seen, "the middle of the glide is neither where it started nor where it ends")
        story.then("the flag of who wrote fades in 120 ms and glides in 220 ms, on the curve, as the page computes it")
        let style = rig.script("var s = getComputedStyle(document.getElementById('flag')); s.transitionDuration + ' | ' + s.transitionTimingFunction") as? String ?? ""
        story.expect(style, "0.12s, 0.22s | cubic-bezier(0.2, 0.7, 0.2, 1), cubic-bezier(0.2, 0.7, 0.2, 1)", "the flag's transition")
        story.when("motion is reduced")
        _ = rig.ask(.theme(EditorLook.theme(dark: false, reduced: true, ids: [])))
        _ = rig.ask(.reveal(id: path, line: 380))
        let reduced = rig.ask(.state()).values["glide"] as? [String: Any] ?? [:]
        story.expect((reduced["frames"] as? [NSNumber])?.count, 1, "the view is at line 380 at once, in one frame")
        let still = rig.script("getComputedStyle(document.getElementById('flag')).transitionDuration") as? String ?? ""
        story.expect(still, "0s", "the flag neither fades nor glides")
    }

    // MARK: 12. Light and dark

    func testLightAndDarkCrossOverInTheWindowAndInThePage() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)], page: true)
        defer { rig.close() }
        rig.open("src/cart.ts")
        guard let bridge = rig.bench.bridge else { return XCTFail("no page") }
        bridge.isSeen = { true }
        rig.turn(0.3)
        let before = rig.picture()
        story.when("the system goes dark, while every motion is held at half its time")
        Stage.Motion.held = 0.5
        rig.window.appearance = NSAppearance(named: .darkAqua)
        rig.view.appearance = rig.window.appearance
        story.wait(for: "the picture of the page's light look to lie over it", seconds: 5) { bridge.cover != nil && (bridge.cover?.alphaValue ?? 1) < 1 }
        let alpha = Double(bridge.cover?.alphaValue ?? 0)
        story.expect(abs(alpha - (1 - Stage.Motion.progress(0.5))) < 0.01, "at half its time the old look is as faint as the curve says", actual: "\(alpha)")
        rig.turn(0.15)
        let middle = rig.picture()
        Stage.Motion.letGo()
        rig.turn(0.4)
        story.expect(bridge.cover == nil, "when it has faded the picture of the old look is gone")
        let after = rig.picture()
        try keep(before, "motion-12-theme-1", story)
        try keep(middle, "motion-12-theme-2", story)
        try keep(after, "motion-12-theme-3", story)
        let editor = rig.frames("editor").first
        story.expect(Self.difference(middle, after, in: editor) > Self.seen, "in the middle the page still shows its light look, fading")
        story.note("the rest of the window crosses over by Core Animation (MainWindow.crossLook), which a picture drawn by a test can not show")

        story.when("a window that is seen changes its look")
        let window = MainWindow(contentRect: NSRect(origin: MainWindow.farAway, size: NSSize(width: 400, height: 300)), styleMask: [.borderless], backing: .buffered, defer: false)
        let content = NSView()
        content.wantsLayer = true
        content.layer = CALayer()
        window.contentView = content
        window.crossLook(reduced: false, seen: true)
        let fade = window.contentView?.layer?.animation(forKey: kCATransition) as? CATransition
        story.expect(fade?.type, .fade, "the whole window crosses over")
        story.expect(fade?.duration, Stage.Motion.panel, "in 220 ms")
        var points: [Float] = [0, 0], found: [Float] = []
        for index in 1...2 {
            fade?.timingFunction?.getControlPoint(at: index, values: &points)
            found += points
        }
        story.expect(found, [0.2, 0.7, 0.2, 1], "on the curve")
        window.contentView?.layer?.removeAllAnimations()
        window.crossLook(reduced: true, seen: true)
        story.expect(window.contentView?.layer?.animation(forKey: kCATransition) == nil, "with motion reduced the new look is there at once")
        window.crossLook(reduced: false, seen: false)
        story.expect(window.contentView?.layer?.animation(forKey: kCATransition) == nil, "where nobody sees it nothing moves")

        story.when("the system goes light again where nobody sees the page")
        bridge.isSeen = { false }
        rig.window.appearance = NSAppearance(named: .aqua)
        rig.view.appearance = rig.window.appearance
        rig.turn(0.3)
        story.expect(bridge.cover == nil, "no picture lies over the page: its new look is there at once")
    }

    // MARK: 13. The editor fades in

    func testTheEditorFadesInOnTheCurveWhenItIsReady() throws {
        let story = Story()
        let root = try StageFixture.make()
        story.given("a new window on \(root.lastPathComponent) whose page is still loading, seen")
        let rig = StageRig(story, project: root, rows: [], state: .idle, page: true)
        defer { rig.close() }
        guard let bridge = rig.bench.bridge else { return XCTFail("no page") }
        bridge.isSeen = { true }
        Stage.Motion.held = 0.5
        let before = rig.picture()
        story.expect(bridge.view.alphaValue, 0, "nothing of the page is seen before Monaco stands")
        rig.ready()
        story.wait(for: "the page to fade in", seconds: 5) { bridge.view.alphaValue > 0 }
        story.expect(abs(Double(bridge.view.alphaValue) - Stage.Motion.progress(0.5)) < 0.01, "at half its time the page is as far in as the curve says", actual: "\(bridge.view.alphaValue)")
        let middle = rig.picture()
        Stage.Motion.letGo()
        rig.turn(0.3)
        story.expect(bridge.view.alphaValue, 1, "then it is whole")
        let after = rig.picture()
        try keep(before, "motion-13-editor-ready-1", story)
        try keep(middle, "motion-13-editor-ready-2", story)
        try keep(after, "motion-13-editor-ready-3", story)

        story.when("a page becomes ready where nobody sees it, which is also what reduced motion does")
        let unseen = StageRig(story, project: root, rows: [], state: .idle, page: true)
        defer { unseen.close() }
        Stage.Motion.held = 0.5
        unseen.ready()
        story.wait(for: "the page to be shown", seconds: 5) { unseen.bench.bridge?.view.alphaValue ?? 0 > 0 }
        story.expect(unseen.bench.bridge?.view.alphaValue, 1, "it is whole at once")
    }

    // MARK: 14. A project window opens

    func testAProjectWindowFadesUpOnTheCurveWhenItOpens() throws {
        let story = Story()
        let rig = try rig(story, rows: [Self.agent("scout", 1)], page: true)
        defer { rig.close() }
        rig.open("src/cart.ts")
        rig.turn(0.3)
        let stage = rig.picture()
        story.given("a project window that is about to open, never put on the screen")
        let window = MainWindow(contentRect: NSRect(origin: MainWindow.farAway, size: NSSize(width: 400, height: 300)), styleMask: [.borderless], backing: .buffered, defer: false)
        story.when("it comes in, with every motion held at half its time")
        Stage.Motion.held = 0.5
        window.fadeIn(reduced: false)
        let alpha = Double(window.alphaValue)
        story.expect(abs(alpha - Stage.Motion.progress(0.5)) < 0.01, "at half its time it is as far in as the curve says", actual: "\(alpha)")
        Stage.Motion.letGo()
        story.expect(window.alphaValue, 1, "then it is whole")
        // What a person sees: the window over what is behind it, as far as it has come in.
        func over(_ share: CGFloat) -> NSBitmapImageRep {
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: stage.pixelsWide, pixelsHigh: stage.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            image.size = stage.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
            NSColor(hex: Stage.ink(dark: false).muted).setFill()
            NSRect(origin: .zero, size: stage.size).fill()
            stage.draw(in: NSRect(origin: .zero, size: stage.size), from: .zero, operation: .sourceOver, fraction: share, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            return image
        }
        try keep(over(0), "motion-14-window-opens-1", story)
        try keep(over(CGFloat(alpha)), "motion-14-window-opens-2", story)
        try keep(over(1), "motion-14-window-opens-3", story)
        story.when("it comes in with motion reduced")
        Stage.Motion.held = 0.5
        window.fadeIn(reduced: true)
        story.expect(window.alphaValue, 1, "it is whole at once")
        Stage.Motion.letGo()
        story.when("it comes in and runs")
        window.fadeIn(reduced: false)
        story.wait(for: "the window to be whole", seconds: 2) { window.alphaValue == 1 }
    }
}
