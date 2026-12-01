import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The window next to the mockup, state by state, at the mockup's own size and
/// with its own words. `ORCHESTRATOR_RT_MOCKUP=dir` is where its frames are and
/// `ORCHESTRATOR_RT_UI_SHOTS=dir` where the pictures go.
@MainActor
final class MockupGateTests: XCTestCase {
    /// The mockup's page and its window in it.
    static let page = NSSize(width: 1440, height: 900)
    static let window = CGRect(x: 36, y: 27, width: 1368, height: 810)

    struct Scene {
        var name: String
        var agents: [(String, RowState, String)]
        var log: [String]
        var draft = ""
        var pulses: [(Pulse, Double)] = []
        var masterWorks = true
    }

    static let names = ["renderer", "docs", "tests", "audit", "lint", "bench", "types", "shaders", "release", "review"]
    static let tasks = [
        "Editing src/atlas.rs", "Reading the config", "Compiling", "Reading src/ipc.rs", "14 warnings left", "Run 2 of 5",
        "Checking src/api.rs", "Compiling shaders", "Reading commits", "Reading the diff",
    ]

    static func agents(_ changes: [String: (RowState, String)] = [:]) -> [(String, RowState, String)] {
        zip(names, tasks).map { name, note in
            let change = changes[name] ?? (.working, note)
            return (name, change.0, change.1)
        }
    }

    static func you(_ text: String) -> String { "\u{1b}[48;5;237m> \(text) \u{1b}[0m" }
    static func say(_ text: String) -> String { "⏺ \(text)" }
    static func aside(_ text: String) -> String { "\u{1b}[90m\(text)\u{1b}[0m" }

    static let opening = [you("Make the renderer faster and check everything"), "", say("I will split this in ten."), aside("prompt all ten")]
    static let talked = opening + [aside("renderer asked audit about the resize lock")]
    static let asked = talked + [say("tests has a question for you: run cargo nextest on the workspace?")]
    static let answered = asked + ["", you("Yes, run it"), "", aside("told tests: Yes"), say("docs: 48 keys written.")]
    static let failed = answered + [
        say("audit: no race found."), say("lint: no warnings left."), say("tests: 2 failed, sending them to renderer."),
    ]

    static func id(_ name: String) -> String { "w1:\(name)" }

    static func pulse(_ from: String?, _ to: String?, _ kind: Pulse.Kind, _ length: Double) -> Pulse {
        Pulse(
            id: UInt64(kind.hashValue & 0xFFFF) + UInt64(abs((from ?? "m").hashValue % 1000)),
            from: from.map { .agent(id($0)) } ?? .master, to: to.map { .agent(id($0)) } ?? .master, kind: kind, length: length)
    }

    static let scenes: [Scene] = [
        Scene(name: "start", agents: [], log: [], draft: "Make the renderer faster and check", masterWorks: false),
        Scene(
            name: "prompt", agents: names.map { ($0, .working, "") }, log: opening,
            pulses: [
                (pulse(nil, "renderer", .prompt, 0.5), 0.36), (pulse(nil, "docs", .prompt, 0.24), 0.27),
                (pulse(nil, "tests", .prompt, 0.3), 0.18),
            ]),
        Scene(name: "talk", agents: agents(), log: talked, pulses: [(pulse("renderer", "audit", .message, 0.4), 0.10)]),
        Scene(
            name: "needs", agents: agents(["tests": (.needsYou, "Run cargo nextest on the workspace?")]), log: asked,
            draft: "Yes, ru"),
        Scene(name: "working", agents: agents(), log: talked, pulses: [(pulse("renderer", "audit", .message, 0.4), 0.97)]),
        Scene(
            name: "report", agents: agents(["docs": (.done, "48 keys written"), "tests": (.working, "Running 4,060 tests")]),
            log: answered),
        Scene(
            name: "failed",
            agents: agents([
                "docs": (.done, "48 keys written"), "tests": (.failed, "2 of 4,060 failed"), "audit": (.done, "No race found"),
                "lint": (.done, "No warnings left"),
            ]), log: failed, pulses: [(pulse(nil, "renderer", .prompt, 0.42), 0.68)]),
    ]

