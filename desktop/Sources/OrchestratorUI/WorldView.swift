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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metal.device = renderer?.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 2
        // Panes and the text on them move in the same frame.
        metal.presentsWithTransaction = true
        layer?.addSublayer(metal)
        if renderer == nil { Log.shared.error("world: no renderer") }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
        guard let drawable = metal.nextDrawable() else { return }
        guard let buffer = renderer.draw(panes, frame, into: drawable.texture) else { return }
        buffer.waitUntilScheduled()
        drawable.present()
        shown = (panes, frame)
        Self.drawn += 1
    }
}
