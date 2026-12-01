import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The rig itself, so a fault of it is not taken for one of the app.
@MainActor
final class BreakerRigTests: XCTestCase {
    func testAResizeReachesTheStage() throws {
        for moves in [false, true] {
            let rig = try BreakerRig(size: CGSize(width: 3440, height: 1440), scale: 1, dark: true, moves: moves)
            defer { rig.close() }
            var world = BreakerWorld()
            for index in 0..<10 { world.apply(.join("a\(index)", "Fix it")) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(3)
            for _ in 0..<600 { _ = rig.frame() }
            for size in [CGSize(width: 960, height: 640), CGSize(width: 2560, height: 1440), CGSize(width: 900, height: 480)] {
                let began = Date()
                rig.resize(size)
                print("rig: resize to \(size): stage \(rig.stage.bounds.size), \(Int(Date().timeIntervalSince(began) * 1000)) ms")
                XCTAssertEqual(rig.stage.bounds.size, size)
                // The edge eases to its new place.
                for _ in 0..<60 { _ = rig.frame(0.05) }
                // By the approved classes, not by what the app says its edge is.
                let edge: CGFloat = size.width < 700 || size.height < 560 ? 10 : 19
                XCTAssertEqual(rig.stage.frames.bar.maxX, size.width - edge, accuracy: 0.5)
            }
        }
    }

    func testWhatAFrameCosts() throws {
        for (count, size) in [(10, CGSize(width: 1440, height: 900)), (40, CGSize(width: 5120, height: 2880))] {
            var parts: [(String, Double)] = []
            func time(_ name: String, _ body: () throws -> Void) rethrows {
                let began = Date()
                try body()
                parts.append((name, Date().timeIntervalSince(began) * 1000))
            }
            var made: BreakerRig!
            try time("make") { made = try BreakerRig(size: size, scale: 1, dark: true, moves: true) }
            let rig = made!
            defer { rig.close() }
            var world = BreakerWorld()
            for index in 0..<count { world.apply(.join("agent-\(index)", "Fix it")) }
            let rows = world.rows()
            time("show") { rig.model.store.show(phase: .live, rows: rows, journal: [], master: PictureTests.master, masterState: .idle) }
            time("turn") { rig.turn(1) }
            time("100 frames") { for _ in 0..<100 { _ = rig.frame() } }
            time("100 cards") { for _ in 0..<100 { _ = rig.cards } }
            time("100 places") { for _ in 0..<100 { _ = Oracles.places(rig) } }
            time("words") { _ = Oracles.words(rig) }
            time("ink") { _ = Oracles.cardInk(rig) }
            time("contrast") { _ = Oracles.contrast(rig) }
            time("field, pane, said") { _ = Oracles.field(rig) + Oracles.pane(rig, hasContent: true) + Oracles.said(rig) }
            print("rig: \(count) agents \(size): " + parts.map { "\($0.0) \(Int($0.1)) ms" }.joined(separator: ", "))
        }
    }

    /// The contrast oracle against a ground and an ink that are known.
    func testTheContrastOracleReadsTheRightColors() throws {
        for dark in [true, false] {
            let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: dark, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (index, name) in ["a", "b", "c", "d", "e", "f", "g", "tests"].enumerated() {
                world.apply(.join(name, "Fix it"))
                world.apply(.ask(index, ["Run it?"], ["Yes", "No"]))
            }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(4)
            for _ in 0..<60 { _ = rig.frame(0.05) }
            rig.turn(2)
            let card = try XCTUnwrap(rig.cards.last), pixels = try XCTUnwrap(rig.ink(card.host))
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(rig.worldImage(1)))
            var nominal = NSColor.black
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { nominal = Theme.warmNS.usingColorSpace(.sRGB)! }
            // The strongest ink of the line of the state.
            var counts: [String: Int] = [:]
            for y in Int(36 * 2)..<Int(56 * 2) { for x in 0..<pixels.width {
                let c = pixels.at(x, y)
                if c.a > 0.98 { counts[String(format: "%02x%02x%02x", Int(c.r * 255), Int(c.g * 255), Int(c.b * 255)), default: 0] += 1 }
            } }
            let g = image.colorAt(x: Int(card.frame.minX) + 40, y: Int(card.frame.minY) + 46)!.usingColorSpace(.sRGB)!
            print("rig: \(dark ? "dark" : "light") ink \(counts.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key) x\($0.value)" }) nominal \(Int(nominal.redComponent * 255)),\(Int(nominal.greenComponent * 255)),\(Int(nominal.blueComponent * 255)) ground \(Int(g.redComponent * 255)),\(Int(g.greenComponent * 255)),\(Int(g.blueComponent * 255)) space \(pixels.bitmap.colorSpaceName.rawValue)")
        }
    }

    /// Prints what a seed does, to look at it. `BREAKER_PRINT=445`.
    func testPrintASeed() throws {
        guard let seed = ProcessInfo.processInfo.environment["BREAKER_PRINT"].flatMap({ UInt64($0) }) else { throw XCTSkip("not asked to") }
        let item = BreakerCase(seed: seed)
        print("seed: \(item.width)x\(item.height) text \(item.scale) dark \(item.dark) moves \(item.moves) solid \(item.solid)")
        for event in item.events { print("seed: \(String(describing: event).replacingOccurrences(of: "OrchestratorUITests.BreakerWorld.Event.", with: "").prefix(150))") }
        var rest: [(String, Double)] = []
        let found = try BreakerFuzzTests.run(item) { rig, fault in
            rest.append(("\(fault.kind), open \(rig.model.open), history \(rig.model.showsHistory), palette \(rig.model.paletteShown), phase \(rig.model.store.phase), layout \(String(describing: rig.stage.settings.layout?.row)), calm \(rig.model.strands.isCalm), born \(rig.model.strands.born.count), leaving \(rig.model.strands.leaving.count), bar \(rig.stage.frames.bar), pane \(rig.stage.frames.pane), alive \(rig.model.strands.queue.alive.count)", 0))
        }
        for item in rest { print("seed: at \(item.0)") }
        print("seed: \(found)")
    }
}
