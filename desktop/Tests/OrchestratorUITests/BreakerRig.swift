import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

struct Violation: Equatable {
    /// What kind of fault it is. A case is made smaller as long as this stays.
    var kind: String
    var detail: String
}

/// The app's real window, off screen and never ordered in, with what it draws.
@MainActor
final class BreakerRig {
    static let renderer = WorldRenderer(device: MTLCreateSystemDefaultDevice())
    static let lights = StrandRenderer(device: MTLCreateSystemDefaultDevice())

    let model: AppModel
    let stage: StageView
    private(set) var dark: Bool
    let scale: CGFloat
    private let view: NSView
    private let window: NSWindow
    var size: CGSize { view.bounds.size }
    private(set) var time = 1000.0

    init(size: CGSize, scale: CGFloat, dark: Bool, moves: Bool, solid: Bool = false, moreContrast: Bool = false, eases: Bool = false, screen: String = "") throws {
        Probes.on = true
        Probes.hosts = [:]
        // Before anything is born, or it has the time of another clock.
        StrandField.clock = { 1000 }
        self.dark = dark
        self.scale = scale
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = ["w1:p1": screen]
        model = AppModel(
            store: store, pool: pool, defaults: UserDefaults(suiteName: "breaker")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
        view = NSHostingView(rootView: MainView(model: model, now: PictureTests.now, scale: scale))
        view.frame = NSRect(origin: .zero, size: size)
        window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        stage = try XCTUnwrap(MockupGateTests.find(StageView.self, in: view))
        stage.isShown = { moves }
        if solid { stage.settings.surfaces.reduceTransparency = true }
        if moreContrast { stage.settings.surfaces.moreContrast = true }
        // Fades of SwiftUI run on the wall's clock and the stage on the rig's, so
        // together they would show what no one sees. BreakerMotionTests has both on one.
        stage.settings.isSeen = eases
        turn()
        model.focusMessage()
    }

    func close() {
        model.saveMessagesNow()
        model.pool.closeAll()
        window.contentView = nil
        StrandField.clock = nil
    }

    /// Lets everything that was asked for be laid out.
    func turn(_ times: Int = 2) {
        for _ in 0..<times {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }

    func resize(_ size: CGSize) {
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        // The stage has its size after a turn, as on the display's next frame.
        for _ in 0..<20 where stage.bounds.size != size { turn(1) }
    }

    /// One frame of the display.
    func frame(_ step: Double = 1.0 / 120) -> Bool {
        time += step
        StrandField.clock = { [time] in time }
        return model.strands.advance(time) && !model.strands.isCalm
    }

    /// One tick of a display that fires once in `seconds`, as the real window's did
    /// while the app was not active: the wall's clock runs, the stage sees one frame.
    func tick(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        time += seconds
        StrandField.clock = { [time] in time }
        _ = model.strands.advance(time)
        view.layoutSubtreeIfNeeded()
    }

    /// Runs for so long by the wall's clock, as a display would.
    func live(_ seconds: Double, _ look: (Double) throws -> Void = { _ in }) rethrows {
        let began = CACurrentMediaTime(), start = time
        while CACurrentMediaTime() - began < seconds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            time = start + CACurrentMediaTime() - began
            StrandField.clock = { [time] in time }
            _ = model.strands.advance(time)
            view.layoutSubtreeIfNeeded()
            try look(CACurrentMediaTime() - began)
        }
    }

    // MARK: What there is

    struct Card { var id: String; var frame: CGRect; var host: NSView; var card: AgentCard }

    var cards: [Card] {
        let hosts = MockupGateTests.findAll(NSHostingView<Staged<AgentCard>>.self, in: view)
        return hosts.compactMap { host in
            guard let around = host.superview, around.superview?.isHidden != true else { return nil }
            let frame = around.convert(around.bounds, to: stage)
            return Card(id: host.rootView.content.row.id, frame: frame, host: host, card: host.rootView.content)
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// What VoiceOver is told in a view, and what shows under the pointer. Nil
    /// where AppKit does not give it away.
    func spoken(_ view: NSView) -> [String] {
        func labels(_ element: Any, _ depth: Int) -> [String] {
            guard depth < 8, let item = element as? NSAccessibilityProtocol else { return [] }
            return [item.accessibilityLabel()].compactMap { $0 } + (item.accessibilityChildren() ?? []).flatMap { labels($0, depth + 1) }
        }
        return labels(view, 0)
    }

    func hover(_ view: NSView) -> [String] {
        [view.toolTip].compactMap { $0 } + view.subviews.flatMap { hover($0) }
    }

    var root: NSView { view }

    var strip: NSView? { MockupGateTests.findAll(NSHostingView<Staged<StripView>>.self, in: view).first }

    /// Whether the count at an edge is warm, for one that asks and is out of sight.
    func countWaits(left: Bool) -> Bool {
        MockupGateTests.findAll(NSHostingView<Staged<EdgeCount>>.self, in: view).first { $0.rootView.content.isLeft == left }?.rootView.content.waits ?? false
    }

    /// What a click on a count at the row's edge does.
    func clickCount(left: Bool) {
        MockupGateTests.findAll(NSHostingView<Staged<EdgeCount>>.self, in: view).first { $0.rootView.content.isLeft == left }?.rootView.content.act()
    }

    /// Cards drawn in the window at a place that is not theirs.
    var ghosts: [String] {
        let row = stage.frames.row
        return cards.filter { card in
            guard let around = card.host.superview, !around.isHidden, around.alphaValue > 0.1, let end = model.strands.ends[card.id] else { return false }
            return card.frame.width > 4 && card.frame.minX < row.maxX && card.frame.maxX > row.minX
                && max(abs(end.midX - card.frame.midX), abs(end.maxY - card.frame.maxY)) > 1
        }.map { "\($0.card.row.name) drawn at \(Int($0.frame.minX)), belongs at \(Int(model.strands.ends[$0.id]!.minX))" }
    }

    var terminal: TerminalHost? { MockupGateTests.findAll(TerminalHost.self, in: view).first { $0.paneID == "w1:p1" } }
    var said: [SaidView] { MockupGateTests.findAll(SaidView.self, in: view) }

    // MARK: Pictures

    /// What a view draws, on nothing. Rows of pixels from the top.
    func ink(_ view: NSView, _ scale: CGFloat = 2) -> Pixels? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = size
        memset(bitmap.bitmapData!, 0, bitmap.bytesPerRow * bitmap.pixelsHigh)
        window.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        return Pixels(bitmap, scale)
    }

    func worldImage(_ scale: CGFloat) -> CGImage? {
        Self.renderer?.image(
            stage.shownPanes, .init(size: size, scale: scale, dark: dark, flat: stage.settings.surfaces.isSolid, drift: stage.drift))
    }

    /// The window as a person would see it.
    func picture(_ scale: CGFloat = 2) throws -> NSBitmapImageRep {
        let place = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let world = worldImage(scale) { context.draw(world, in: place) }
        let worlds = MockupGateTests.findAll(WorldView.self, in: view) as [NSView]
        worlds.forEach { $0.isHidden = true }
        defer { worlds.forEach { $0.isHidden = false } }
        let text = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        memset(text.bitmapData!, 0, text.bytesPerRow * text.pixelsHigh)
        window.appearance?.performAsCurrentDrawingAppearance {
            // The terminal is in the view tree, shifted by its layer while it moves.
            view.cacheDisplay(in: view.bounds, to: text)
        }
        text.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        if !model.paletteShown, let lights = Self.lights?.image(
            model.strands, .init(size: size, scale: scale, now: time, dark: dark, still: false))
        { context.draw(lights, in: place) }
        return NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
    }
}

/// Pixels read fast, by points from the top left.
struct Pixels {
    let bitmap: NSBitmapImageRep
    let scale: CGFloat
    private let bytes: UnsafeMutablePointer<UInt8>
    var width: Int { bitmap.pixelsWide }
    var height: Int { bitmap.pixelsHigh }

    init(_ bitmap: NSBitmapImageRep, _ scale: CGFloat) {
        self.bitmap = bitmap
        self.scale = scale
        bytes = bitmap.bitmapData!
    }

    func at(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
        let p = bytes + y * bitmap.bytesPerRow + x * (bitmap.bitsPerPixel / 8)
        return (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255, bitmap.samplesPerPixel > 3 ? Double(p[3]) / 255 : 1)
    }

    func hasInk(_ rect: CGRect, over least: Double = 0.25) -> Bool {
        let x0 = max(0, Int(rect.minX * scale)), x1 = min(width, Int((rect.maxX * scale).rounded(.up)))
        let y0 = max(0, Int(rect.minY * scale)), y1 = min(height, Int((rect.maxY * scale).rounded(.up)))
        guard x0 < x1, y0 < y1 else { return false }
        for y in y0..<y1 { for x in x0..<x1 where at(x, y).a > least { return true } }
        return false
    }

    static func luminance(_ c: (r: Double, g: Double, b: Double, a: Double)) -> Double {
        func part(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(c.r) + 0.7152 * part(c.g) + 0.0722 * part(c.b)
    }
}
