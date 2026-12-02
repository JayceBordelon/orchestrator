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
        all += Oracles.inSight(rig) + Oracles.shortened(rig) + Oracles.lastLine(rig) + Oracles.inside(rig) + Oracles.drawn(rig) + Oracles.pane(rig, hasContent: true)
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

    /// Draws card `index` again with a row changed, and a height of its own when one is given.
    private func recard(_ rig: BreakerRig, _ index: Int, height: CGFloat? = nil, _ change: (inout AgentRow) -> Void) {
        let host = rig.cards[index].host as! NSHostingView<Staged<AgentCard>>
        let old = host.rootView.content
        var row = old.row
        change(&row)
        let card = AgentCard(model: old.model, row: row, now: old.now, width: old.width, scale: old.scale, height: height ?? old.height, form: old.form)
        host.rootView = Staged(settings: host.rootView.settings, content: card)
        host.layoutSubtreeIfNeeded()
    }

    /// A card of another's agent, idle, whose note has a short first clause and goes on for lines.
    private func madeCard(_ rig: BreakerRig, _ index: Int, height: CGFloat? = nil) {
        recard(rig, index, height: height) { row in
            row.name = "audit"; row.parentName = "lint"; row.state = .idle
            row.activity = "I ran it, then the red tests are about glyphs wider than one cell so I sent it the three files that decide."
        }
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
            Plant(rule: "read: a line starts with a hyphen") { self.label("-break words", 14, 120, in: $0.cards[1].host) },
            // Read with two dots between, it is still two texts on one place.
            Plant(rule: "read: text over text") { self.label("Other..things beneath", 12, 14, in: $0.cards[1].host) },
            Plant(rule: "read: text over text") { self.label("Other.things beneath", 12, 14, in: $0.cards[1].host) },
            // On a card with an 'agent of' line, the rules of the note judge the note:
            // its later lines hidden under a box, and no room left for it at all.
            Plant(rule: "a note stops inside a clause") { rig in
                // Room for one line of the note, so the card shows its first clause, and
                // under it the next words are drawn: what is seen stops inside a clause.
                let inset = AgentCard.inset(rig.cards[1].card.width, 1)
                let tall = inset.top + inset.bottom + Lines.lineHeight(.title) + Lines.lineHeight(.body) + 2 * Lines.lineHeight(.small) + 2
                self.recard(rig, 1, height: tall) { row in
                    row.name = "audit"; row.parentName = "lint"; row.state = .idle
                    row.activity = "I ran it, then the red tests are about glyphs wider than one cell so I sent it the three files."
                }
                let host = rig.cards[1].host
                let pixels = try XCTUnwrap(rig.ink(host, 1))
                var bands: [ClosedRange<Int>] = [], from: Int?
                for y in 0..<pixels.height {
                    let isInk = pixels.hasInk(CGRect(x: 8, y: CGFloat(y), width: host.bounds.width - 16, height: 1))
                    if isInk, from == nil { from = y }
                    if !isInk, let at = from { bands.append(at...(y - 1)); from = nil }
                }
                // The name, the state, whose agent it is, then the note.
                let note = try XCTUnwrap(bands.count >= 4 ? bands[3] : nil, "bands \(bands)")
                self.label("then the red", inset.leading, CGFloat(note.upperBound + 6), in: host, color: NSColor(white: 0.75, alpha: 1), size: 14)
            },
            Plant(rule: "a card has no room for its note") { self.madeCard($0, 1, height: 60) },
            // At rest, a card laid out for the height it has (as B66 lays out one on its
            // way) and too low for its note is still found.
            Plant(rule: "a card has no room for its note") { rig in
                self.madeCard(rig, 1, height: 60)
                rig.cards[1].host.superview!.frame.size.height = 60
                rig.cards[1].host.frame.size.height = 60
            },
            // A short last line ('4,') that is not drawn: the reader can not see it is
            // gone, the ink that ends a line short does.
            Plant(rule: "a card's line is drawn outside its card") { rig in
                // The card clips its last line through the middle, as while it grows.
                let (bottom, last, _) = Oracles.laidOut(rig.cards[1])
                rig.cards[1].host.superview!.frame.size.height = bottom - last / 2
            },
            Plant(rule: "a card's last line is not drawn") { rig in
                self.recard(rig, 1) { row in row.name = "audit"; row.parentName = nil; row.state = .idle; row.activity = "error: could not parse session.json at line 4," }
                rig.cards[1].host.frame.size.height -= Lines.lineHeight(.small) * rig.cards[1].card.scale
            },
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
        func kinds(_ read: [String], note: String = "Both red tests are about glyphs wider than one cell, so I sent it the three files. Then I ran it again.", name: String = "fitness-race", full: Bool = false, room: CGFloat = 200, made: String = "") -> [String] {
            BreakerReader.judge(name: name, state: "working", note: note, isChip: false, hasNote: true, read: read, room: room, scale: 1, isFull: full, made: made).map(\.kind)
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

        // What the mend lets pass, each beside the fault it must still find.
        XCTAssertEqual(BreakerReader.ellipses("long-nam.g-name", "long-name-long-name. Ended."), "long-nam…g-name")
        XCTAssertEqual(BreakerReader.ellipses("Read(board.rs)? nam..ng", "Read(board.rs)?"), "Read(board.rs)? nam…ng")
        // A name of one letter over and over is not judged, one of two letters is.
        let ns = String(repeating: "n", count: 20), nas = String(repeating: "na", count: 10)
        XCTAssertEqual(kinds([String(ns.prefix(11)) + "a", "naaaaaaa", "working", "Brewing."], note: "Brewing.", name: ns), [])
        XCTAssertTrue(kinds(["nanan", "working", "Brewing."], note: "Brewing.", name: nas).contains("read: a name is not whole"))
        print("plant: read: a name is not whole, of two letters\tfound")
        // A path wider than the card may be cut after a slash at the foot of a full card,
        // and nowhere else.
        let path = "Reading /Users/someone/Library/Application Support/Very Long Folder/config.json?"
        let cut = ["docs", "working", "Reading", "/Users/", "someone/", "Library/"]
        XCTAssertTrue(kinds(cut, note: path, name: "docs", full: false, room: 72).contains("read: a note goes on and stops inside a clause"))
        print("plant: read: a note goes on and stops inside a clause, at a slash with room left\tfound")
        // B57: on a full card the path fills its last line before it is cut.
        let filled = BreakerReader.width("Library/", 14, bold: false) + 2, roomy = filled + 40
        XCTAssertEqual(kinds(cut, note: path, name: "docs", full: true, room: filled).filter { $0.contains("cut") || $0.contains("clause") }, [])
        XCTAssertTrue(kinds(cut, note: path, name: "docs", full: true, room: roomy).contains("read: a long word is cut with room left on its line"))
        print("plant: read: a long word is cut with room left on its line\tfound")
        // A cut of no letters ('--') or of two ('Re') is not told from a line that
        // merely ends in them: a note read whole is no cut (seeds 118 and 2191).
        let flag = "--dangerously-skip-permissions --model claude-opus-5-5"
        XCTAssertEqual(kinds(["claude", "working", "--dangerously-", "skip-permissions", "--model", "claude-opus-5-5"], note: flag, name: "claude", full: true, room: 100).filter { $0.contains("cut") }, [])
        let read = "Read(src/client/shell/board.rs) Implementing the authentication middleware?"
        XCTAssertEqual(kinds(["claude", "working", "Read(src/client/", "shell/board.rs)", "Implementing the", "authentication", "middleware?"], note: read, name: "claude", full: true, room: 110).filter { $0.contains("cut") }, [])
        // A note that says a path twice ends at the second 'Very Long', not at a cut of
        // the address between them that ends alike (seed 768).
        let twice = "Reading /Users/someone/Library/Application Support/Very Long Folder/config.json https://example.com/a/very/long/path?with=query&and=more#fragment Reading /Users/someone/Library/Application Support/Very Long Folder/config.json"
        XCTAssertEqual(kinds(["audit", "working", "Reading", "/Users/someone/Library/", "Application Support/Very Long", "Folder/config.json", "https://example.com/a/very/long/", "path?with=query&and=more#", "fragment Reading", "/Users/someone/Library/", "Application Support/Very Long"], note: twice, name: "audit", full: true, room: 190).filter { $0.contains("cut") }, [])
        // And the same flag cut early with room left is still found.
        let narrow = BreakerReader.width("--dangerously-skip-permissions", 11, bold: false) - 1
        XCTAssertTrue(kinds(["claude", "working", "--dangerously-", "skip-perm"], note: flag, name: "claude", full: true, room: narrow).contains("read: a long word is cut with room left on its line"))
        print("plant: read: a long word is cut with room left on its line, a flag cut early\tfound")
        // Cut at a letter where its last line is full, it is right on a full card only.
        let atLetter = ["docs", "working", "Reading", "/Users/", "someone/", "Library/Appl"], full = BreakerReader.width("Library/Appl", 14, bold: false) + 2
        XCTAssertEqual(kinds(atLetter, note: path, name: "docs", full: true, room: full).filter { $0.contains("cut") || $0.contains("clause") }, [])
        XCTAssertTrue(kinds(atLetter, note: path, name: "docs", full: false, room: full).contains("read: a note goes on and stops inside a clause"))
        // A note gives way to whose agent it is on a full card, not on one with room.
        let made = ["claude", "working", "agent of", "investigate-", "intermittent-", "websocket-"]
        XCTAssertFalse(kinds(made, note: "x. Not moved for 15 min.", name: "claude", full: true, made: "agent of investigate-intermittent-websocket").contains("read: a note is neither whole nor whole clauses"))
        XCTAssertTrue(kinds(made, note: "x. Not moved for 15 min.", name: "claude", full: false, made: "agent of investigate-intermittent-websocket").contains("read: a note is neither whole nor whole clauses"))
        print("plant: read: a note is neither whole nor whole clauses, with an 'agent of' line and room\tfound")
    }

    /// The texts of a card are taken by name: a new line can not shift one into
    /// the place of another (as the 'agent of' line once did, in 671aa9e6).
    func testTheTextsOfACardAreTakenByName() throws {
        var row = AgentRow(id: "a1", name: "audit", task: "Run the whole suite.", state: .idle, since: PictureTests.now)
        row.parentName = "lint"; row.activity = "I ran it."
        let card = AgentCard(model: try BreakerRigless.model(), row: row, width: 600, scale: 1)
        let named = Oracles.named(card)
        XCTAssertEqual(named[.name]?.0, "audit")
        XCTAssertEqual(named[.made]?.0, "agent of lint")
        XCTAssertEqual(named[.task]?.0, "Run the whole suite.")
        XCTAssertEqual(named[.note]?.0, "I ran it.")
        XCTAssertEqual(Oracles.texts(card).map(\.0), Oracles.Part.allCases.compactMap { named[$0]?.0 })
        XCTAssertEqual(Set(named.keys), Set(Oracles.Part.allCases), "every text a card draws has a name")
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

    /// While the row opens, only a card laid out for the height it has now, or up to one
    /// 7 pt step below it, may wait for its note. One laid out above its frame, or more
    /// than a step below, is found on the way too.
    func testANoteWaitsOnlyForTheCardsOwnHeight() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: true, screen: BreakerSceneTests.wide)
        defer { rig.close() }
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
        world.apply(.say(0, "Started."))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .working)
        rig.turn(4)
        for _ in 0..<24 { _ = rig.frame() }
        rig.turn(4)
        try XCTSkipUnless(rig.stage.rowWaitsFor == "motion", "the row is at rest after 24 frames")
        let card = try XCTUnwrap(rig.cards.indices.first { rig.cards[$0].card.form == .cards })
        func found() -> Bool { Oracles.shortened(rig).contains { $0.kind == "a card has no room for its note" } }
        // Laid out above its frame.
        XCTAssertLessThan(rig.cards[card].frame.height, 59)
        madeCard(rig, card, height: 60)
        XCTAssertTrue(found(), "above: \(rig.cards[card].frame)")
        // Laid out 40 pt in a frame a step and 3 pt higher, then within a step.
        let around = try XCTUnwrap(rig.cards[card].host.superview)
        madeCard(rig, card, height: 40)
        around.frame.size.height = 40 + 7 + 3
        XCTAssertEqual(rig.stage.rowWaitsFor, "motion")
        XCTAssertTrue(found(), "more than a step below: \(rig.cards[card].frame)")
        around.frame.size.height = 40 + 7
        XCTAssertFalse(found(), "within a step: \(rig.cards[card].frame)")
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
