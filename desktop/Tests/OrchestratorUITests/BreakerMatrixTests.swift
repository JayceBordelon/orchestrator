import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Every window on every screen. `BREAKER_OUT=dir` for pictures and lists,
/// `BREAKER_MATRIX=all` for every text size, number of agents and bar.
@MainActor
final class BreakerMatrixTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    private func barHeight(_ bar: BreakerMatrix.Bar, _ scale: CGFloat, _ width: CGFloat) -> CGFloat {
        let field: CGFloat = max(53, 23 * scale + 30)
        return switch bar {
        case .empty: field
        case .asks: field + 22.5 * scale * (width < 700 ? 2 : 1) + 8
        case .queue: field + 6 * 33 * scale
        case .long: 180 * max(scale, 1)
        }
    }

    static func names(_ agents: Int) -> [String] { (0..<agents).map { BreakerSceneTests.day[$0 % 10].0 + ($0 < 10 ? "" : "-\($0)") } }

    /// What the texts of the cards need, broken as the app breaks them.
    static var known: [String: CGSize] = [:]
    static func need(_ agents: Int, _ asks: Int, _ scale: CGFloat) -> (LayoutProposal.Row, CGFloat) -> CGSize {
        { row, width in
            let key = "\(agents) \(asks) \(scale) \(row) \(Int(width))"
            if let found = known[key] { return found }
            let title = TextStyle.title.nsFont(scale), body = TextStyle.body.nsFont(scale), small = TextStyle.small.nsFont(scale)
            func wide(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
            var size = CGSize(width: 0, height: row == .chips ? max(LayoutProposal.targets, 18 * scale + 12) : 122 * max(scale, 1))
            if row == .small { size.height = 0 }
            for (index, name) in names(agents).enumerated() {
                let asking = asks > 0 && index == agents - 1
                if row == .chips {
                    size.width = max(size.width, wide(name, title) + 34)
                    continue
                }
                let state = asking ? "needs you" : "working"
                let note = row == .cards ? (asking ? "Run the whole suite now?" : "Reading the configuration") : ""
                for (text, font) in [(name, title), (state, body), (note, small)] {
                    for word in Fit.parts(text) { size.width = max(size.width, wide(word + "-", font) + 24) }
                }
                guard width < 9000 else { continue }
                let lines = Lines.broken(name, font: title, room: width - 24).count + Lines.broken(state, font: body, room: width - 24).count
                let notes = Lines.broken(note, font: small, room: width - 24).count
                size.height = max(size.height, (CGFloat(lines) * 22.5 + CGFloat(notes) * 21) * scale + 26)
            }
            size.width = max(size.width, row == .chips ? 76 : 88).rounded(.up)
            known[key] = size
            return size
        }
    }

    /// The proposal keeps every rule on every cell, before it is built.
    func testTheProposalHoldsOnEveryCell() throws {
        var faults: [String: (count: Int, first: String)] = [:], count = 0
        let cells = BreakerMatrix.cells(least: LayoutProposal.least)
        var kinds: [String: Int] = [:], excepted = 0, widest = ""
        for (cell, name) in cells {
            for agents in BreakerMatrix.agents { for scale in BreakerMatrix.scales { for bar in BreakerMatrix.Bar.allCases {
                // The window is never smaller than is enforced for its text.
                let least = LayoutProposal.least(scale)
                let size = CGSize(width: max(CGFloat(cell.width), least.width), height: max(CGFloat(cell.height), least.height))
                let asks = bar == .asks && agents > 0 ? 1 : 0
                let layout = LayoutProposal(size: size, agents: agents, asks: asks, scale: scale, bar: barHeight(bar, scale, size.width), need: Self.need(agents, asks, scale))
                count += 1
                if size.width < LayoutProposal.wide, max(layout.text.minX, size.width - layout.text.maxX) > size.width / 3 { excepted += 1; widest = "\(name) \(size), text \(scale), \(layout.fontSize) pt" }
                if agents > 0 { kinds["\(layout.kind.rawValue), \(layout.row)", default: 0] += 1 }
                var broken = layout.broken(size: size, agents: agents, asks: asks)
                if layout.row < .strip, agents > 0 {
                    let words = Self.need(agents, asks, scale)(layout.row, layout.cardWidth)
                    if words.height > layout.rowFrame.height + 0.5 || words.width > layout.cardWidth + 0.5 { broken.append("words leave a card") }
                }
                for fault in broken {
                    let kind = fault.filter { !$0.isNumber }
                    let first = "\(name) \(cell.width)x\(cell.height), \(agents) agents, text \(scale), \(bar): \(fault)"
                    faults[kind] = (faults[kind, default: (0, first)].count + 1, faults[kind]?.first ?? first)
                }
            } } }
        }
        print("matrix: \(cells.count) sizes, \(count) cells, layouts \(kinds.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" })")
        print("matrix: \(excepted) cells have the text in the middle and still a band over a third, such as \(widest)")
        for (_, fault) in faults { print("matrix: proposal: \(fault.count) times, first \(fault.first)") }
        XCTAssertTrue(faults.isEmpty)
    }

    private func layout(_ size: CGSize, _ agents: Int, _ scale: CGFloat, _ bar: BreakerMatrix.Bar, after last: LayoutProposal? = nil) -> LayoutProposal {
        let asks = bar == .asks && agents > 0 ? 1 : 0
        return LayoutProposal(
            size: size, agents: agents, asks: asks, scale: scale, bar: barHeight(bar, scale, size.width), after: last, need: Self.need(agents, asks, scale))
    }

    /// Sizing a window up and down, a point at a time, over every switch: each
    /// rule holds all the way, whatever was before.
    func testEveryRuleHoldsThroughEverySwitch() {
        var faults: [String: String] = [:], switches = 0
        for agents in [1, 3, 7, 10, 25] { for scale in BreakerMatrix.scales { for bar in [BreakerMatrix.Bar.empty, .asks, .queue] {
            let least = LayoutProposal.least(scale)
            for across in [true, false] {
                let from = Int(across ? least.width : least.height), to = across ? 2500 : 1500
                for fixed in across ? [least.height, 500, 600, 900, 1440] : [least.width, 520, 735, 1024, 1440] {
                    var last: LayoutProposal?
                    for step in Array(from...to) + Array((from...to).reversed()) {
                        let size = across ? CGSize(width: CGFloat(step), height: max(fixed, least.height)) : CGSize(width: max(fixed, least.width), height: CGFloat(step))
                        let now = layout(size, agents, scale, bar, after: last)
                        if let last, last.row != now.row || last.kind != now.kind { switches += 1 }
                        for fault in now.broken(size: size, agents: agents, asks: bar == .asks ? 1 : 0) {
                            faults[fault.filter { !$0.isNumber }] = "\(size), \(agents) agents, text \(scale), \(bar): \(fault)"
                        }
                        if now.row < .strip {
                            let words = Self.need(agents, bar == .asks ? 1 : 0, scale)(now.row, now.cardWidth)
                            if words.height > now.rowFrame.height + 0.5 || words.width > now.cardWidth + 0.5 { faults["words leave a card"] = "\(size) \(agents) \(scale) \(bar)" }
                        }
                        last = now
                    }
                }
            }
        } } }
        print("switches: \(switches) passed")
        XCTAssertGreaterThan(switches, 100, "nothing switched, so nothing is proven")
        XCTAssertEqual(faults, [:])
    }

    /// A hand that trembles by up to eleven points never makes it switch twice.
    func testATremblingHandSwitchesOnceAtMost() {
        var faults: [String] = [], places = 0
        for agents in [3, 10, 25] { for scale in [CGFloat(1), 1.6, 2] { for across in [true, false] {
            let least = LayoutProposal.least(scale)
            for fixed in across ? [CGFloat(500), 700, 900] : [CGFloat(600), 1000, 1440] {
                func size(_ at: CGFloat) -> CGSize { across ? CGSize(width: at, height: max(fixed, least.height)) : CGSize(width: max(fixed, least.width), height: at) }
                var before: LayoutProposal?
                for at in stride(from: across ? least.width : least.height, through: 1500, by: 1) {
                    let now = layout(size(at), agents, scale, .empty, after: before)
                    defer { before = now }
                    guard let last = before, last.row != now.row || last.kind != now.kind || last.fontSize != now.fontSize else { continue }
                    places += 1
                    var state = now, changes: [String: Int] = [:]
                    for index in 0..<40 {
                        let tremble = CGFloat([0, -11, 4, 11, -7, 9, -3, -11, 11, 2][index % 10])
                        let next = layout(size(max(at + tremble, across ? least.width : least.height)), agents, scale, .empty, after: state)
                        if next.row != state.row { changes["row", default: 0] += 1 }
                        if next.kind != state.kind { changes["class", default: 0] += 1 }
                        if next.fontSize != state.fontSize { changes["font", default: 0] += 1 }
                        state = next
                    }
                    for (what, count) in changes where count > 1 { faults.append("\(what) switched \(count) times at \(size(at)), \(agents) agents, text \(scale)") }
                }
            }
        } } }
        print("trembling: \(places) places, \(faults.count) faults")
        XCTAssertGreaterThan(places, 20, "no switch was found, so nothing is proven")
        XCTAssertTrue(faults.isEmpty, faults.prefix(6).joined(separator: "\n"))
    }

    /// Whatever stood there before, the row is at least as rich as a window that
    /// is 25 pt smaller both ways gets at once, with the same font. So nothing is stuck in a poor form.
    func testNothingIsStuckInAPoorerForm() {
        var faults: [String] = [], count = 0, compared = 0
        for (cell, name) in BreakerMatrix.cells(least: LayoutProposal.least) {
            for agents in [1, 3, 7, 10, 25] { for scale in BreakerMatrix.scales { for bar in [BreakerMatrix.Bar.empty, .asks] {
                let least = LayoutProposal.least(scale)
                let size = CGSize(width: max(CGFloat(cell.width), least.width), height: max(CGFloat(cell.height), least.height))
                let smaller = CGSize(width: max(size.width - 25, least.width), height: max(size.height - 25, least.height))
                // The same class of window, so only the row is compared.
                // A larger window may have a larger font, which takes room too, so it
                // has to be poorer than both.
                let fresh = layout(smaller, agents, scale, bar), here = layout(size, agents, scale, bar)
                for before in [layout(size, 0, scale, bar), layout(least, agents, scale, bar), layout(CGSize(width: 2560, height: 1440), agents, scale, bar), layout(CGSize(width: 1400, height: 420), agents, scale, bar)] {
                    // It settles in one step, and stays.
                    let now = layout(size, agents, scale, bar, after: layout(size, agents, scale, bar, after: before))
                    count += 1
                    if now.fontSize == fresh.fontSize, now.kind == fresh.kind { compared += 1 }
                    if now.row > fresh.row, now.row > here.row, now.kind == fresh.kind, now.fontSize == fresh.fontSize {
                        faults.append("\(name) \(size), \(agents) agents, text \(scale), \(bar): \(now.row) after \(before.row), a smaller window has \(fresh.row)")
                    }
                    if agents > 0, now.row == .none { faults.append("no row: \(size), \(agents) agents, text \(scale)") }
                }
            } } }
        }
        XCTAssertGreaterThan(compared, count / 2, "too few are compared")
        print("stuck: \(compared) compared, \(count) ways into a size, \(faults.count) faults")
        XCTAssertTrue(faults.isEmpty, faults.prefix(8).joined(separator: "\n"))
    }

    /// Where a switch happens, every edge moves there on the row's springs, at
    /// most 7 pt in a frame of 120 a second. What the window's own edge moves is
    /// not counted.
    func testNoEdgeJumpsAtASwitch() {
        var worst = (0.0, ""), count = 0
        for agents in [1, 3, 10, 25] { for scale in BreakerMatrix.scales { for across in [true, false] {
            let least = LayoutProposal.least(scale)
            for fixed in across ? [CGFloat(500), 700, 900] : [CGFloat(600), 1000, 1440] {
                var before: LayoutProposal?
                for at in stride(from: across ? least.width : least.height, through: 1500, by: 1) {
                    let size = across ? CGSize(width: at, height: max(fixed, least.height)) : CGSize(width: max(fixed, least.width), height: at)
                    let now = layout(size, agents, scale, .asks, after: before)
                    defer { before = now }
                    guard let last = before, last.row != now.row || last.kind != now.kind else { continue }
                    count += 1
                    let edges: [(String, CGFloat, CGFloat, Double)] = [
                        ("pane top", last.pane.minY, now.pane.minY, RowMotion.pull), ("pane foot", last.pane.maxY, now.pane.maxY, Theme.Motion.bar),
                        ("text", last.text.minX, now.text.minX, RowMotion.pull), ("bar top", last.bar.minY, now.bar.minY, Theme.Motion.bar),
                        ("row top", last.rowFrame.minY, now.rowFrame.minY, RowMotion.pull), ("card width", last.cardWidth, now.cardWidth, RowMotion.pull),
                    ]
                    for (name, from, to, pull) in edges {
                        var spring = Spring(Double(from), pull: pull)
                        spring.target = Double(to)
                        for _ in 0..<240 {
                            let at = spring.value
                            spring.step(1.0 / 120, close: 0.1)
                            if abs(spring.value - at) > worst.0 { worst = (abs(spring.value - at), "\(name) \(from) to \(to) at \(size), \(agents) agents, text \(scale)") }
                        }
                    }
                }
            }
        } } }
        print("switch: \(count) switches, fastest edge \(worst)")
        XCTAssertGreaterThan(count, 20)
        XCTAssertLessThanOrEqual(worst.0, 7, worst.1)
    }

    /// The app as it is, by the same rules.
    func testTheAppOnEveryCell() throws {
        let out = environment["BREAKER_OUT"], all = environment["BREAKER_MATRIX"] == "all"
        // `BREAKER_SHARD=3/56`: every 56th size, from the third.
        let shard = (environment["BREAKER_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let shardName = (environment["BREAKER_SHARD"] ?? "").replacingOccurrences(of: "/", with: "of")
        var faults: [String: (count: Int, cells: Int, first: String)] = [:], count = 0, failing = 0
        for (index, (cell, name)) in BreakerMatrix.cells(least: LayoutProposal.least).enumerated() where index % shard[1] == shard[0] {
            let size = CGSize(width: cell.width, height: cell.height)
            // `turn` gives each size twelve of its 120 cells, others for the next size.
            let part = environment["BREAKER_MATRIX"] == "turn"
            var number = cell.width * 7 + cell.height * 3
            for agents in all || part ? BreakerMatrix.agents : [0, 10] { for scale in all || part ? BreakerMatrix.scales : [1] {
                for bar in all || part ? BreakerMatrix.Bar.allCases : [.empty, .asks] {
                    number += 1
                    if part, number % 10 != 0 { continue }
                    let least = LayoutProposal.least(scale)
                    let size = CGSize(width: max(size.width, least.width), height: max(size.height, least.height))
                    try autoreleasepool {
                        let found = try Self.app(size, agents, scale, bar)
                        count += 1
                        if !found.isEmpty { failing += 1 }
                        for fault in found {
                            let first = "\(name) \(cell.width)x\(cell.height), \(agents) agents, text \(scale), \(bar): \(fault.detail)"
                            faults[fault.kind] = (faults[fault.kind, default: (0, 0, first)].count + 1, 0, faults[fault.kind]?.first ?? first)
                        }
                    }
                }
            } }
        }
        var report = "cells \(count), with a fault \(failing)\n"
        for (kind, fault) in faults.sorted(by: { $0.value.count > $1.value.count }) { report += "\(fault.count)\t\(kind)\t\(fault.first)\n" }
        print(report)
        if let out { try report.write(toFile: out + "/matrix\(shardName).txt", atomically: true, encoding: .utf8) }
        XCTAssertTrue(faults.isEmpty, report)
    }

    /// All cells of a few sizes, `BREAKER_CELLS=1024x576,900x600`, with what a
    /// window that was never another size would have.
    func testSomeCells() throws {
        guard let wanted = environment["BREAKER_CELLS"] else { throw XCTSkip("not asked to") }
        for part in wanted.split(separator: ",") {
            let numbers = part.split(separator: "x").compactMap { Double($0) }
            for agents in BreakerMatrix.agents { for scale in BreakerMatrix.scales { for bar in BreakerMatrix.Bar.allCases {
                let least = LayoutProposal.least(scale)
                let size = CGSize(width: max(numbers[0], least.width), height: max(numbers[1], least.height))
                for fault in try Self.app(size, agents, scale, bar) {
                    let rig = try Self.rig(size, agents, scale, bar)
                    defer { rig.close() }
                    let now = rig.stage.settings.layout!
                    let fresh = WindowLayout(size: size, agents: agents, asks: bar == .asks ? 1 : 0, scale: scale, bar: rig.stage.frames.bar.height) { row, width in
                        row == .cards ? CGSize(width: 120, height: 180 * scale) : row == .small ? CGSize(width: 100, height: 90 * scale) : CGSize(width: 120, height: max(24, 18 * scale + 12))
                    }
                    print("cell: \(part) \(agents) agents text \(scale) \(bar): \(fault.kind): \(fault.detail) | row \(now.row), about \(fresh.row) when fresh, bar \(rig.stage.frames.bar.height), font \(now.fontSize)")
                }
            } } }
        }
    }

    static func rig(_ size: CGSize, _ agents: Int, _ scale: CGFloat, _ bar: BreakerMatrix.Bar) throws -> BreakerRig {
        let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: false, screen: BreakerSceneTests.talk)
        var world = BreakerWorld()
        for index in 0..<agents {
            let item = BreakerSceneTests.day[index % 10]
            world.apply(.join(index < 10 ? item.0 : "\(item.0)-\(index)", item.1))
        }
        if bar == .asks, agents > 0 { world.apply(.ask(agents - 1, ["Run the whole suite now?"], ["Yes", "No"])) }
        if bar == .queue { for index in 0..<6 { rig.model.outbox.append("Then do step \(index) and tell me what came of it.") } }
        if bar == .long { rig.model.messageText?.put(String(repeating: "One more line of what I want.\n", count: 14), replacing: true) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        rig.turn(3)
        return rig
    }

    static func app(_ size: CGSize, _ agents: Int, _ scale: CGFloat, _ bar: BreakerMatrix.Bar) throws -> [Violation] {
        let rig = try rig(size, agents, scale, bar)
        defer { rig.close() }
        var out = Oracles.places(rig).filter { $0.kind != "pane under 100 pt" } + Oracles.field(rig) + Oracles.words(rig) + Oracles.cardInk(rig)
        out += Oracles.askedElsewhere(rig)
        out += Oracles.lastLine(rig)
        out += Oracles.inside(rig)
        out += Oracles.form(rig)
        out += Oracles.pane(rig, hasContent: true)
        out += Oracles.drawn(rig)
        out += judge(rig, bar)
        // Reading pixels takes a twentieth of a second a card. Every tenth of the cells.
        if reads, (Int(size.width) * 7 + Int(size.height) * 3 + agents + Int(scale * 10)) % 10 == 0 { out += BreakerReader.mixed(rig) }
        return out
    }

    /// Off where a test only wants the rules without reading.
    static var reads = true

    /// The rules for the program and the one that asks.
    static func judge(_ rig: BreakerRig, _ bar: BreakerMatrix.Bar) -> [Violation] {
        var out: [Violation] = []
        let size = rig.size
        let frames = rig.stage.frames
        if let host = rig.terminal {
            let terminal = host.screen.getTerminal()
            if terminal.cols < LayoutProposal.columns { out.append(Violation(kind: "under 60 columns", detail: "\(terminal.cols)")) }
            if terminal.cols > LayoutProposal.mostColumns + 1 { out.append(Violation(kind: "over 110 columns", detail: "\(terminal.cols)")) }
            if terminal.rows < LayoutProposal.lines { out.append(Violation(kind: "under 10 lines", detail: "\(terminal.rows)")) }
            let text = host.convert(host.screen.frame, to: rig.stage)
            let band = max(text.minX, size.width - text.maxX)
            if size.width < LayoutProposal.wide, band > size.width / 3 { out.append(Violation(kind: "an empty band over a third of the window", detail: "\(Int(band)) of \(Int(size.width))")) }
        } else { out.append(Violation(kind: "no terminal", detail: "")) }
        if bar == .asks, rig.stage.settings.layout?.row != .strip, let asks = rig.cards.first(where: { $0.card.row.state == .needsYou }) {
            if asks.frame.midX > frames.row.maxX - 64 * (rig.stage.counts == (0, 0) ? 0 : 1) || asks.frame.midX < frames.row.minX {
                out.append(Violation(kind: "the one that asks is out of sight", detail: "\(asks.frame) in \(frames.row)"))
            }
        }
        return out
    }

    /// The proposal as drawings, beside the app as it is.
    func testPicturesOfTheLayouts() throws {
        guard let out = environment["BREAKER_OUT"] else { throw XCTSkip("no place for pictures") }
        let wanted: [(String, CGSize, Int)] = [
            ("regular-1440x900", CGSize(width: 1440, height: 900), 10), ("wide-3440x1440", CGSize(width: 3440, height: 1440), 10),
            ("wide-5120x1440", CGSize(width: 5120, height: 1440), 10), ("narrow-520x1200", CGSize(width: 520, height: 1200), 10),
            ("half-of-air-735x832", CGSize(width: 735, height: 832), 7), ("short-1400x500", CGSize(width: 1400, height: 500), 10),
            ("quarter-of-pro-16-864x540", CGSize(width: 864, height: 540), 10), ("tiny-440x340", LayoutProposal.least, 3),
            ("portrait-1080x1920", CGSize(width: 1080, height: 1920), 25), ("projector-1024x768", CGSize(width: 1024, height: 768), 10),
        ]
        for (name, size, agents) in wanted {
            try autoreleasepool {
                let layout = LayoutProposal(size: size, agents: agents, asks: 1, scale: 1, bar: barHeight(.asks, 1, size.width), need: Self.need(agents, 1, 1))
                try MockupGateTests.write(Self.drawing(layout, size, agents), "\(out)/proposal-\(name)-\(layout.kind.rawValue).png")
                let rig = try Self.rig(size, agents, 1, .asks)
                defer { rig.close() }
                for _ in 0..<60 { _ = rig.frame(0.05) }
                try MockupGateTests.write(try rig.picture(1), "\(out)/today-\(name).png")
            }
        }
    }

    static func drawing(_ layout: LayoutProposal, _ size: CGSize, _ agents: Int) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }
        func glass(_ r: CGRect, _ radius: CGFloat, _ line: NSColor = NSColor(white: 1, alpha: 0.3)) {
            let path = NSBezierPath(roundedRect: up(r).insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            NSColor(white: 1, alpha: 0.09).setFill(); path.fill(); line.setStroke(); path.stroke()
        }
        func say(_ text: String, _ at: CGPoint, _ font: CGFloat, _ color: NSColor = .white, bold: Bool = false, mono: Bool = false) {
            let face = mono ? NSFont.userFixedPitchFont(ofSize: font)! : NSFont.systemFont(ofSize: font, weight: bold ? .bold : .regular)
            let drawn = NSAttributedString(string: text, attributes: [.font: face, .foregroundColor: color])
            drawn.draw(at: CGPoint(x: at.x, y: size.height - at.y - drawn.size().height))
        }
        NSColor(hex: 0x0A2F33).setFill()
        CGRect(origin: .zero, size: size).fill()
        let warm = NSColor(hex: 0xFFA780), teal = NSColor(hex: 0x5FE0C8)
        let names = names(agents)
        // The one that asks stands first when not all are in sight.
        let order = layout.scrolls || layout.row == .strip ? [names[agents - 1]] + names.dropLast() : names
        let asking = names[agents - 1], space: CGFloat = agents > 6 ? 8 : 12
        if layout.row == .strip {
            glass(layout.rowFrame, 9)
            say("● \(asking) needs you", CGPoint(x: layout.rowFrame.minX + 10, y: layout.rowFrame.minY + 3), 14, warm, bold: true)
            say("\(agents - 1) more", CGPoint(x: layout.rowFrame.maxX - 60, y: layout.rowFrame.minY + 3), 14, teal)
        } else {
            let total = layout.cardWidth * CGFloat(agents) + space * CGFloat(agents - 1)
            var x = layout.scrolls ? layout.rowFrame.minX : layout.rowFrame.midX - total / 2
            for name in order.prefix(layout.shown) {
                let card = CGRect(x: x, y: layout.rowFrame.minY, width: layout.cardWidth, height: layout.rowFrame.height)
                let color = name == asking ? warm : teal
                glass(card, layout.row == .chips ? 10 : 18, name == asking ? warm : NSColor(white: 1, alpha: 0.3))
                if layout.row == .chips {
                    say("● ", CGPoint(x: card.minX + 8, y: card.minY + 6), 12, color)
                    say(name, CGPoint(x: card.minX + 22, y: card.minY + 6), min(13, (card.width - 28) / CGFloat(max(name.count, 1)) * 1.65), bold: true)
                } else {
                    // Broken as the app breaks it, so what does not fit shows here too.
                    var y = card.minY + 10
                    for (text, style, ink) in [(name, TextStyle.title, NSColor.white), (name == asking ? "needs you" : "working", .body, color)]
                        + (layout.row == .cards ? [(name == asking ? "Run the whole suite now?" : "Reading the configuration", .small, NSColor(hex: 0xA9C9C3))] : [])
                    {
                        for line in Lines.broken(text, font: style.nsFont(1), room: card.width - 24) {
                            say(line, CGPoint(x: card.minX + 12, y: y), style == .small ? 14 : 15, ink, bold: style == .title)
                            y += 21
                        }
                    }
                }
                let line = NSBezierPath()
                line.move(to: CGPoint(x: card.midX, y: size.height - card.maxY))
                let end = CGPoint(x: layout.pane.midX, y: size.height - layout.pane.minY)
                line.curve(to: end, controlPoint1: CGPoint(x: card.midX, y: (size.height - card.maxY + end.y) / 2), controlPoint2: CGPoint(x: end.x, y: (size.height - card.maxY + end.y) / 2))
                color.withAlphaComponent(0.4).setStroke(); line.stroke()
                x += layout.cardWidth + space
            }
            if layout.scrolls { say("\(agents - layout.shown)", CGPoint(x: layout.rowFrame.maxX - 34, y: layout.rowFrame.midY - 10), 15, teal, bold: true) }
        }
        glass(layout.pane, 18)
        let cell = LayoutProposal.cell(layout.fontSize)
        say("⏺ \(layout.grid.columns) columns by \(layout.grid.lines) lines, \(layout.fontSize) pt", CGPoint(x: layout.text.minX, y: layout.text.minY), min(layout.fontSize, 14), mono: true)
        say(String(repeating: "0123456789", count: 11).prefix(layout.grid.columns).description, CGPoint(x: layout.text.minX, y: layout.text.minY + cell.height), layout.fontSize, NSColor(hex: 0x6FA39B), mono: true)
        glass(layout.bar, 16, warm)
        // The strip says it where there is no room for it here.
        if layout.bar.height > 70 { say("\(asking): run the whole suite now?", CGPoint(x: layout.bar.minX + 14, y: layout.bar.minY + 8), 14, warm) }
        say("Answer", CGPoint(x: layout.bar.minX + 14, y: layout.bar.maxY - 34), 15, NSColor(hex: 0xA9C9C3))
        say("\(layout.kind.rawValue), \(layout.row), \(Int(size.width)) by \(Int(size.height))", CGPoint(x: size.width / 2 - 90, y: 8), 13, NSColor(white: 1, alpha: 0.5))
        return bitmap
    }
}
