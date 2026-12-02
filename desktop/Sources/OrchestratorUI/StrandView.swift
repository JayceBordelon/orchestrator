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
    private var watchers: [NSObjectProtocol] = []
    /// Pictures drawn, and the time between those that followed each other.
    static var drawn = 0
    static var gaps: [Double] = []
    private var lastDrawn = 0.0
    /// The time between ticks while something moves, for a run with a window.
    static var ticks: [Double] = []
    /// When each of those ended.
    static var tickEnds: [Double] = []
    /// What stood around a long wait between two ticks, for a run with a window.
    static var waits: [String] = []
    private var lastTick = 0.0
    /// When each picture that is not on the screen yet was sent. Asking for one
    /// more than the layer can give waits up to a second on the main thread, and
    /// every motion waits with it.
    private var onTheirWay: [Double] = []
    /// How long the last ask for a drawable took.
    private var drawableTook = 0.0

    init(field: StrandField) {
        self.field = field
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = renderer?.device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        metal.framebufferOnly = true
        // Each is as large as the layer. One on the screen, one on its way and one
        // to draw into, so drawing never waits for the screen.
        metal.maximumDrawableCount = 3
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
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        guard let window else { return }
        // In sight again, or on another display, it gets a link for that display.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification] {
            watchers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.window?.occlusionState.contains(.visible) == true { self?.renewLink() }
                    self?.schedule()
                }
            })
        }
        renewLink()
        schedule()
    }

    /// A link made while the window was on no display, or on another one, may tick
    /// slowly or not at all. Whether the app is active or the window key does not
    /// matter: what can be seen runs at the screen's rate.
    /// Whether it runs with the display now, for tests.
    var runsWithTheDisplay: Bool { link?.isPaused == false }

    private func renewLink() {
        link?.invalidate()
        let made = displayLink(target: self, selector: #selector(tick))
        made.isPaused = true
        made.add(to: .main, forMode: .common)
        link = made
        rate = 0
        onTheirWay = []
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
        if TestRun.isOn, !field.isCalm, lastTick > 0, Self.ticks.count < 20_000 {
            Self.ticks.append(now - lastTick)
            Self.tickEnds.append(now)
            if now - lastTick > 0.1, Self.waits.count < 20 {
                Self.waits.append(String(
                    format: "%.0f ms ending at %.2f, drawable took %.0f ms, seen %@, link ran %@, pictures on their way %d, key %@, active %@", (now - lastTick) * 1000, now, drawableTook * 1000,
                    window?.occlusionState.contains(.visible) == true ? "yes" : "no", runsWithTheDisplay ? "yes" : "no",
                    onTheirWay.count, window?.isKeyWindow == true ? "yes" : "no", NSApp.isActive ? "yes" : "no"))
            }
        }
        lastTick = now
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
        // One that never showed is not waited for longer than a second.
        onTheirWay.removeAll { now - $0 > 1 }
        guard onTheirWay.count < metal.maximumDrawableCount - 1 else { return }
        let asked = CACurrentMediaTime()
        let next = metal.nextDrawable()
        drawableTook = CACurrentMediaTime() - asked
        guard let drawable = next else { return }
        onTheirWay.append(now)
        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async { if self?.onTheirWay.isEmpty == false { self?.onTheirWay.removeFirst() } }
        }
        let frame = StrandRenderer.Frame(
            size: bounds.size, scale: metal.contentsScale, now: now, dark: isDark, still: isStill)
        _ = renderer.draw(field, frame, into: drawable.texture) { $0.present(drawable) }
        Self.drawn += 1
        guard TestRun.isOn else { return }
        if now - lastDrawn < 0.1, Self.gaps.count < 20_000 { Self.gaps.append(now - lastDrawn) }
        lastDrawn = now
    }
}
