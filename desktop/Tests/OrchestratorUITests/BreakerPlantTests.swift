import AppKit
import SwiftUI
import XCTest
@testable import OrchestratorCore
@testable import OrchestratorUI

/// Every rule of the oracles for cards and stage finds a fault that is put there,
/// and nothing where none was. A rule that can not is worth nothing.
@MainActor
final class BreakerPlantTests: XCTestCase {
    struct Plant {
        var rule: String
        var size = CGSize(width: 1440, height: 900)
        var agents = 6
        var bar = BreakerMatrix.Bar.empty
        var put: (BreakerRig) throws -> Void
    }

    private func everything(_ rig: BreakerRig, _ bar: BreakerMatrix.Bar) -> [String] {
        var all = Oracles.places(rig) + Oracles.words(rig) + Oracles.cardInk(rig) + Oracles.askedElsewhere(rig)
        all += Oracles.inSight(rig) + Oracles.shortened(rig) + Oracles.drawn(rig) + Oracles.pane(rig, hasContent: true)
        all += Oracles.said(rig) + Oracles.contrast(rig) + BreakerMatrixTests.judge(rig, bar) + BreakerReader.check(rig)
        all += Oracles.field(rig)
        return all.map(\.kind)
    }

    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, in view: NSView, color: NSColor = .white, size: CGFloat = 15) {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        field.sizeToFit()
        field.frame.origin = CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y - field.frame.height)
        view.addSubview(field)
    }

    private func around(_ rig: BreakerRig, _ index: Int) throws -> NSView { try XCTUnwrap(rig.cards[index].host.superview) }
    private func rowView(_ rig: BreakerRig) throws -> NSView { try XCTUnwrap(around(rig, 0).superview) }
    private func barView(_ rig: BreakerRig) throws -> NSView {
        var view: NSView? = try XCTUnwrap(rig.model.messageText)
        while let at = view, at.superview !== rig.stage { view = at.superview }
        return try XCTUnwrap(view)
    }

    private var plants: [Plant] {
        [
            Plant(rule: "row off the window") { try self.rowView($0).frame.origin.x -= 100 },
            Plant(rule: "bar off the window") { try self.barView($0).frame.origin.y += 400 },
            Plant(rule: "row over pane") { try self.rowView($0).frame.size.height += 300 },
            Plant(rule: "pane over bar") { try self.barView($0).frame.origin.y -= 300 },
            Plant(rule: "bar over half the window") { try self.barView($0).frame.size.height = 600 },
            Plant(rule: "row too tall") { try self.rowView($0).frame.size.height = 2000 },
            Plant(rule: "a card is drawn where it does not belong") { let v = try self.around($0, 1); v.frame.origin.x += 40 },
            Plant(rule: "cards overlap") { let v = try self.around($0, 1); v.frame.origin.x -= 60 },
            Plant(rule: "strand off its card") { let v = try self.around($0, 1); v.frame.origin.y += 30 },
            Plant(rule: "text cut while a card's width moves") { let c = $0.cards[0]; let v = try self.around($0, 0); v.frame.size.width -= 90; c.host.frame.size.width = v.frame.width },
            Plant(rule: "text at the left edge of a card") { self.label("Words", 0, 60, in: $0.cards[1].host) },
            Plant(rule: "text at the right edge of a card") { self.label("Words that go out", $0.cards[1].host.bounds.width - 40, 60, in: $0.cards[1].host) },
            Plant(rule: "text at the top edge of a card") { self.label("Words", 14, -8, in: $0.cards[1].host) },
            Plant(rule: "text at the bottom edge of a card") { self.label("Words", 14, $0.cards[1].host.bounds.height - 10, in: $0.cards[1].host) },
            Plant(rule: "blank card") { $0.cards[1].host.subviews.forEach { $0.isHidden = true }; $0.cards[1].host.layer?.sublayers?.forEach { $0.isHidden = true }; $0.cards[1].host.isHidden = true },
            Plant(rule: "read: text over text") { self.label("Other things beneath", 12, 14, in: $0.cards[1].host) },
            Plant(rule: "read: a line starts with a hyphen") { self.label("-race words", 14, 120, in: $0.cards[1].host) },
            Plant(rule: "a card has no room for its note") { rig in let host = rig.cards[1].host as! NSHostingView<Staged<AgentCard>>; var card = host.rootView.content; card.height = 60; host.rootView = Staged(settings: host.rootView.settings, content: card) },
            Plant(rule: "read: no state") { self.label("WWWWWWWWWWWWWWWW", 8, 34, in: $0.cards[1].host, color: .white, size: 20) },
            Plant(rule: "message field off the window") { $0.model.messageText!.enclosingScrollView!.frame.origin.y += $0.model.messageText!.enclosingScrollView!.superview!.isFlipped ? 300 : -300 },
            Plant(rule: "message field out of its bar") { $0.model.messageText!.enclosingScrollView!.frame.origin.y -= 200 },
            Plant(rule: "message field too low for a line") { $0.model.messageText!.enclosingScrollView!.frame.size.height = 6 },
            Plant(rule: "no message field") { $0.model.messageText!.removeFromSuperview() },
            Plant(rule: "cursor not in the message") { rig in rig.root.window!.makeFirstResponder(nil); rig.model.paletteShown = false; rig.model.messageText!.isSelectable = false; rig.model.messageText!.isEditable = false },
            Plant(rule: "terminal not shown") { $0.terminal!.isHidden = true },
            Plant(rule: "terminal is not its pane") { $0.terminal!.frame.origin.y -= 120 },
            Plant(rule: "empty pane that has content") { $0.terminal!.screen.isHidden = true },
            Plant(rule: "drawn: a card over the pane") { try self.around($0, 1).frame.origin.y += 250 },
            Plant(rule: "drawn: a card off the window") { try self.around($0, 1).frame.origin.y -= 300 },
            Plant(rule: "drawn: a card taller than its row") { try self.around($0, 1).frame.size.height += 60 },
            Plant(rule: "drawn: nothing of the program shows") { $0.terminal!.screen.frame.origin.y += 3000 },
            Plant(rule: "drawn: the program over the message") { let host = $0.terminal!; host.screen.frame.size.height += 900; host.screen.frame.origin.y -= host.isFlipped ? 0 : 900; host.frame.size.height += 900; try self.barView($0).frame.origin.y -= 260 },
            Plant(rule: "drawn: the message over the pane") { try self.barView($0).frame.origin.y -= 200 },
            Plant(rule: "drawn: the message off its glass") { $0.model.messageText!.enclosingScrollView!.frame.origin.y -= 60 },
            Plant(rule: "contrast under 4.5, working, dark") { self.label("Words that can not be seen well", 12, 100, in: $0.cards[1].host, color: NSColor(srgbRed: 0.1, green: 0.3, blue: 0.3, alpha: 1), size: 13) },
            Plant(rule: "a card in sight leaves the row", agents: 10) { try self.rowView($0).frame.size.width -= 40 },
            Plant(rule: "the count at the edge is wrong", agents: 24) { rig in let host = MockupGateTests.findAll(NSHostingView<Staged<EdgeCount>>.self, in: rig.root).first { !$0.rootView.content.isLeft }!; var count = host.rootView.content; count.count += 3; host.rootView = Staged(settings: host.rootView.settings, content: count) },
            Plant(rule: "ten do not fit in one row", agents: 10) { try self.around($0, 9).frame.origin.x += 400 },
            Plant(rule: "the one that asks can not be read", bar: .asks) { rig in let index = rig.cards.firstIndex { $0.card.row.state == .needsYou }!; try self.around(rig, index).frame.origin.x += 3000 },
            Plant(rule: "the one that asks is out of sight", bar: .asks) { rig in let index = rig.cards.firstIndex { $0.card.row.state == .needsYou }!; try self.around(rig, index).frame.origin.x += 3000 },
            Plant(rule: "no row for the one that asks", bar: .asks) { $0.stage.settings.layout!.row = .none },
            Plant(rule: "no strip", bar: .asks) { rig in rig.strip?.removeFromSuperview(); rig.stage.settings.layout!.row = .strip },
            Plant(rule: "strip and row at once", bar: .asks) { rig in let strip = rig.strip!; strip.isHidden = false; rig.stage.settings.layout!.row = .cards },
            Plant(rule: "the strip is not shown", size: CGSize(width: 500, height: 345), agents: 6, bar: .asks) { $0.strip!.isHidden = true },
            Plant(rule: "the strip is empty", size: CGSize(width: 500, height: 345), agents: 6, bar: .asks) { $0.strip!.subviews.forEach { $0.isHidden = true }; $0.strip!.layer?.sublayers?.forEach { $0.isHidden = true } },
            Plant(rule: "under 60 columns") { $0.terminal!.screen.getTerminal().resize(cols: 30, rows: 20) },
            Plant(rule: "over 110 columns") { $0.terminal!.screen.getTerminal().resize(cols: 160, rows: 20) },
            Plant(rule: "under 10 lines") { $0.terminal!.screen.getTerminal().resize(cols: 80, rows: 4) },
            Plant(rule: "an empty band over a third of the window") { $0.terminal!.screen.frame.size.width = 200 },
            Plant(rule: "no terminal") { $0.terminal!.removeFromSuperview() },
            Plant(rule: "pill out of the pane") { $0.said[0].frame.origin.y -= 4000 },
            Plant(rule: "pill over a line of the terminal") { $0.said[0].frame.origin.y += $0.said[0].superview!.isFlipped ? 60 : -60 },
            Plant(rule: "pill over pill") { rig in let one = rig.said[0], two = SaidView(); two.frame = one.frame; two.text = "Other"; one.superview!.addSubview(two) },
            Plant(rule: "text wider than the bar") { rig in var probe = (Probes.hosts["bar"] ?? []).first ?? Probes.last[0]; probe.frame = CGRect(x: 0, y: 0, width: 5000, height: 20); Probes.hosts["bar"] = [probe] },
        ]
    }

    func testEachRuleFindsItsPlant() throws {
        var lines: [String] = [], unseen: [String] = []
        for plant in plants {
            try autoreleasepool {
                let rig = try BreakerMatrixTests.rig(plant.size, plant.agents, 1, plant.bar)
                defer { rig.close() }
                let before = everything(rig, plant.bar)
                if before.contains(plant.rule) { lines.append("\(plant.rule)\tALREADY FOUND WITHOUT A PLANT"); unseen.append(plant.rule); return }
                try plant.put(rig)
                let after = everything(rig, plant.bar)
                let isFound = after.contains(plant.rule)
                lines.append("\(plant.rule)\t\(isFound ? "found" : "NOT FOUND, others: \(Set(after).sorted())")")
                if !isFound { unseen.append(plant.rule) }
            }
        }
        for line in lines { print("plant: " + line) }
        XCTAssertEqual(unseen, [])
    }

    /// Forms of the row that are poorer than they must be.
    func testTheFormsAreJudged() throws {
        for (row, rule) in [(WindowLayout.Row.small, "small cards where whole ones fit"), (.chips, "chips where cards fit"), (.strip, "a strip where chips fit"), (.none, "no row at all")] {
            let rig = try BreakerMatrixTests.rig(CGSize(width: 1440, height: 900), row == .small ? 3 : 6, 1, .empty)
            defer { rig.close() }
            XCTAssertEqual(Oracles.formNow(rig), [])
            rig.stage.settings.layout!.row = row
            let found = Oracles.formNow(rig).map(\.kind)
            print("plant: \(rule)\t\(found.contains(rule) ? "found" : "NOT FOUND, others: \(found)")")
            XCTAssertTrue(found.contains(rule), "\(row): \(found)")
        }
    }

    /// What is asked and said.
    func testWhatIsAskedAndSaidIsJudged() throws {
        // A bar with no line over its field, a form without notes.
        let rig = try BreakerMatrixTests.rig(CGSize(width: 1440, height: 900), 6, 1, .asks)
        defer { rig.close() }
        XCTAssertFalse(Oracles.askedElsewhere(rig).map(\.kind).contains("what is asked is nowhere"))
        rig.stage.settings.layout!.row = .chips
        try barView(rig).frame.size.height = 41
        XCTAssertTrue(Oracles.askedElsewhere(rig).map(\.kind).contains("what is asked is nowhere"))

        var world = BreakerWorld()
        world.apply(.join("tests", "Run them"))
        world.apply(.join("docs", "Write them"))
        world.apply(.say(0, "All of it passes. I am done."))
        world.apply(.idle(0))
        world.apply(.ask(1, ["Which one?"], ["This", "That"]))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle)
        XCTAssertEqual(Oracles.notes(rig, world), [])
        var rows = world.rows()
        let one = rows.firstIndex { $0.name == "tests" }!, two = rows.firstIndex { $0.name == "docs" }!
        rows[one].activity = "Something nobody said"
        rows[two].question = nil
        rig.model.store.show(phase: .live, rows: rows, journal: world.journal, master: PictureTests.master, masterState: .idle)
        let found = Oracles.notes(rig, world).map(\.kind)
        for rule in ["note is not what was said last", "question not found"] {
            print("plant: \(rule)\t\(found.contains(rule) ? "found" : "NOT FOUND, others: \(found)")")
            XCTAssertTrue(found.contains(rule), "\(found)")
        }

        // Gone at work it failed, gone before it began on what it was told it ended (9f7586fc).
        var gone = BreakerWorld()
        gone.apply(.join("tests", "Run them"))
        gone.apply(.join("docs", "Write them"))
        gone.apply(.work(0, "Brewing"))
        gone.apply(.fail(0))
        gone.apply(.end(1))
        let truth = gone.rows()
        rig.model.store.show(phase: .live, rows: truth, journal: gone.journal, master: PictureTests.master, masterState: .idle)
        XCTAssertEqual(rig.model.store.rows.map(\.state).sorted(), [.failed, .ended])
        XCTAssertFalse(Oracles.notes(rig, gone).map(\.kind).contains("a gone agent shows the wrong state"))
        // Finished after that, by the journal: done, both.
        var after = gone
        after.apply(.finish(0))
        after.apply(.finish(1))
        rig.model.store.show(phase: .live, rows: after.rows(), journal: after.journal, master: PictureTests.master, masterState: .idle)
        XCTAssertEqual(rig.model.store.rows.map(\.state), [.done, .done])
        XCTAssertFalse(Oracles.notes(rig, after).map(\.kind).contains("a gone agent shows the wrong state"))
        for (name, wrong) in [("tests", RowState.done), ("docs", .done), ("docs", .failed)] {
            var rows = truth
            rows[rows.firstIndex { $0.name == name }!].state = wrong
            rig.model.store.show(phase: .live, rows: rows, journal: gone.journal, master: PictureTests.master, masterState: .idle)
            let found = Oracles.notes(rig, gone).map(\.kind)
            print("plant: a gone agent shows the wrong state (\(name) as \(wrong))\t\(found.contains("a gone agent shows the wrong state") ? "found" : "NOT FOUND, others: \(found)")")
            XCTAssertTrue(found.contains("a gone agent shows the wrong state"), "\(name) \(wrong) \(found)")
        }
    }

    /// The rules of the reader, by what it might have read.
    func testWhatIsReadIsJudged() {
        func kinds(_ read: [String], note: String = "Both red tests are about glyphs wider than one cell, so I sent it the three files. Then I ran it again.", name: String = "fitness-race", full: Bool = false) -> [String] {
            BreakerReader.judge(name: name, state: "working", note: note, isChip: false, hasNote: true, read: read, room: 200, scale: 1, isFull: full).map(\.kind)
        }
        XCTAssertEqual(kinds(["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell,", "so I sent it the three files.", "Then I ran it again."]), [])
        let cases: [(String, [String], String, String)] = [
            ("read: a name is not whole", ["fitne", "working", "Both red tests are about", "glyphs wider than one cell."], "Both red tests are about glyphs wider than one cell.", "fitness-race"),
            ("read: no state", ["fitness-race", "Both red tests are about", "glyphs wider than one cell."], "Both red tests are about glyphs wider than one cell.", "fitness-race"),
            ("read: an ellipsis", ["fitness-race", "working", "Both red tests are..."], "Both red tests are about glyphs wider than one cell.", "fitness-race"),
            ("read: a name breaks inside a word", ["fitness-race-", "backgr", "ounded", "working", "Brewing."], "Brewing.", "fitness-race-backgrounded"),
            ("read: a note is neither whole nor whole clauses", ["fitness-race", "working", "Something else entirely here"], "Both red tests are about glyphs wider than one cell, so I sent it the three files.", "fitness-race"),
            ("read: a note goes on and stops inside a clause", ["fitness-race", "working", "Both red tests are about glyphs wider than one cell,", "so I sent it"], "Both red tests are about glyphs wider than one cell, so I sent it the three files.", "fitness-race"),
            ("read: a note breaks inside a word", ["fitness-race", "working", "Both red tests are about gly", "phs wider than one cell."], "Both red tests are about glyphs wider than one cell.", "fitness-race"),
        ]
        for (rule, read, note, name) in cases {
            let found = kinds(read, note: note, name: name)
            print("plant: \(rule)\t\(found.contains(rule) ? "found" : "NOT FOUND, others: \(found)")")
            XCTAssertTrue(found.contains(rule), "\(rule): \(found)")
        }
    }

    /// The rules of the session's loop, each with what it is there for.
    func testTheRulesOfMotionFindTheirPlants() throws {
        var item = BreakerCase(seed: 4)
        item.width = 1440; item.height = 900; item.scale = 1; item.dark = true; item.solid = false; item.moreContrast = false; item.moves = true
        item.events = [.join("one", "Run it"), .join("two", "Write it"), .join("three", "Read it"), .work(0, "Reading"), .finish(1)]
        XCTAssertEqual(try BreakerFuzzTests.run(item).map(\.kind), [], "nothing is planted")
        var moved = 0
        let plants: [(String, (BreakerRig, String) -> Void)] = [
            ("card jumps over 7 pt in a frame", { rig, when in if when == "frame 20", let view = rig.cards.first?.host.superview { view.frame.origin.x += 25 } }),
            ("the foot of the pane jumps over 7 pt in a frame", { rig, when in if when == "frame 20" { rig.resize(CGSize(width: 1440, height: 820)) } }),
            ("an event costs over 250 ms", { _, when in
                guard when == "event" else { return }
                let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began < 300_000_000 { moved += 1 }
            }),
            ("never comes to rest", { rig, when in if when == "rest" { for id in rig.model.strands.ends.keys.prefix(1) { _ = id; rig.model.strands.send(Pulse(id: UInt64(moved), from: .master, to: .agent(rig.cards[0].id), kind: .question, length: 1)); moved += 1 } } }),
        ]
        // The top edge moves with the row, which no plant moves at once. By numbers.
        let pane = CGRect(x: 20, y: 300, width: 900, height: 300)
        XCTAssertNil(BreakerFuzzTests.jumps(pane, pane.offsetBy(dx: 0, dy: 6)))
        XCTAssertEqual(BreakerFuzzTests.jumps(pane, pane.offsetBy(dx: 0, dy: 8)), "top")
        XCTAssertEqual(BreakerFuzzTests.jumps(pane, CGRect(x: 20, y: 300, width: 900, height: 320)), "foot")
        for (rule, plant) in plants {
            let found = try BreakerFuzzTests.run(item, plant: plant).map(\.kind)
            print("plant: \(rule)\t\(found.contains(rule) ? "found" : "NOT FOUND, others: \(found)")")
            XCTAssertTrue(found.contains(rule), "\(rule): \(found)")
        }
    }

    /// The picture behind it all.
    func testThePictureIsJudged() throws {
        let rig = try BreakerMatrixTests.rig(CGSize(width: 1440, height: 900), 3, 1, .empty)
        defer { rig.close() }
        XCTAssertEqual(Oracles.contrast(rig, world: .some(nil)).map(\.kind), ["no picture"])
        let black = try XCTUnwrap(CGContext(
            data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        XCTAssertTrue(Oracles.contrast(rig, world: .some(black)).map(\.kind).contains("black frame"))
        XCTAssertFalse(Oracles.contrast(rig).map(\.kind).contains("black frame"))
    }

    /// The rules that are numbers alone.
    func testTheNumbersAreJudged() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 800), row = CGRect(x: 20, y: 100, width: 960, height: 200), pane = CGRect(x: 20, y: 350, width: 960, height: 300), bar = CGRect(x: 20, y: 700, width: 960, height: 60)
        func kinds(_ row: CGRect, _ pane: CGRect, _ bar: CGRect) -> [String] { Oracles.frames(row: row, pane: pane, bar: bar, in: window, hasCards: true, scale: 1).map(\.kind) }
        XCTAssertEqual(kinds(row, pane, bar), [])
        XCTAssertEqual(kinds(row.offsetBy(dx: -30, dy: 0), pane, bar), ["row off the window"])
        XCTAssertEqual(kinds(row, pane.offsetBy(dx: 60, dy: 0), bar), ["pane off the window"])
        XCTAssertEqual(kinds(row, pane, bar.offsetBy(dx: 0, dy: 60)), ["bar off the window"])
        XCTAssertEqual(kinds(row.offsetBy(dx: 0, dy: 60), pane, bar), ["row over pane"])
        XCTAssertEqual(kinds(row, pane, bar.offsetBy(dx: 0, dy: -60)), ["pane over bar"])
        XCTAssertEqual(kinds(row, CGRect(x: 20, y: 350, width: 960, height: 90), bar), ["pane under 100 pt"])
        XCTAssertEqual(kinds(row, pane, CGRect(x: 20, y: 660, width: 960, height: 420)), ["bar off the window", "bar over half the window"])
        XCTAssertEqual(kinds(CGRect(x: 20, y: 0, width: 960, height: 2000), pane, bar).contains("row too tall"), true)
    }
}