    static func model(_ scene: Scene) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = ["w1:p1": scene.log.joined(separator: "\n") + "\u{1b}[?25l"]
        let model = AppModel(
            store: store, pool: pool, defaults: UserDefaults(suiteName: "gate-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        model.draft = scene.draft
        let rows = scene.agents.enumerated().map { index, agent in
            AgentRow(
                id: id(agent.0), number: index + 1, name: agent.0, kind: "claude", task: "", prompt: nil, state: agent.1,
                activity: agent.1 == .needsYou ? "" : agent.2, since: PictureTests.now, repo: "vcer", branch: "x", cwd: "/tmp",
                question: agent.1 == .needsYou ? Question(text: [agent.2], options: ["Yes", "No"]) : nil)
        }
        store.show(
            phase: .live, rows: rows, journal: [], master: PictureTests.master,
            masterState: scene.masterWorks ? .working : .idle, hasHistory: true)
        return model
    }

    /// Where the light on a card's edge is in the mockup's frame, so that the
    /// two pictures are of the same moment.
    static func head(_ card: CGRect, _ radius: CGFloat, in frame: NSBitmapImageRep, over world: NSBitmapImageRep) -> Double {
        let way = OrbitRing.length(card, radius), tail = min(way * 0.42, Theme.Orbit.tail)
        let count = 400
        let band = OrbitRing.band(card, radius, reach: 9)
        var line = stride(from: 0, to: band.count, by: 2).map { index -> (CGPoint, Double) in
            let (a, b) = (band[index], band[index + 1])
            let t = Double(a.across / (a.across - b.across))
            return (CGPoint(
                x: Double(a.position.x) + Double(b.position.x - a.position.x) * t,
                y: Double(a.position.y) + Double(b.position.y - a.position.y) * t), Double(a.along))
        }
        line.append((line[0].0, way))
        let light = (0..<count).map { step -> Double in
            let want = way * Double(step) / Double(count)
            guard let next = line.firstIndex(where: { $0.1 >= want && $0.1 > 0 }), next > 0 else { return 0 }
            let span = max(line[next].1 - line[next - 1].1, 0.001), t = (want - line[next - 1].1) / span
            let p = CGPoint(
                x: line[next - 1].0.x + (line[next].0.x - line[next - 1].0.x) * t,
                y: line[next - 1].0.y + (line[next].0.y - line[next - 1].0.y) * t)
            // The mockup draws its lights a point further right and down.
            guard let c = frame.colorAt(x: Int((p.x + window.minX + 1) * 2), y: Int((p.y + window.minY + 1) * 2)) else { return 0 }
            guard let under = world.colorAt(x: min(Int(p.x * 2), world.pixelsWide - 1), y: min(Int(p.y * 2), world.pixelsHigh - 1))
            else { return 0 }
            return max(0, Double(c.redComponent + c.greenComponent - under.redComponent - under.greenComponent))
        }
        var best = (0.0, -Double.infinity)
        for head in 0..<count {
            var sum = 0.0
            for step in 0..<count {
                let back = Double((head - step + count) % count) / Double(count) * way
                let k = 1 - back / tail
                let e = k > 0 ? sin(.pi * pow(k, 1.7)) * (k > 0.7 ? 1.45 : 1) : 0
                sum += light[step] * (e - 0.26)
            }
            if sum > best.1 { best = (Double(head) / Double(count), sum) }
        }
        return best.0
    }

    /// The app's own window as it is drawn, put together off screen: the world
    /// and the lights by their renderers, text by its own drawing code.
    static func shot(_ scene: Scene, dark: Bool, reference: NSBitmapImageRep?, page: Bool) throws -> (NSBitmapImageRep, StageView) {
        let model = model(scene)
        let parts = try Composite(model, size: window.size, dark: dark)
        let lights = lights(
            model, parts.stage, scene, window.size, dark: dark, reference: reference, world: NSBitmapImageRep(cgImage: parts.world))
        let origin = page ? CGPoint(x: window.minX, y: Self.page.height - window.maxY) : .zero
        let image = try parts.draw(on: page ? Self.page : window.size, at: origin, lights: lights) { context, place in
            if page { drawPage(context, dark: dark, place: place) }
        } frame: { drawFrame($0, $1) }
        return (image, parts.stage)
    }

    /// Everything in a window, ready to be drawn together.
    @MainActor
    final class Composite {
        let stage: StageView
        private(set) var world: CGImage
        private let dark: Bool
        private let renderer: WorldRenderer
        private let model: AppModel
        private let view: NSView
        private let host: NSWindow
        private let text: NSBitmapImageRep
        var terminals: [TerminalHost] { MockupGateTests.findAll(TerminalHost.self, in: view) }

        init(_ model: AppModel, size: NSSize, dark: Bool) throws {
            self.model = model
            self.dark = dark
            renderer = try XCTUnwrap(WorldRenderer(device: MTLCreateSystemDefaultDevice()))
            view = NSHostingView(rootView: MainView(model: model, now: PictureTests.now))
            view.frame = NSRect(origin: .zero, size: size)
            host = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.contentView = view
            // A few turns, so representables are made and laid out.
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            stage = try XCTUnwrap(MockupGateTests.find(StageView.self, in: view))
            world = try XCTUnwrap(
                renderer.image(stage.shownPanes, .init(size: size, scale: 2, dark: dark)))
            MockupGateTests.find(WorldView.self, in: view)?.isHidden = true
            text = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            refresh()
        }

        /// Takes everything as it is now.
        func refresh() {
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            if let now = renderer.image(stage.shownPanes, .init(size: size, scale: 2, dark: dark, drift: stage.drift)) { world = now }
            text.bitmapData.map { _ = memset($0, 0, text.bytesPerRow * text.pixelsHigh) }
            host.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: text) }
        }

