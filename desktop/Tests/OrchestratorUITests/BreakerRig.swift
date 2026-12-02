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

/// Finding views and keeping pictures, for every test that draws.
enum Shots {
    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? { findAll(type, in: view).first }
    static func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findAll(type, in: $0) }
    }

    static func write(_ image: NSBitmapImageRep, _ path: String) throws {
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// The app's real window, off screen and never ordered in, with what it draws.
@MainActor
final class BreakerRig {
    let model: AppModel
    private(set) var dark: Bool
    let scale: CGFloat
    private let view: NSView
    private let window: NSWindow
    var size: CGSize { view.bounds.size }
    private(set) var time = 1000.0

    init(size: CGSize, scale: CGFloat, dark: Bool, moves: Bool = false, screen: String = "") throws {
        Probes.on = true
        Probes.hosts = [:]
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
        view.appearance = window.appearance
        window.contentView = view
        turn()
        model.focusMessage()
    }

    func close() {
        model.saveMessagesNow()
        model.pool.closeAll()
        window.contentView = nil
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
        turn(3)
    }

    /// Runs for so long by the wall's clock, as a display would.
    func live(_ seconds: Double, _ look: (Double) throws -> Void = { _ in }) rethrows {
        let began = CACurrentMediaTime(), start = time
        while CACurrentMediaTime() - began < seconds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            time = start + CACurrentMediaTime() - began
            view.layoutSubtreeIfNeeded()
            try look(CACurrentMediaTime() - began)
        }
    }

    // MARK: What there is

    /// What VoiceOver is told in a view.
    func spoken(_ view: NSView) -> [String] {
        func labels(_ element: Any, _ depth: Int) -> [String] {
            guard depth < 12, let item = element as? NSAccessibilityProtocol else { return [] }
            return [item.accessibilityLabel()].compactMap { $0 } + (item.accessibilityChildren() ?? []).flatMap { labels($0, depth + 1) }
        }
        return labels(view, 0)
    }

    func hover(_ view: NSView) -> [String] {
        [view.toolTip].compactMap { $0 } + view.subviews.flatMap { hover($0) }
    }

    var root: NSView { view }

    /// The orchestrator's terminal. It is never in sight, so it is put in the window
    /// here, as an agent's is behind Show terminal.
    var terminal: TerminalHost? {
        let host = model.pool.host("w1:p1")
        if host.superview == nil {
            host.frame = view.bounds
            view.addSubview(host)
            turn(2)
        }
        return host
    }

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

    /// The window as a person would see it.
    func picture(_ scale: CGFloat = 2) throws -> NSBitmapImageRep {
        let text = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        window.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: text) }
        return text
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
