import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The rules of the matrix of cells see a fault that is put there. A rule that finds
/// nothing in a planted fault proves nothing where it finds nothing.
@MainActor
final class PlantedTests: XCTestCase {
    private func found(_ plant: (BreakerRig) throws -> Void) rethrows -> [String] {
        let rig = try! BreakerMatrixTests.rig(CGSize(width: 1440, height: 900), 6, 1, .empty)
        defer { rig.close() }
        try plant(rig)
        let all = Oracles.places(rig).filter { $0.kind != "pane under 100 pt" } + Oracles.field(rig) + Oracles.words(rig) + Oracles.cardInk(rig)
            + Oracles.askedElsewhere(rig) + Oracles.form(rig)
        return Array(Set(all.map(\.kind))).sorted()
    }

    func testEachRuleSeesItsPlantedFault() throws {
        XCTAssertEqual(found { _ in }, [], "nothing is planted, nothing is found")
        func label(_ text: String, _ frame: NSRect, in view: NSView) {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 15)
            field.textColor = .white
            field.frame = frame
            view.addSubview(field)
        }
        let plants: [(String, (BreakerRig) throws -> Void)] = [
            ("a card over its neighbor", { rig in
                let host = try XCTUnwrap(rig.cards[1].host.superview)
                host.frame = host.frame.offsetBy(dx: -60, dy: 0)
            }),
            ("a card lower than the row", { rig in
                let host = try XCTUnwrap(rig.cards[2].host.superview)
                host.frame = host.frame.offsetBy(dx: 0, dy: 90)
            }),
            ("text over a card's text", { rig in
                let host = rig.cards[1].host
                label("This stands over it", NSRect(x: 12, y: 14, width: 140, height: 20), in: host)
            }),
            ("text at a card's edge", { rig in
                let host = rig.cards[1].host
                label("This goes out of it at the side", NSRect(x: host.bounds.width - 60, y: 60, width: 240, height: 20), in: host)
            }),
            ("text at a card's foot", { rig in
                let host = rig.cards[1].host
                label("This is cut", NSRect(x: 14, y: host.isFlipped ? host.bounds.height - 9 : -9, width: 100, height: 20), in: host)
            }),
            ("the field out of its bar", { rig in
                let field = try XCTUnwrap(rig.model.messageText?.enclosingScrollView)
                field.frame = field.frame.offsetBy(dx: 0, dy: -90)
            }),
            ("the terminal off its pane", { rig in
                let host = try XCTUnwrap(rig.terminal)
                host.frame = host.frame.offsetBy(dx: 0, dy: -120)
            }),
        ]
        // The rules of the matrix do not see these two. The terminal is judged by
        // another rule, below, and text over text by the reader of drawn pixels alone.
        let unseen: Set<String> = ["text over a card's text", "the terminal off its pane"]
        for (what, plant) in plants {
            let kinds = try found(plant)
            print("planted \(what): \(kinds.isEmpty ? "NOT SEEN" : kinds.joined(separator: ", "))")
            XCTAssertEqual(kinds.isEmpty, unseen.contains(what), what)
        }
    }

    /// The other rule sees the terminal.
    func testTheRuleForTheTerminalSeesIt() throws {
        let rig = try BreakerMatrixTests.rig(CGSize(width: 1440, height: 900), 6, 1, .empty)
        defer { rig.close() }
        XCTAssertEqual(Oracles.pane(rig, hasContent: true), [])
        let host = try XCTUnwrap(rig.terminal)
        host.frame = host.frame.offsetBy(dx: 0, dy: -120)
        XCTAssertNotEqual(Oracles.pane(rig, hasContent: true), [])
    }
}
