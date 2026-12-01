import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorUI

/// The reader must see a fault that is known to be there, and none where there
/// is none, or what it says is worth nothing.
@MainActor
final class BreakerReaderTests: XCTestCase {
    static let note = "Both red tests are about glyphs wider than one cell, so I sent it the three files. Then I stopped guessing."

    private func read(_ lines: [String], dark: Bool, scale: CGFloat) throws -> [String] {
        let rig = try BreakerRig(size: CGSize(width: 900, height: 600), scale: scale, dark: dark, moves: false)
        defer { rig.close() }
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { item in
                SwiftUI.Text(item.element).font(.system(size: (item.offset == 0 ? 15 : 14) * scale, weight: item.offset == 0 ? .bold : .regular))
                    .foregroundStyle(dark ? SwiftUI.Color.white : SwiftUI.Color.black).fixedSize().frame(height: 21 * scale)
            }
        }.padding(12))
        view.frame.size = view.fittingSize
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        return BreakerReader.lines(view, rig)
    }

    func testItTellsGoodCardsFromBadOnes() throws {
        let cases: [(String, [String], Bool)] = [
            ("whole", ["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell,", "so I sent it the three files.", "Then I stopped guessing."], true),
            ("a whole sentence", ["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell,", "so I sent it the three files."], true),
            ("a whole clause", ["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell"], true),
            ("half a clause", ["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell,", "so I sent it"], false),
            ("half a first clause", ["fitness-race", "working", "Both red tests", "are about"], false),
            ("an ellipsis", ["fitness-race", "working", "Both red tests are about", "glyphs…"], false),
            ("a name without its end", ["fitness-", "working", "Both red tests are about", "glyphs wider than one cell"], false),
            ("a name without its start", ["ness-race", "working", "Both red tests are about", "glyphs wider than one cell"], false),
            ("a shortened name", ["fit…ace", "working", "Both red tests are about", "glyphs wider than one cell"], false),
            ("no state", ["fitness-race", "Both red tests are about", "glyphs wider than one cell"], false),
            ("plain, to a whole word", ["fitness-race", "working", "Reading the configuration", "of the whole"], true),
            ("plain, whole", ["fitness-race", "working", "Reading the configuration", "of the whole workspace now"], true),
            ("a word broken inside", ["fitness-race", "working", "Both red tests are about gly", "phs wider than one cell"], false),
            ("a name broken inside", ["fitne", "ss-race", "working", "Both red tests are about", "glyphs wider than one cell"], false),
            ("another state", ["fitness-race", "failed", "Both red tests are about", "glyphs wider than one cell"], false),
        ]
        for (dark, scale) in [(true, 1), (false, 1), (true, 0.8), (true, 1.6)] as [(Bool, CGFloat)] {
            for (what, lines, isGood) in cases {
                let seen = try read(lines, dark: dark, scale: scale)
                let found = BreakerReader.judge(name: "fitness-race", state: "working", note: what.hasPrefix("plain") ? "Reading the configuration of the whole workspace now" : Self.note, isChip: false, hasNote: true, read: seen, room: 200 * scale, scale: scale)
                XCTAssertEqual(found.isEmpty, isGood, "\(what), \(dark ? "dark" : "light"), text \(scale): read '\(seen)', said \(found.map(\.kind))")
            }
        }
    }

    /// Where a note ends is read from its last line, whatever size it is drawn in.
    func testWhereANoteEndsIsReadFromItsLastLine() {
        let text = "WebFetch(https://example.com) Pneumonoultramicroscopic is one word. Next is one word: done"
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "is one word"), [String(text.dropLast(5)), String(text.prefix(67))])
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "Pneumonoultra").first, "WebFetch(https://example.com) Pneumonoultra")
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "not in it"), [])
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "is"), [])
    }

    /// Japanese is read where a note has it, and what ends inside it is found.
    func testWhereAJapaneseNoteEndsIsRead() {
        let text = "WebFetch(https://example.com) is one word すべてのテストが成功しました。次はドキュメントを更新します。 Then more words"
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "次はドキュメントを更新します。").first.map { $0.hasSuffix("更新します。") }, true)
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "次はドキュメント").first.map { $0.hasSuffix("ドキュメント") }, true)
        XCTAssertEqual(BreakerReader.drawnStarts(of: text, last: "Then more").first.map { $0.hasSuffix("Then more") }, true)
    }

    /// Half a first clause is right on a full card and wrong where there is room.
    /// Half a second clause is wrong on both.
    func testAnEarlyEndIsOnlyForFullCards() {
        let early = ["fitness-race", "working", "Both red tests", "are about"]
        let late = ["fitness-race", "working", "Both red tests are about", "glyphs wider than one cell,", "so I sent it"]
        for (read, full, isGood) in [(early, true, true), (early, false, false), (late, true, false), (late, false, false)] {
            let found = BreakerReader.judge(
                name: "fitness-race", state: "working", note: Self.note, isChip: false, hasNote: true, read: read, room: 200, scale: 1, isFull: full)
            XCTAssertEqual(found.isEmpty, isGood, "\(read), \(full ? "full" : "room"): \(found.map(\.kind))")
        }
    }
}
