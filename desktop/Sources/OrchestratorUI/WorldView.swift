import AppKit
import OrchestratorCore
import QuartzCore

/// The layer behind everything. It draws when a pane moved or changed its look,
/// and has nothing to do otherwise.
final class WorldView: NSView {
    private let metal = CAMetalLayer()
    private let renderer = WorldRenderer(device: MTLCreateSystemDefaultDevice())
    private var shown: (panes: [PanePart], frame: WorldRenderer.Frame)?
    private(set) var panes: [PanePart] = []
    /// Slow time. It only moves while something else is drawn anyway.
    var drift = 0.0
    static var drawn = 0
    /// When each picture that is not on the screen yet was sent. Asking for a drawable
    /// while the layer has none free waits up to a second on the main thread, and
    /// every motion with it.
    private var onTheirWay: [Double] = []
    /// A picture that was due while none was free, drawn when one is.
    private var isOwed = false
    /// Pictures sent, and those the screen took, for a run with a window.
    static var sent = 0, taken = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metal.device = renderer?.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        // One on the screen, one on its way and one to draw into, so drawing never
        // waits for the screen.
        metal.maximumDrawableCount = 3
        // Panes and the text on them move in the same frame.
        metal.presentsWithTransaction = true
        layer?.addSublayer(metal)
        if renderer == nil { Log.shared.error("world: no renderer") }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// Asks for a drawable that waited, for a run with a window.
    static var slow: [String] = []
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() { draw() }
    override func viewDidChangeBackingProperties() { draw() }

    var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private var flat = false

    func show(_ panes: [PanePart], flat: Bool) {
        self.panes = panes
        self.flat = flat
        draw()
    }

    override func layout() {
        super.layout()
        draw()
    }

    func draw() {
        guard let renderer, bounds.width > 1, bounds.height > 1, window?.occlusionState.contains(.visible) == true
        else { return }
        let scale = window?.backingScaleFactor ?? 2
        let frame = WorldRenderer.Frame(size: bounds.size, scale: scale, dark: isDark, flat: flat, drift: drift)
        if let shown, shown.panes == panes, shown.frame == frame { return }
        metal.frame = bounds
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        // One that never showed is not waited for longer than a second.
        let now = CACurrentMediaTime()
        onTheirWay.removeAll { now - $0 > 1 }
        guard onTheirWay.count < metal.maximumDrawableCount - 1 else {
            isOwed = true
            return
        }
        isOwed = false
        let asked = CACurrentMediaTime()
        let next = metal.nextDrawable()
        if TestRun.isOn, CACurrentMediaTime() - asked > 0.05, Self.slow.count < 40 {
            Self.slow.append(String(format: "world drawable took %.0f ms, ending at %.2f", (CACurrentMediaTime() - asked) * 1000, CACurrentMediaTime()))
        }
        guard let drawable = next else { return }
        guard let buffer = renderer.draw(panes, frame, into: drawable.texture) else { return }
        buffer.waitUntilScheduled()
        onTheirWay.append(now)
        Self.sent += 1
        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async {
                Self.taken += 1
                guard let self else { return }
                if !self.onTheirWay.isEmpty { self.onTheirWay.removeFirst() }
                if self.isOwed { self.draw() }
            }
        }
        drawable.present()
        shown = (panes, frame)
        Self.drawn += 1
    }
}
