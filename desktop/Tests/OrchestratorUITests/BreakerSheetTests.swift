import AppKit
import XCTest
@testable import OrchestratorCore
@testable import OrchestratorUI

/// The views over the orchestrator's pane: the palette, the search, the history and
/// one agent. What is drawn reads as what the view says with ample room, nothing
/// stands at the window's edge, and each rule finds a fault that is put there.
@MainActor
final class BreakerSheetTests: XCTestCase {
    enum Sheet: String, CaseIterable { case palette, search, history, detail }

    private static let sizes: [(CGSize, CGFloat)] = [
        (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 600), 1), (CGSize(width: 520, height: 800), 1.3), (CGSize(width: 1180, height: 760), 2), (CGSize(width: 1480, height: 1440), 1),
    ]

    private func rig(_ sheet: Sheet, _ size: CGSize, _ scale: CGFloat, _ dark: Bool) throws -> BreakerRig {
        let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day.prefix(5) { world.apply(.join(name, prompt)) }
        world.apply(.work(0, "Running the whole suite now"))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle)
        rig.turn(3)
        switch sheet {
        case .palette: rig.model.paletteShown = true
        case .search: rig.model.openSearch("w1:p1")
        case .history: rig.model.showsHistory = true
        case .detail: rig.model.select(rig.model.store.rows[0].id)
        }
        rig.turn(10)
        return rig
    }

    private func lines(_ rig: BreakerRig, _ scale: CGFloat = 2) throws -> [BreakerEye.Line] {
        let pixels = try XCTUnwrap(BreakerEye.ink(rig.root, dark: rig.dark, scale: scale))
        return BreakerEye.lines(pixels, dark: rig.dark)
    }

    /// Everything the view says, read where it has its room, row by row.
    private func reference(_ sheet: Sheet) throws -> String {
        let rig = try self.rig(sheet, CGSize(width: 2000, height: 1800), 1, true)
        defer { rig.close() }
        var rows: [[BreakerEye.Line]] = []
        for line in try lines(rig) {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < 9 { rows[rows.count - 1].append(line) } else { rows.append([line]) }
        }
        // Cards beside each other are read across, so their own texts are added whole.
        let cards = rig.cards.map { Oracles.texts($0.card).map(\.0).joined(separator: " ") }.joined(separator: " ")
        return cards + " " + rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }.joined(separator: " ")
    }

    /// What must be so of every sheet, from the pixels of the pane's part of the window.
    private func faults(_ rig: BreakerRig, _ known: String) throws -> [Violation] {
        var out: [Violation] = []
        let all = try lines(rig), size = rig.size
        if all.isEmpty { out.append(Violation(kind: "nothing can be read", detail: "\(size)")) }
        let pixels = try XCTUnwrap(BreakerEye.ink(rig.root, dark: rig.dark))
        for (edge, rect) in [
            ("left", CGRect(x: 0, y: 0, width: 3, height: size.height)), ("right", CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)),
            ("foot", CGRect(x: 0, y: size.height - 3, width: size.width, height: 3)),
        ] where pixels.hasInk(rect) { out.append(Violation(kind: "drawn at the \(edge) edge of the window", detail: "\(size)")) }
        func strange(_ lines: [BreakerEye.Line]) -> [BreakerEye.Line] { lines.filter { BreakerSettingsTests.strange($0.text, known) && !BreakerSettingsTests.isGhost($0, lines, known) } }
        let odd = strange(all)
        if !odd.isEmpty {
            let again = try [3, 4].map { strange(try lines(rig, $0)) }
            for line in odd where again.allSatisfy({ $0.contains { abs($0.box.midY - line.box.midY) < 8 && $0.box.insetBy(dx: -6, dy: 0).intersects(line.box) } }) {
                out.append(Violation(kind: "text over text", detail: "'\(line.text)' is no text of the view"))
            }
        }
        return out
    }

    /// Every sheet at every size in both looks.
    func testTheSheetsCanBeRead() throws {
        let known = try Dictionary(uniqueKeysWithValues: Sheet.allCases.map { ($0, try reference($0)) })
        var report = ""
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        for sheet in Sheet.allCases { for (size, scale) in Self.sizes { for dark in [true, false] {
            try autoreleasepool {
                let rig = try self.rig(sheet, size, scale, dark)
                defer { rig.close() }
                if let out { try MockupGateTests.write(try rig.picture(), "\(out)/sheet-\(sheet)-\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light").png") }
                for fault in try faults(rig, known[sheet]!) { report += "\(sheet) \(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light"): \(fault.kind): \(fault.detail)\n" }
            }
        } } }
        XCTAssertEqual(report, "")
    }

    /// Each rule finds its plant, in each sheet.
    func testEachRuleFindsItsPlant() throws {
        var unseen = ""
        let names = "Plainly written words Other things beneath"
        for sheet in Sheet.allCases {
            let known = try reference(sheet) + " " + names
            for dark in [true, false] {
                let rig = try self.rig(sheet, CGSize(width: 1440, height: 900), 1, dark)
                defer { rig.close() }
                func label(_ text: String, _ x: CGFloat, _ y: CGFloat) -> NSTextField {
                    let field = NSTextField(labelWithString: text)
                    field.font = .systemFont(ofSize: 15, weight: .semibold)
                    field.textColor = dark ? .white : .black
                    field.sizeToFit()
                    field.frame.origin = CGPoint(x: x, y: rig.root.isFlipped ? y : rig.root.bounds.height - y - field.frame.height)
                    rig.root.addSubview(field)
                    return field
                }
                func kinds() throws -> Set<String> { Set(try faults(rig, known).map(\.kind)) }
                let clean = try kinds()
                if !clean.isEmpty { unseen += "\(sheet) \(dark ? "dark" : "light"): finds \(clean) in a clean one\n" }
                let y: CGFloat = 820
                let one = label("Plainly written words", 500, y), two = label("Other things beneath", 506, y + 4)
                if try !kinds().contains("text over text") { unseen += "\(sheet) \(dark ? "dark" : "light"): text over text\n" }
                one.removeFromSuperview(); two.removeFromSuperview()
                let edge = label("At the edge", rig.size.width - 30, 300)
                if try !kinds().contains("drawn at the right edge of the window") { unseen += "\(sheet) \(dark ? "dark" : "light"): the right edge\n" }
                edge.removeFromSuperview()
                let left = label("At the edge", -4, 300)
                if try !kinds().contains("drawn at the left edge of the window") { unseen += "\(sheet) \(dark ? "dark" : "light"): the left edge\n" }
                left.removeFromSuperview()
                let foot = label("At the foot", 400, 892)
                if try !kinds().contains("drawn at the foot edge of the window") { unseen += "\(sheet) \(dark ? "dark" : "light"): the foot\n" }
                foot.removeFromSuperview()
                rig.root.subviews.forEach { $0.isHidden = true }
            }
        }
        XCTAssertEqual(unseen, "")
    }
}
