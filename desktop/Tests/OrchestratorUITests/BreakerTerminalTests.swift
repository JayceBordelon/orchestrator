import AppKit
import SwiftTerm
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Claude's own screens in a terminal view, as an agent's shows behind Show terminal.
@MainActor
final class BreakerTerminalTests: XCTestCase {
    private func rig(_ screen: String, _ size: CGSize = CGSize(width: 1180, height: 800), dark: Bool = true) throws -> (BreakerRig, TerminalHost) {
        let rig = try BreakerRig(size: size, scale: 1, dark: dark, moves: false, screen: screen)
        rig.turn(3)
        return (rig, try XCTUnwrap(rig.terminal))
    }

    private func show(_ host: TerminalHost, _ text: String) { host.show(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)) }

    private func rows(_ host: TerminalHost) -> [String] {
        let terminal = host.screen.getTerminal()
        return (0..<terminal.rows).map { row in
            terminal.getLine(row: row)?.translateToString(trimRight: true, characterProvider: { terminal.getCharacter(for: $0) }) ?? ""
        }
    }

    func testTheAlternateScreenGivesTheOldOneBack() throws {
        let (rig, host) = try rig("⏺ before\nsecond\n")
        defer { rig.close() }
        let before = rows(host)
        show(host, "\u{1b}[?1049h\u{1b}[2J\u{1b}[H/config  a picker over all")
        XCTAssertTrue(rows(host).joined().contains("a picker"))
        XCTAssertTrue(try XCTUnwrap(rig.ink(host.screen)).hasInk(host.screen.bounds))
        show(host, "\u{1b}[?1049l")
        XCTAssertEqual(rows(host), before)
    }

    func testAWrappedLineIsOneLineWhenCopied() throws {
        let long = (0..<60).map { "word\($0)" }.joined(separator: " ")
        let (rig, host) = try rig(long + "\nnext\n")
        defer { rig.close() }
        host.screen.selectAll()
        let text = try XCTUnwrap(host.screen.getSelection())
        XCTAssertTrue(text.contains(long), "a wrapped line is broken in the copy: \(text.prefix(300))")
    }

    func testCursorShapesAreShownInTheScreen() throws {
        let (rig, host) = try rig("❯ typed")
        defer { rig.close() }
        for style in 0...6 {
            show(host, "\u{1b}[\(style) q\u{1b}[?25h")
            rig.turn(1)
            let caret = host.screen.subviews.first { String(describing: type(of: $0)).contains("Caret") }
            XCTAssertNotNil(caret, "style \(style) has no cursor")
            if let caret { XCTAssertTrue(host.screen.bounds.insetBy(dx: -1, dy: -1).contains(caret.frame), "style \(style): \(caret.frame)") }
        }
        show(host, "\u{1b}[?25l")
        rig.turn(1)
        XCTAssertNil(host.screen.subviews.first { String(describing: type(of: $0)).contains("Caret") && !$0.isHidden }, "a hidden cursor shows")
    }

    /// Claude's empty input line is left out while it is empty and the keys are
    /// not its own. Nothing else goes with it.
    func testTheEmptyInputLineIsHiddenAndShown() throws {
        let rule = String(repeating: "─", count: 80)
        func screen(_ input: String, _ foot: String = "  ? for shortcuts") -> String {
            "\u{1b}[2J\u{1b}[H⏺ what it said\n\n\(rule)\n❯ \(input)\n\(rule)\n\(foot)"
        }
        let (rig, host) = try rig("")
        defer { rig.close() }
        show(host, screen(""))
        let hidden = host.screen.hiddenRows
        XCTAssertFalse(hidden.isEmpty, "the empty input shows twice")
        XCTAssertFalse(hidden.contains(0), "what it said is hidden")
        show(host, screen("typed by hand"))
        XCTAssertFalse(host.screen.hiddenRows.contains(3), "typed text is hidden")
        show(host, screen(""))
        XCTAssertEqual(host.screen.hiddenRows, hidden)
        rig.model.toggleTerminalKeys()
        XCTAssertTrue(host.screen.hiddenRows.isEmpty, "the keys are its own and its input is hidden")
        rig.model.toggleTerminalKeys()
        XCTAssertEqual(host.screen.hiddenRows, hidden)
        // A table and a quote of the person are no input.
        show(host, "\u{1b}[2J\u{1b}[H\(rule)\n❯ 1. Yes\n  2. No\n\(rule)\n⏺ end")
        XCTAssertFalse(host.screen.hiddenRows.contains(1), "an option is hidden")
        XCTAssertFalse(host.screen.hiddenRows.contains(4))
    }

}
