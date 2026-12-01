import AppKit
import BuildCore
import Metal
import QuartzCore

/// The one layer all strands are in. It draws when something changed and runs
/// with the display only while light moves.
final class StrandView: NSView {
    private let field: StrandField
    private let metal = CAMetalLayer()
    private var pipeline: MTLRenderPipelineState?
    private var ringPipeline: MTLRenderPipelineState?
    private var commands: MTLCommandQueue?
    private var buffers: [MTLBuffer] = []
    private var turn = 0
    private var link: CADisplayLink?
    private var scheduled = false
    private var lastRate: Float = 120
    private var watcher: NSObjectProtocol?
    /// Pictures drawn, and the time between those that followed each other.
    static var drawn = 0
    static var gaps: [Double] = []
    private var lastDrawn = 0.0

    static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct In { float2 position; float2 offset; float4 color; float soft; };
        struct Out { float4 position [[position]]; float2 offset; float4 color; float soft [[flat]]; };
        vertex Out strand_vertex(const device In *in [[buffer(0)]], constant float4 &area [[buffer(1)]], uint i [[vertex_id]]) {
            Out out;
            float2 p = (in[i].position - area.zw) / area.xy * 2 - 1;
            out.position = float4(p.x, -p.y, 0, 1);
            out.offset = in[i].offset; out.color = in[i].color; out.soft = in[i].soft;
            return out;
        }
        fragment float4 strand_fragment(Out in [[stage_in]]) {
            float d = length(in.offset) / in.soft;
            return in.color * exp(-d * d);
        }
        struct OrbitIn { float2 position; float across; float along; };
        struct OrbitOut { float4 position [[position]]; float across; float along; };
        struct Light { float4 area; float4 tail; float4 body; float4 head; float4 numbers; };
        vertex OrbitOut orbit_vertex(const device OrbitIn *in [[buffer(0)]], constant Light &l [[buffer(1)]], uint i [[vertex_id]]) {
            OrbitOut out;
            float2 p = (in[i].position - l.area.zw) / l.area.xy * 2 - 1;
            out.position = float4(p.x, -p.y, 0, 1);
            out.across = in[i].across; out.along = in[i].along;
            return out;
        }
        fragment float4 orbit_fragment(OrbitOut in [[stage_in]], constant Light &l [[buffer(1)]]) {
            float d = abs(in.across);
            float k = 1, e = 0.5;
            if (l.numbers.y > 0) {
                float back = fmod(l.numbers.x * l.numbers.z - in.along + 2 * l.numbers.z, l.numbers.z);
                k = 1 - back / l.numbers.y;
                if (k <= 0) discard_fragment();
                e = sin(M_PI_F * pow(k, 1.7));
            }
            // A thin bright line in a wide soft glow.
            float shape = 0.80 * exp(-d * d / 1.1) + 0.16 * exp(-d * d / 9.0) + 0.10 * exp(-d * d / 60.0);
            shape *= smoothstep(18.0, 12.0, d);
            float3 color = mix(l.tail.rgb, l.body.rgb, smoothstep(0.55, 0.8, k));
            color = mix(color, l.head.rgb, smoothstep(0.82, 0.96, k));
            if (l.numbers.y <= 0) color = l.tail.rgb;
            float a = shape * e * l.numbers.w;
            return float4(color * a, a);
        }
        """

    init(field: StrandField) {
        self.field = field
        super.init(frame: .zero)
        wantsLayer = true
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        metal.framebufferOnly = true
        // Each is as large as the layer. Two are enough for what is drawn here.
        metal.maximumDrawableCount = 2
        layer?.addSublayer(metal)
        commands = device.makeCommandQueue()
        let descriptor = MTLRenderPipelineDescriptor()
        let library = try? device.makeLibrary(source: Self.shader, options: nil)
        descriptor.vertexFunction = library?.makeFunction(name: "strand_vertex")
        descriptor.fragmentFunction = library?.makeFunction(name: "strand_fragment")
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library?.makeFunction(name: "orbit_vertex")
        descriptor.fragmentFunction = library?.makeFunction(name: "orbit_fragment")
        ringPipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        if pipeline == nil { Log.shared.error("strands: no pipeline") }
        field.wake = { [weak self] in self?.schedule() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fit()
        CATransaction.commit()
        schedule()
    }

    private var area: CGRect { bounds }

    private func fit() {
        let area = area
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: area.width * scale, height: area.height * scale)
        guard metal.frame != area || metal.drawableSize != size || metal.contentsScale != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = area
        metal.contentsScale = scale
        metal.drawableSize = size
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() { needsLayout = true }
    override func viewDidChangeEffectiveAppearance() { schedule() }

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
        made.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        made.isPaused = true
        made.add(to: .main, forMode: .common)
        link = made
        schedule()
    }

    /// Draws once, and goes on while something moves.
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.tick()
        }
    }

    @objc private func tick() {
        let now = StrandField.now
        let moves = field.advance(now)
        let visible = window?.occlusionState.contains(.visible) ?? false
        // A steady rim needs no pictures.
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let rimsRest = still && field.isCalm && field.orbits.values.allSatisfy { $0.strength >= 1 }
        link?.isPaused = !moves || !visible || rimsRest
        let rate: Float = !field.isCalm ? 120 : Power.isSaving ? 30 : 60
        if rate != lastRate {
            lastRate = rate
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 30), maximum: rate, preferred: rate)
        }
        // What no one can see is not drawn. It is when the window shows again.
        if visible { draw(now) }
    }

    private func draw(_ now: Double) {
        guard bounds.width > 1, bounds.height > 1, let pipeline, let commands, let device = metal.device else { return }
        fit()
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        field.dark = dark
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let vertices = Preferences.strands
            ? StrandScene.vertices(field, now: now, dark: dark, still: still) : []
        guard let drawable = metal.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !vertices.isEmpty, let data = room(for: vertices, device) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(data, offset: 0, index: 0)
            let area = area
            var place = SIMD4<Float>(Float(area.width), Float(area.height), Float(area.minX), Float(area.minY))
            encoder.setVertexBytes(&place, length: MemoryLayout.size(ofValue: place), index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
        }
        drawOrbits(encoder, dark: dark, still: still)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        Self.drawn += 1
        if TestRun.isOn {
            if now - lastDrawn < 0.1, Self.gaps.count < 20_000 { Self.gaps.append(now - lastDrawn) }
            lastDrawn = now
        }
    }

    private func drawOrbits(_ encoder: MTLRenderCommandEncoder, dark: Bool, still: Bool) {
        guard !field.orbits.isEmpty, let ringPipeline else { return }
        encoder.setRenderPipelineState(ringPipeline)
        let scale = metal.contentsScale
        let tones = Theme.orbit(dark: dark)
        func tone(_ c: NSColor) -> SIMD4<Float> {
            SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
        }
        for (id, orbit) in field.orbits.sorted(by: { $0.key < $1.key }) {
            // A card that is scrolled away takes its light along.
            let row = field.space.row.insetBy(dx: -20, dy: -20)
            let clip = (id == StrandField.orchestrator ? bounds : row).intersection(bounds)
            let x = Int(clip.minX * scale), y = Int(clip.minY * scale)
            let width = min(Int(clip.width * scale), Int(metal.drawableSize.width) - x)
            let height = min(Int(clip.height * scale), Int(metal.drawableSize.height) - y)
            guard !clip.isNull, width > 0, height > 0, x >= 0, y >= 0 else { continue }
            let vertices = OrbitRing.band(orbit.card, orbit.radius, reach: Theme.Orbit.reach)
            // `setVertexBytes` takes at most 4 KB.
            guard !vertices.isEmpty, vertices.count * MemoryLayout<OrbitVertex>.stride <= 4096 else { continue }
            let way = OrbitRing.length(orbit.card, orbit.radius)
            let rise = orbit.strength * orbit.strength * (3 - 2 * orbit.strength)
            var light = OrbitLight(
                area: SIMD4(Float(bounds.width), Float(bounds.height), 0, 0), tail: tone(tones.0), body: tone(tones.1),
                head: tone(tones.2),
                numbers: SIMD4(
                    Float(orbit.head), still ? -1 : Float(min(way * 0.42, Theme.Orbit.tail)), Float(way), Float(rise)))
            encoder.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height))
            encoder.setVertexBytes(vertices, length: vertices.count * MemoryLayout<OrbitVertex>.stride, index: 0)
            encoder.setVertexBytes(&light, length: MemoryLayout<OrbitLight>.stride, index: 1)
            encoder.setFragmentBytes(&light, length: MemoryLayout<OrbitLight>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices.count)
        }
    }

    /// Three buffers in turn, so none is written while the GPU reads it.
    private func room(for vertices: [StrandVertex], _ device: MTLDevice) -> MTLBuffer? {
        let bytes = vertices.count * MemoryLayout<StrandVertex>.stride
        turn = (turn + 1) % 3
        while buffers.count < 3 {
            guard let made = device.makeBuffer(length: 1 << 16, options: .storageModeShared) else { return nil }
            buffers.append(made)
        }
        if buffers[turn].length < bytes {
            guard let made = device.makeBuffer(length: bytes * 2, options: .storageModeShared) else { return nil }
            buffers[turn] = made
        }
        vertices.withUnsafeBytes { buffers[turn].contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        return buffers[turn]
    }
}
