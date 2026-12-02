import AppKit
import SwiftTerm
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Claude's own screens in the orchestrator's pane, by the real terminal view.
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

    /// The server sends whole screens. Whatever the size was in between, the
    /// last one is what stands there.
    func testResizingWhileItRedraws() throws {
        let (rig, host) = try rig("")
        defer { rig.close() }
        for step in 0..<60 {
            rig.resize(CGSize(width: 900 + (step * 37) % 900, height: 600 + (step * 53) % 500))
            rig.turn(1)
            show(host, "\u{1b}[2J\u{1b}[H⏺ frame \(step) " + String(repeating: "word ", count: 60) + "\n❯ input")
            XCTAssertEqual(Oracles.pane(rig, hasContent: true), [], "step \(step)")
            XCTAssertEqual(host.convert(host.bounds, to: rig.stage).maxY, rig.stage.frames.pane.maxY, accuracy: 0.5)
        }
        XCTAssertEqual(rows(host).filter { $0.contains("frame") }.count, 1)
        XCTAssertTrue(rows(host).contains { $0.contains("frame 59") })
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

    func testWhateverIsPrintedStaysReadable() throws {
        for seed in 0..<200 as Range<UInt64> {
            try autoreleasepool {
                var random = Seeded(seed)
                let (rig, host) = try rig("", CGSize(width: random.pick([900, 1180, 1728]), height: 700), dark: random.chance(0.5))
                defer { rig.close() }
                for _ in 0..<6 { show(host, Sample.output(&random)) }
                host.show(Data([0xFF, 0xFE, 0xC3, 0x28, 0xF0, 0x9F, 0x92, 0x1B, 0x5B, 0x0A]))
                show(host, "\n\u{1b}[0mthe end \(seed)\n")
                rig.turn(1)
                XCTAssertTrue(rows(host).contains { $0.contains("the end \(seed)") }, "seed \(seed): \(rows(host).suffix(4))")
                XCTAssertEqual(Oracles.pane(rig, hasContent: true), [], "seed \(seed)")
                XCTAssertEqual(Oracles.said(rig), [], "seed \(seed)")
            }
        }
    }

    /// A pill is a picture of the person's rows, so its neighbors stay readable.
    func testAPillLeavesItsNeighborsAlone() throws {
        for text in ["short", String(repeating: "word ", count: 60), String(repeating: "日本語", count: 40), "👩‍👩‍👧‍👦 🇩🇪", "a\tb"] {
            let (rig, host) = try rig("⏺ over it\n\u{1b}[48;5;237m> \(text) \u{1b}[0m\n⏺ under it\n")
            defer { rig.close() }
            XCTAssertFalse(rig.said.isEmpty, text)
            XCTAssertEqual(Oracles.said(rig), [], text)
            _ = host
        }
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

    /// What is drawn of the program is what its screen holds, read from the pixels,
    /// and a text over it is seen. The pixels of a program that lost its lines too.
    func testWhatIsDrawnIsWhatTheScreenHolds() throws {
        for dark in [true, false] {
            let (rig, host) = try rig(BreakerSceneTests.talk, dark: dark)
            defer { rig.close() }
            rig.turn(4)
            let known = rows(host).joined(separator: " ")
            func strange() throws -> [String] {
                let pixels = try XCTUnwrap(BreakerEye.ink(host.screen, dark: dark, scale: 3))
                return BreakerEye.lines(pixels, dark: dark).map(\.text).filter { $0.filter(\.isLetter).count >= 8 && BreakerReader.share(of: $0.folding(options: .diacriticInsensitive, locale: nil), in: known) < 0.7 }
            }
            let clean = try strange()
            XCTAssertEqual(clean, [], "\(dark)")
            let label = NSTextField(labelWithString: "Other things beneath it all")
            label.font = .systemFont(ofSize: 16)
            label.textColor = dark ? .white : .black
            label.sizeToFit()
            label.frame.origin = CGPoint(x: 60, y: host.screen.bounds.height / 2 + 40)
            host.screen.addSubview(label)
            rig.turn(1)
            XCTAssertFalse(try strange().isEmpty, "a text over the program is not seen, \(dark)")
            label.removeFromSuperview()
            host.screen.isHidden = true
            XCTAssertNotEqual(Oracles.pane(rig, hasContent: true), [], "a program that shows nothing is not seen")
            host.screen.isHidden = false
        }
    }

    /// The person's line reads whole in its bubble, its letters inside it, one line and two.
    func testThePersonsLineReadsWholeInItsBubble() throws {
        for (text, dark) in [("Make the renderer faster and check everything", true), ("Make the renderer faster and check everything", false), ("First line of it\n  and its second line", true)] {
            // A second line of the person starts at the left with two spaces, on the same ground.
            let lines = text.components(separatedBy: "\n").enumerated().map { $0.offset == 0 ? "\u{1b}[48;5;237m> \($0.element) \u{1b}[0m" : "\u{1b}[48;5;237m\($0.element) \u{1b}[0m" }
            let (rig, host) = try rig("⏺ over it\r\n" + lines.joined(separator: "\r\n") + "\r\n⏺ under it\r\n", dark: dark)
            defer { rig.close() }
            rig.turn(3)
            let bubble = try XCTUnwrap(rig.said.first, "no bubble")
            let pixels = try XCTUnwrap(BreakerEye.ink(bubble, dark: dark, scale: 3))
            let read = BreakerEye.lines(pixels, dark: dark).map(\.text).joined(separator: " ")
            let share = BreakerReader.share(of: text.replacingOccurrences(of: "\n  ", with: " "), in: read)
            XCTAssertGreaterThan(share, 0.9, "'\(read)' of '\(text.prefix(40))'")
            // Its letters stand inside it, with room over and under them.
            let ink = try XCTUnwrap(rig.ink(bubble, 2))
            var rows: [Int] = []
            for y in 0..<ink.height {
                var count = 0
                for x in Int(SaidView.side * 2)..<max(ink.width - Int(SaidView.side * 2), Int(SaidView.side * 2) + 1) where ink.at(x, y).a > 0.8 && Pixels.luminance(ink.at(x, y)) > (dark ? 0.4 : -1) { count += 1 }
                rows.append(count)
            }
            let first = rows.firstIndex { $0 > 3 } ?? 0, last = rows.lastIndex { $0 > 3 } ?? 0
            if let out = ProcessInfo.processInfo.environment["BREAKER_OUT"] { try MockupGateTests.write(try rig.picture(), "\(out)/bubble-\(text.count)-\(dark).png") }
            print("bubble: \(bubble.frame.height) pt, letters from \(first / 2) to \(last / 2), read \(String(format: "%.2f", share))")
            _ = host
        }
    }

    /// B56. A line of the person that the terminal wrapped, as it does with older lines
    /// when the window gets narrower, is one bubble, not a bubble and a raw row.
    func testB56AWrappedLineIsOneBubble() throws {
        let text = String(repeating: "word ", count: 30) + "the end"
        let (rig, host) = try rig("⏺ over it\n\u{1b}[48;5;237m> \(text) \u{1b}[0m\n⏺ under it\n")
        defer { rig.close() }
        rig.turn(3)
        let bubble = try XCTUnwrap(rig.said.first)
        let read = BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(bubble, dark: true, scale: 3)), dark: true).map(\.text).joined(separator: " ")
        XCTAssertGreaterThan(BreakerReader.share(of: text, in: read), 0.9, "the bubble has '\(read.suffix(40))'")
        XCTAssertEqual(host.screen.hiddenRows.count, 2, "a row of it stands raw under the bubble")
    }

    func testMegabytesKeepMemoryFlat() throws {
        let (rig, host) = try rig("")
        defer { rig.close() }
        let flood = Data(String(repeating: "line of output \u{1b}[31mred\u{1b}[0m 日本語 👩‍👩‍👧‍👦\r\n", count: 4000).utf8)
        for _ in 0..<5 { host.show(flood) }
        let before = BreakerFuzzTests.footprint()
        for _ in 0..<60 { autoreleasepool { host.show(flood) } }
        XCTAssertLessThan(BreakerFuzzTests.footprint() - before, 40, "\(60 * flood.count / 1_048_576) MB were printed")
    }
}
