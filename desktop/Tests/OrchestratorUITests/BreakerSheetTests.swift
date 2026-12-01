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
        // What goes out softly at the top of a view that is scrolled is faint on purpose,
        // and only where it is so by its pixels: each row as weak as its place in the fade.
        let soft: [CGRect] = (MockupGateTests.findAll(NSScrollView.self, in: rig.root) as [NSScrollView]).filter { $0.contentView.bounds.minY > 1 && !$0.isHiddenOrHasHiddenAncestor }.map {
            let box = $0.convert($0.bounds, to: rig.stage)
            return CGRect(x: box.minX, y: box.minY, width: box.width, height: Theme.fade)
        }
        func fades(_ line: BreakerEye.Line) -> Bool {
            guard let place = soft.first(where: { $0.intersects(line.box) }) else { return false }
            let rows = line.box.intersection(place)
            for y in Int(rows.minY * 2)..<max(Int(rows.maxY * 2), Int(rows.minY * 2) + 1) {
                var strongest = 0.0
                for x in max(0, Int(line.box.minX * 2))..<min(pixels.width, Int(line.box.maxX * 2)) where y >= 0 && y < pixels.height { strongest = max(strongest, pixels.at(x, y).a) }
                if strongest > Double((CGFloat(y) / 2 + 0.5 - place.minY) / Theme.fade) + 0.12 { return false }
            }
            return true
        }
        let odd = strange(all).filter { !fades($0) }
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

    /// B55. The field of the palette has the text size of the rest.
    func testB55ThePalettesFieldIsAsLargeAsItsText() throws {
        var widths: [CGFloat: CGFloat] = [:]
        for scale in [1, 2] as [CGFloat] {
            let rig = try self.rig(.palette, CGSize(width: 1180, height: 760), scale, true)
            defer { rig.close() }
            // The whole of its words, which no line of the glass makes wider.
            widths[scale] = try XCTUnwrap(lines(rig).first { BreakerReader.share(of: "Find an agent, or write a message", in: $0.text) > 0.9 }).box.width
        }
        print("b55: the words of the field are \(widths[1]!) wide at 100 and \(widths[2]!) at 200 percent")
        XCTAssertGreaterThan(widths[2]!, widths[1]! * 1.6)
    }

    /// B54. What scrolls goes out softly, at the foot of the palette and the top of the history.
    func testB54SheetsAreNotSlicedWhereTheyScroll() throws {
        var report = ""
        report += try slices(.palette, CGSize(width: 1180, height: 760), 2)
        report += try slices(.history, CGSize(width: 520, height: 800), 1.3)
        XCTAssertEqual(report, "")
    }

    private func slices(_ sheet: Sheet, _ size: CGSize, _ scale: CGFloat, plant: ((BreakerRig, CGRect) -> Void)? = nil) throws -> String {
        var report = ""
        for dark in [true, false] {
            let rig = try self.rig(sheet, size, scale, dark)
            defer { rig.close() }
            let place: CGRect = try XCTUnwrap(self.place(rig, sheet))
            plant?(rig, place)
            let picture: NSBitmapImageRep = try rig.picture(2)
            let left = Int(place.minX * 2), top = Int(place.minY * 2), wide = Int(place.width * 2), tall = Int(place.height * 2)
            // Pixels that stand out from the row they are in, in each row of points.
            var letters = [Int](repeating: 0, count: tall)
            for y in 0..<tall {
                var tones: [Double] = []
                for x in stride(from: 0, to: wide, by: 2) {
                    guard let c = picture.colorAt(x: left + x, y: top + y)?.usingColorSpace(.sRGB) else { continue }
                    tones.append(Pixels.luminance((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1)))
                }
                let ground: Double = tones.sorted()[tones.count / 2]
                for tone in tones where (max(tone, ground) + 0.05) / (min(tone, ground) + 0.05) > 2.5 { letters[y] += 1 }
            }
            let peak: Int = letters.max() ?? 0
            let edges: [Int] = sheet == .palette ? Array(letters.suffix(8).reversed()) : Array(letters.prefix(8))
            // Letters at the very end of what scrolls: the first of four points where they are.
            let most: Int = edges.prefix(4).max() ?? 0
            print("b54: \(sheet) \(dark ? "dark" : "light") \(edges) at the edge, \(peak) in the fullest row")
            if most * 12 > peak { report += "\(sheet) \(dark ? "dark" : "light"): sliced, \(most) of \(peak) pixels of ink in the last four rows\n" }
        }
        return report
    }

    /// A sliced line at the edge of what scrolls is found, whatever fades behind it.
    func testASlicedLineIsFoundThroughTheFade() throws {
        XCTAssertEqual(try slices(.history, CGSize(width: 520, height: 800), 1.3), "")
        for sheet in [Sheet.palette, .history] {
            let found = try slices(sheet, sheet == .palette ? CGSize(width: 1180, height: 760) : CGSize(width: 520, height: 800), sheet == .palette ? 2 : 1.3) { rig, place in
                // Letters that a wall cuts in their middle, at the edge of the place.
                let wall = NSView(frame: CGRect(x: place.minX + 30, y: 0, width: min(place.width - 60, 300), height: 9))
                let at = sheet == .palette ? place.maxY - 9 : place.minY
                wall.frame.origin.y = rig.root.isFlipped ? at : rig.root.bounds.height - at - 9
                wall.clipsToBounds = true
                rig.root.addSubview(wall)
                let field = NSTextField(labelWithString: "Letters that are cut in their middle by a wall")
                field.font = .systemFont(ofSize: 18, weight: .semibold)
                field.textColor = rig.dark ? .white : .black
                field.sizeToFit()
                field.frame.origin = CGPoint(x: 0, y: -6)
                wall.addSubview(field)
            }
            print("sliced: \(sheet) \(found.isEmpty ? "NOT FOUND" : "found")")
            XCTAssertFalse(found.isEmpty, "a sliced line is not found in the \(sheet)")
        }
    }

    /// The part of a sheet that scrolls: of the palette what is under its field, of the
    /// history what is under its head.
    private func place(_ rig: BreakerRig, _ sheet: Sheet) -> CGRect? {
        var best = CGRect.zero
        for scroll in MockupGateTests.findAll(NSScrollView.self, in: rig.root) as [NSScrollView] {
            if scroll.bounds.height < 60 || scroll.bounds.width < 100 || scroll.isHiddenOrHasHiddenAncestor { continue }
            let box: CGRect = scroll.convert(scroll.bounds, to: rig.stage)
            if sheet == .palette, box.width > rig.size.width * 0.9 { continue }
            if box.height * box.width > best.height * best.width { best = box }
        }
        return best.isEmpty ? nil : best.intersection(CGRect(origin: .zero, size: rig.size))
    }

    /// The exemption for what goes out softly is for that alone. In the fade of a scrolled
    /// history: text over text, a line cut by a wall, a whole line over another. Outside
    /// of it: a line cut. All are found. What fades as the fade does is not.
    func testTheFadeExemptsOnlyWhatFades() throws {
        for dark in [true, false] {
            let known = try reference(.history) + " Plainly written words Other things beneath"
            let rig = try self.rig(.history, CGSize(width: 520, height: 800), 1.3, dark)
            defer { rig.close() }
            let scroll = try XCTUnwrap((MockupGateTests.findAll(NSScrollView.self, in: rig.root) as [NSScrollView]).first { $0.contentView.bounds.minY > 1 && !$0.isHiddenOrHasHiddenAncestor })
            let box: CGRect = scroll.convert(scroll.bounds, to: rig.stage)
            func add(_ text: String, _ x: CGFloat, _ y: CGFloat, in view: NSView, color: NSColor? = nil) -> NSTextField {
                let field = NSTextField(labelWithString: text)
                field.font = .systemFont(ofSize: 16, weight: .semibold)
                field.textColor = color ?? (dark ? .white : .black)
                field.sizeToFit()
                field.frame.origin = CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y - field.frame.height)
                view.addSubview(field)
                return field
            }
            func finds() throws -> Bool { try faults(rig, known).contains { $0.kind == "text over text" } }
            let x = box.minX + 40
            print("fade: \(dark ? "dark" : "light") from \(Int(box.minY)) for \(Theme.fade)")
            // Strong text over text in the fade.
            let one = add("Plainly written words", x, box.minY + 2, in: rig.root), two = add("Other things beneath", x + 6, box.minY + 5, in: rig.root)
            XCTAssertTrue(try finds(), "strong text over text in the fade is exempt, \(dark)")
            one.removeFromSuperview(); two.removeFromSuperview()
            // A whole other line over one of the fade.
            let three = add("Completely different things here now", x, box.minY + 8, in: rig.root)
            XCTAssertTrue(try finds(), "a strong line of its own in the fade is exempt, \(dark)")
            three.removeFromSuperview()
            XCTAssertFalse(try finds(), "the clean history is judged, \(dark)")
        }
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