        func draw(
            on whole: NSSize, at origin: CGPoint = .zero, lights: CGImage?,
            behind: (CGContext, CGRect) -> Void = { _, _ in }, frame: (CGContext, CGRect) -> Void = { _, _ in }
        ) throws -> NSBitmapImageRep {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: Int(whole.width) * 2, height: Int(whole.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            defer { NSGraphicsContext.restoreGraphicsState() }
            let place = CGRect(origin: origin, size: view.bounds.size)
            behind(context, place)
            context.addPath(CGPath(roundedRect: place, cornerWidth: 22, cornerHeight: 22, transform: nil))
            context.clip()
            context.draw(world, in: place)
            frame(context, place)
            func drawTerminals() {
                host.appearance?.performAsCurrentDrawingAppearance {
                    context.saveGState()
                    context.translateBy(x: place.minX, y: place.minY)
                    // What lies over the orchestrator's pane hides its terminal.
                    let shown = MockupGateTests.findAll(TerminalHost.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }
                    let top = model.showsHistory || model.searching != nil
                        ? [] : model.open.last.map { id in shown.filter { $0.paneID == id } } ?? shown
                    for terminal in top {
                        // The pane around it clips it while the row opens.
                        let pane = stage.frames.pane
                        context.saveGState()
                        context.clip(to: CGRect(
                            x: pane.minX, y: view.bounds.height - pane.maxY, width: pane.width, height: pane.height))
                        PictureTests.draw(terminal, in: view, view.bounds.size)
                        context.restoreGState()
                    }
                    context.restoreGState()
                }
            }
            drawTerminals()
            text.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            if let lights, !model.paletteShown { context.draw(lights, in: place) }
            return NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        }

        deinit { MainActor.assumeIsolated { host.contentView = nil } }
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? { findAll(type, in: view).first }
    static func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        // A card has two views of its text, one of them behind the other.
        guard view.identifier?.rawValue != "behind" else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findAll(type, in: $0) }
    }

    /// What the system draws around a real window: its controls and its edge.
    private static func drawFrame(_ context: CGContext, _ place: CGRect) {
        for (index, tone) in [UInt32(0xFF5F57), 0xFEBC2E, 0x28C840].enumerated() {
            context.setFillColor(NSColor(hex: tone).cgColor)
            context.fillEllipse(in: CGRect(x: place.minX + 37 + CGFloat(index) * 20, y: place.maxY - 25 - 6, width: 12, height: 12))
        }
        // The bright line inside the top edge follows the corners.
        let inner = place.insetBy(dx: 1, dy: 1)
        let edge = CGMutablePath()
        edge.addPath(CGPath(roundedRect: inner, cornerWidth: 21, cornerHeight: 21, transform: nil))
        edge.addPath(CGPath(roundedRect: inner.offsetBy(dx: 0, dy: -1), cornerWidth: 21, cornerHeight: 21, transform: nil))
        context.saveGState()
        context.addPath(CGPath(roundedRect: inner, cornerWidth: 21, cornerHeight: 21, transform: nil))
        context.clip()
        context.setFillColor(NSColor(white: 1, alpha: 0.22).cgColor)
        context.addPath(edge)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
        context.setStrokeColor(NSColor(white: 1, alpha: 0.16).cgColor)
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: place.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 21.5, cornerHeight: 21.5, transform: nil))
        context.strokePath()
    }

    private static func drawPage(_ context: CGContext, dark: Bool, place: CGRect) {
        let frame = WorldRenderer.Frame(size: page, scale: 2, dark: dark, isPage: true)
        if let world = WorldRenderer(device: MTLCreateSystemDefaultDevice())?.image([], frame) {
            context.draw(world, in: CGRect(origin: .zero, size: page))
        }
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -60), blur: 160, color: NSColor(white: 0, alpha: 0.45).cgColor)
        context.addPath(CGPath(roundedRect: place, cornerWidth: 22, cornerHeight: 22, transform: nil))
        context.fillPath()
        context.restoreGState()
    }

    private static func lights(
        _ model: AppModel, _ stage: StageView, _ scene: Scene, _ size: NSSize, dark: Bool, reference: NSBitmapImageRep?, world: NSBitmapImageRep
    ) -> CGImage? {
        guard let renderer = StrandRenderer(device: MTLCreateSystemDefaultDevice()) else { return nil }
        let field = model.strands
        field.dark = dark
        field.masterWorks = scene.masterWorks
        var now = StrandField.now
        for (index, item) in scene.pulses.enumerated() {
            var pulse = item.0
            pulse = Pulse(id: UInt64(index + 1), from: pulse.from, to: pulse.to, kind: pulse.kind, length: pulse.length)
            field.send(pulse)
        }
        // Long enough for every light to be at its strength.
        now += 4
        for _ in 0..<150 {
            now += 1.0 / 60
            _ = field.advance(now)
        }
        field.placePulsesForTests(scene.pulses.enumerated().map { index, item in
            PulseQueue.Moving(
                pulse: Pulse(id: UInt64(index + 1), from: item.0.from, to: item.0.to, kind: item.0.kind, length: item.0.length),
                start: now - item.1 * item.0.duration)
        })
        if let reference {
            var heads: [String: Double] = [:]
            for (id, orbit) in field.orbits { heads[id] = head(orbit.card, orbit.radius, in: reference, over: world) }
            field.placeOrbitsForTests(heads)
        }
        return renderer.image(field, .init(size: size, scale: 2, now: now, dark: dark, still: false))
    }

    static func write(_ image: NSBitmapImageRep, _ path: String) throws {
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func testEveryStateIsDrawn() throws {
        let environment = ProcessInfo.processInfo.environment
        for scene in Self.scenes {
            let reference = environment["ORCHESTRATOR_RT_MOCKUP"].flatMap {
                NSBitmapImageRep.imageReps(withContentsOfFile: "\($0)/\(scene.name).png")?.first as? NSBitmapImageRep
            }
            for dark in [true, false] {
                let (image, stage) = try Self.shot(scene, dark: dark, reference: reference, page: true)
                XCTAssertEqual(stage.frames.cards.count, scene.agents.count)
                guard let directory = environment["ORCHESTRATOR_RT_UI_SHOTS"] else { continue }
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try Self.write(image, "\(directory)/\(scene.name)-\(dark ? "dark" : "light").png")
            }
        }
    }

    /// The boxes of the mockup, to a tenth of a point.
    func testEverythingStandsWhereTheMockupHasIt() throws {
        let (_, stage) = try Self.shot(Self.scenes[4], dark: true, reference: nil, page: false)
        func onPage(_ r: CGRect) -> [Double] {
            [r.minX + Self.window.minX, r.minY + Self.window.minY, r.width, r.height].map { (Double($0) * 10).rounded() / 10 }
        }
        XCTAssertEqual(onPage(stage.frames.cards["w1:renderer"]!), [55, 110, 125.8, 122])
        XCTAssertEqual(onPage(stage.frames.pane), [55, 314, 1330, 437])
        XCTAssertEqual(onPage(stage.frames.bar), [55, 765, 1330, 53])
        let (_, asks) = try Self.shot(Self.scenes[3], dark: true, reference: nil, page: false)
        XCTAssertEqual(onPage(asks.frames.cards["w1:tests"]!), [55 + 2 * 133.8, 110, 125.8, 134])
        XCTAssertEqual(onPage(asks.frames.pane), [55, 326, 1330, 393.5])
    }

    /// The backdrop and every pane in under a millisecond, on the GPU.
    func testTheWorldIsCheap() throws {
        let renderer = try XCTUnwrap(WorldRenderer(device: MTLCreateSystemDefaultDevice()))
        let scale: CGFloat = 2
        for (name, size) in [("window", Self.window.size), ("5K", NSSize(width: 2560, height: 1440))] {
            let stage = try Composite(Self.model(Self.scenes[4]), size: size, dark: true).stage
            let frame = WorldRenderer.Frame(size: size, scale: scale, dark: true)
            let texture = try XCTUnwrap(renderer.device.makePicture(Int(frame.size.width * scale), Int(frame.size.height * scale)))
            var times: [Double] = []
            for _ in 0..<160 {
                let buffer = try XCTUnwrap(renderer.draw(stage.shownPanes, frame, into: texture))
                buffer.waitUntilCompleted()
                times.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            }
            // The GPU lowers its clock when it has little to do, which doubles
            // the time. The least is what the work costs.
            let least = times.min()!
            print(String(format: "world %@: least %.2f ms, middle %.2f ms", name, least, times.sorted()[80]))
            XCTAssertLessThan(least, 1, name)
            XCTAssertEqual(renderer.fieldsDrawn, name == "window" ? 1 : 2, "the field is drawn once")
        }
    }
}
