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
            Plant(rule: "a card in sight leaves the row", agents: 10) { rig in try self.around(rig, 9).frame.origin.x += 12 },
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
