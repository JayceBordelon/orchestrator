import AppKit
import OrchestratorCore
import QuartzCore

/// The one layer all strands are in. It draws when something changed and runs
/// with the display only while light moves.
final class StrandView: NSView {
    private let field: StrandField
    private let metal = CAMetalLayer()
    private let renderer = StrandRenderer(device: MTLCreateSystemDefaultDevice())
    private var link: CADisplayLink?
    private var isScheduled = false
    private var rate: Float = 120
    private var watcher: NSObjectProtocol?
    /// Pictures drawn, and the time between those that followed each other.
    static var drawn = 0
    static var gaps: [Double] = []
    private var lastDrawn = 0.0

    init(field: StrandField) {
        self.field = field
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = renderer?.device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        metal.framebufferOnly = true
        // Each is as large as the layer. Two are enough for what is drawn here.
        metal.maximumDrawableCount = 2
        layer?.addSublayer(metal)
        if renderer == nil { Log.shared.error("strands: no renderer") }
        field.wake = { [weak self] in self?.schedule() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        fit()
        schedule()
    }

    override func viewDidChangeBackingProperties() { needsLayout = true }
    override func viewDidChangeEffectiveAppearance() { schedule() }

    private func fit() {
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard metal.frame != bounds || metal.drawableSize != size || metal.contentsScale != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = bounds
        metal.contentsScale = scale
        metal.drawableSize = size
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        link?.invalidate()
        link = nil
        if let watcher { NotificationCenter.default.removeObserver(watcher) }
        watcher = nil
        guard let window else { return }
        watcher = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.schedule() } }
        let made = displayLink(target: self, selector: #selector(tick))
        made.isPaused = true
        made.add(to: .main, forMode: .common)
        link = made
        rate = 0
        schedule()
    }

    /// Draws once, and goes on while something moves.
    private func schedule() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isScheduled = false
            self?.tick()
        }
    }

    private var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    @objc private func tick() {
        let now = StrandField.now
        let moves = field.advance(now)
        let isSeen = window?.occlusionState.contains(.visible) ?? false
        // A steady rim needs no pictures.
        let rimsRest = (isStill || Power.isSaving && Power.isHot) && field.isCalm && field.orbits.values.allSatisfy { $0.strength >= 1 }
        link?.isPaused = !moves || !isSeen || rimsRest
        run(at: !field.isCalm ? 120 : Power.isSaving ? 30 : 60)
        // What no one can see is not drawn. It is when the window shows again.
        if isSeen { draw(now) }
    }

    private func run(at wanted: Float) {
        guard wanted != rate else { return }
        rate = wanted
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 30), maximum: rate, preferred: rate)
    }

    private func draw(_ now: Double) {
        guard bounds.width > 1, bounds.height > 1, let renderer else { return }
        fit()
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        field.dark = isDark
        guard let drawable = metal.nextDrawable() else { return }
        let frame = StrandRenderer.Frame(
            size: bounds.size, scale: metal.contentsScale, now: now, dark: isDark, still: isStill)
        _ = renderer.draw(field, frame, into: drawable.texture) { $0.present(drawable) }
        Self.drawn += 1
        guard TestRun.isOn else { return }
        if now - lastDrawn < 0.1, Self.gaps.count < 20_000 { Self.gaps.append(now - lastDrawn) }
        lastDrawn = now
    }
}
