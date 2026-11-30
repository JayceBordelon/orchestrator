import AppKit
import BuildCore
import Metal
import QuartzCore
import SwiftUI

struct PortKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { first, _ in first }
    }
}

extension View {
    /// Where a strand ends. `@master`, `@detail` and `@column` are the panes.
    func port(_ ids: String...) -> some View { ports(ids) }

    func ports(_ ids: [String]) -> some View {
        background(
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Theme.clear.preference(
                    key: PortKey.self, value: Dictionary(ids.map { ($0, frame) }) { first, _ in first })
            })
    }
}

/// What the strands show. It only wakes the layer, SwiftUI never redraws for it.
@MainActor
public final class StrandField: ObservableObject {
    private(set) var ports: [String: CGRect] = [:]
    private(set) var space = StrandSpace()
    private(set) var states: [String: RowState] = [:]
    private(set) var queue = PulseQueue()
    private(set) var held: Set<String> = []
    private(set) var lit: [String: Double] = [:]
    private(set) var born: [String: Double] = [:]
    /// Where the ends are drawn. They follow their cards.
    private(set) var ends: [String: CGRect] = [:]
    private var speed: [String: SIMD4<Double>] = [:]
    /// Agents that are gone, whose strands draw back.
    private(set) var leaving: [String: (card: CGRect, at: Double, tone: SIMD4<Double>)] = [:]
    /// The color of each strand now, on its way to that of its state.
    private(set) var tones: [String: SIMD4<Double>] = [:]
    var dark = true
    private var last = 0.0
    /// How many cards are above and below what the column shows.
    @Published private(set) var outside = Outside()

    struct Outside: Equatable { var above = 0, below = 0 }

    var wake: () -> Void = {}
    /// Called with each pulse that starts, for the menu bar and VoiceOver.
    var onPulse: (Pulse) -> Void = { _ in }

    static var now: Double { CACurrentMediaTime() }

    func place(_ found: [String: CGRect]) {
        guard found != ports else { return }
        let before = ports
        ports = found
        space = StrandSpace(
            master: found["@master"] ?? .zero, detail: found["@detail"], column: found["@column"] ?? .zero,
            right: found["@right"]?.maxX ?? 0)
        follow(found, from: before)
        let cards = states.keys.compactMap { found[$0] }
        let next = Outside(
            above: cards.filter { $0.midY < space.column.minY }.count,
            below: cards.filter { $0.midY > space.column.maxY }.count)
        if next != outside { outside = next }
        wake()
    }

    /// Scrolling and a moved window take the ends along at once. What moves by
    /// itself is followed softly.
    private func follow(_ found: [String: CGRect], from before: [String: CGRect]) {
        let moves = states.keys.compactMap { id -> CGVector? in
            guard let a = before[id], let b = found[id] else { return nil }
            return CGVector(dx: b.minX - a.minX, dy: b.minY - a.minY)
        }
        let together = moves.first.map { first in
            moves.allSatisfy { abs($0.dx - first.dx) < 0.5 && abs($0.dy - first.dy) < 0.5 }
        } ?? false
        for id in states.keys {
            guard let target = found[id] else {
                ends[id] = nil
                continue
            }
            guard let shown = ends[id] else {
                ends[id] = target
                continue
            }
            if together, let move = moves.first { ends[id] = shown.offsetBy(dx: move.dx, dy: move.dy) }
        }
    }

    func follow(_ rows: [AgentRow]) {
        let next = Dictionary(rows.map { ($0.id, $0.state) }) { first, _ in first }
        let now = Self.now
        for id in states.keys where next[id] == nil {
            if let card = ends[id] { leaving[id] = (card, now, tones[id] ?? .zero) }
            ends[id] = nil
            speed[id] = nil
            tones[id] = nil
        }
        // One that came while the app looked grows its strand.
        if !states.isEmpty || wasFollowed {
            for id in next.keys where states[id] == nil { born[id] = now }
        }
        wasFollowed = true
        states = next
        queue.keep(Set(states.keys))
        wake()
    }

    private var wasFollowed = false

    /// The color of a state at rest, with its strength.
    func rest(_ state: RowState) -> SIMD4<Double> {
        let waits = state == .needsYou
        let color = waits ? Theme.signal(.question, dark: dark) : Theme.strand(dark: dark)
        let alpha = waits ? Theme.Strand.waiting : state == .done ? Theme.Strand.done : Theme.Strand.rest
        return SIMD4<Double>(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent), alpha)
    }

    /// Moves ends and colors by one step. True while any is on its way.
    private func settle(_ step: Double) -> Bool {
        var moves = false
        for (id, state) in states {
            let want = rest(state)
            let have = tones[id] ?? want
            let next = have + (want - have) * (1 - exp(-Theme.Motion.cross * step))
            let far = (want - next).max() > 0.004 || (next - want).max() > 0.004
            tones[id] = far ? next : want
            moves = moves || far
            guard let target = ports[id], let shown = ends[id] else { continue }
            let to = SIMD4<Double>(Double(target.minX), Double(target.minY), Double(target.width), Double(target.height))
            let at = SIMD4<Double>(Double(shown.minX), Double(shown.minY), Double(shown.width), Double(shown.height))
            // Critically damped, exact for any step.
            let w = Theme.Motion.spring
            let gap = at - to, v = speed[id] ?? .zero
            let k = (v + gap * w) * step
            let fade = exp(-w * step)
            let place = to + (gap + k) * fade
            let left = place - to
            if max(left.max(), -left.min()) < 0.2 {
                ends[id] = target
                speed[id] = nil
            } else {
                ends[id] = CGRect(x: place.x, y: place.y, width: place.z, height: place.w)
                speed[id] = (v - k * w) * fade
                moves = true
            }
        }
        return moves
    }

    func hold(_ ids: Set<String>) {
        guard ids != held else { return }
        held = ids
        wake()
    }

    func send(_ pulse: Pulse) {
        let now = Self.now
        if pulse.kind == .spawn, case let .agent(id) = pulse.to, states[id] != nil, born[id] == nil { born[id] = now }
        queue.add(pulse, at: now)
        onPulse(pulse)
        wake()
    }

    /// Moves on to `now`. False when nothing moves any more.
    func advance(_ now: Double) -> Bool {
        let step = min(max(now - last, 0), 1.0 / 30)
        last = now
        let settles = settle(step == 0 ? 1.0 / 120 : step)
        leaving = leaving.filter { now - $0.value.at < Theme.Motion.leave }
        queue.drop(at: now)
        for moving in queue.alive where now - moving.start >= moving.pulse.duration * 0.8 {
            for case let .agent(id) in [moving.pulse.from, moving.pulse.to] where !moving.pulse.isFaint {
                lit[id] = now
            }
        }
        lit = lit.filter { now - $0.value < Theme.Motion.linger + Theme.Motion.settle }
        born = born.filter { now - $0.value < Theme.Motion.travel }
        return settles || !leaving.isEmpty || !queue.isEmpty || !lit.isEmpty || !born.isEmpty
    }

    /// 1 just after light passed, then 0.
    func glow(_ id: String, _ now: Double) -> Double {
        guard let at = lit[id] else { return 0 }
        return 1 - min(1, max(0, (now - at - Theme.Motion.linger) / Theme.Motion.settle))
    }

    func line(_ pulse: Pulse) -> [CGPoint]? {
        switch (pulse.from, pulse.to) {
        case (.master, .master): nil
        case let (.master, .agent(id)): ends[id].map { space.path(to: $0) }
        case let (.agent(id), .master): ends[id].map { space.path(to: $0).reversed() }
        case let (.agent(a), .agent(b)):
            if let from = ends[a], let to = ends[b] { space.path(from: from, to: to) } else { nil }
        }
    }
}

/// One corner of a ribbon. `offset` is the distance to the middle of the light
/// and `soft` how far it reaches.
struct StrandVertex: Equatable {
    var position: SIMD2<Float>
    var offset: SIMD2<Float>
    var color: SIMD4<Float>
    var soft: Float
}

/// Everything drawn, as a pure function of the field and a time.
@MainActor
enum StrandScene {
    static func vertices(_ field: StrandField, now: Double, dark: Bool, still: Bool) -> [StrandVertex] {
        guard field.space.master != .zero else { return [] }
        var out: [StrandVertex] = []
        for (id, state) in field.states.sorted(by: { $0.key < $1.key }) {
            guard let card = field.ends[id] else { continue }
            let line = Measured(field.space.path(to: card))
            let rest = field.tones[id] ?? field.rest(state)
            let color = NSColor(srgbRed: rest.x, green: rest.y, blue: rest.z, alpha: 1)
            var alpha = rest.w + field.glow(id, now) * Theme.Strand.glow
            if field.held.contains(id) { alpha = max(alpha, Theme.Strand.held) }
            var grown: CGFloat = 1
            if let born = field.born[id], !still {
                grown = CGFloat(ease((now - born) / Theme.Motion.travel))
            }
            ribbon(line, 0, grown, Float(Theme.Stroke.strand), &out) { _ in tone(color, alpha) }
            if grown >= 1 {
                spot(line.at(1), Float(Theme.Stroke.port), tone(color, min(1, alpha * 2)), &out)
            }
        }
        // One that left takes its strand back.
        for (_, gone) in field.leaving.sorted(by: { $0.key < $1.key }) {
            let t = min(1, max(0, (now - gone.at) / Theme.Motion.leave))
            let color = NSColor(srgbRed: gone.tone.x, green: gone.tone.y, blue: gone.tone.z, alpha: 1)
            let line = Measured(field.space.path(to: gone.card))
            ribbon(line, 0, still ? 1 : 1 - CGFloat(ease(t)), Float(Theme.Stroke.strand), &out) { _ in
                tone(color, gone.tone.w * (1 - t * 0.5))
            }
        }
        if !field.states.isEmpty {
            spot(
                field.space.port, Float(Theme.Stroke.port),
                tone(Theme.signal(.prompt, dark: dark), field.queue.alive.isEmpty ? 0.35 : 0.8), &out)
        }
        for moving in field.queue.alive {
            guard moving.pulse.kind != .spawn, let points = field.line(moving.pulse) else { continue }
            stream(Measured(points), moving, now, dark, still, &out)
        }
        return out
    }

    /// Light that flows, not a ball: an even ribbon that fades in at its head
    /// and out along its tail.
    private static func stream(
        _ line: Measured, _ moving: PulseQueue.Moving, _ now: Double, _ dark: Bool, _ still: Bool,
        _ out: inout [StrandVertex]
    ) {
        let pulse = moving.pulse
        let t = (now - moving.start) / pulse.duration
        guard t >= 0 else { return }
        let color = Theme.signal(pulse.kind, dark: dark)
        let full = pulse.isFaint ? Theme.Strand.faint : 1
        if still {
            let fade = 1 - min(1, max(0, (now - moving.start - Theme.Motion.linger) / Theme.Motion.settle))
            ribbon(line, 0, 1, Float(Theme.Stroke.strand), &out) { _ in tone(color, 0.7 * full * fade) }
            return
        }
        let length = CGFloat(pulse.length)
        // The tail runs out at the end of the way.
        let head = CGFloat(ease(min(1, t))) * (1 + length)
        let end = min(1, head), start = max(0, head - length)
        guard end > start else { return }
        func shape(_ at: CGFloat) -> Double {
            let back = Double((at - (head - length)) / length)
            return smooth(back / 0.7) * smooth((1 - back) / 0.3)
        }
        ribbon(line, start, end, Float(Theme.Strand.halo), &out) { tone(color, 0.22 * full * shape($0)) }
        ribbon(line, start, end, Float(Theme.Stroke.pulse) / 2, &out) { tone(color, 0.95 * full * shape($0)) }
    }

    static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    static func smooth(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }

    /// Premultiplied.
    private static func tone(_ color: NSColor, _ alpha: Double) -> SIMD4<Float> {
        let a = Float(min(1, max(0, alpha)))
        return SIMD4(
            Float(color.redComponent) * a, Float(color.greenComponent) * a, Float(color.blueComponent) * a, a)
    }

    private static func ribbon(
        _ line: Measured, _ from: CGFloat, _ to: CGFloat, _ soft: Float, _ out: inout [StrandVertex],
        _ color: (CGFloat) -> SIMD4<Float>
    ) {
        guard to > from, line.length > 0 else { return }
        let steps = min(96, max(8, Int(line.length * (to - from) / 4)))
        let reach = soft * 2.2
        var last: (StrandVertex, StrandVertex)?
        for step in 0...steps {
            let at = from + (to - from) * CGFloat(step) / CGFloat(steps)
            let p = line.at(at), a = line.at(at - 0.004), b = line.at(at + 0.004)
            let run = max(hypot(b.x - a.x, b.y - a.y), 0.0001)
            let normal = SIMD2(Float(-(b.y - a.y) / run), Float((b.x - a.x) / run))
            let middle = SIMD2(Float(p.x), Float(p.y))
            let tint = color(at)
            let left = StrandVertex(
                position: middle + normal * reach, offset: SIMD2(reach, 0), color: tint, soft: soft)
            let right = StrandVertex(
                position: middle - normal * reach, offset: SIMD2(-reach, 0), color: tint, soft: soft)
            if let last { out += [last.0, last.1, left, left, last.1, right] }
            last = (left, right)
        }
    }

    private static func spot(_ at: CGPoint, _ soft: Float, _ color: SIMD4<Float>, _ out: inout [StrandVertex]) {
        let reach = soft * 2.2
        let corners: [SIMD2<Float>] = [[-1, -1], [1, -1], [-1, 1], [-1, 1], [1, -1], [1, 1]]
        out += corners.map {
            StrandVertex(
                position: SIMD2(Float(at.x), Float(at.y)) + $0 * reach, offset: $0 * reach, color: color,
                soft: soft / 1.6)
        }
    }
}

/// The one layer all strands are in. It draws when something changed and runs
/// with the display only while light moves.
final class StrandView: NSView {
    private let field: StrandField
    private let metal = CAMetalLayer()
    private var pipeline: MTLRenderPipelineState?
    private var commands: MTLCommandQueue?
    private var buffers: [MTLBuffer] = []
    private var turn = 0
    private var link: CADisplayLink?
    private var scheduled = false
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

    /// Only as wide as strands can be, from master's edge to the right. The
    /// layer's pictures are its largest memory.
    private var area: CGRect {
        let left = min(max(field.space.master.maxX - 16, 0), max(bounds.width - 1, 0)).rounded(.down)
        return CGRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
    }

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
        link?.isPaused = !moves || !visible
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
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        Self.drawn += 1
        if TestRun.isOn {
            if now - lastDrawn < 0.1, Self.gaps.count < 20_000 { Self.gaps.append(now - lastDrawn) }
            lastDrawn = now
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

struct Strands: NSViewRepresentable {
    let field: StrandField
    func makeNSView(context: Context) -> StrandView { StrandView(field: field) }
    func updateNSView(_ view: StrandView, context: Context) {}
}

/// How many cards are out of sight, at the edge their strands run to.
struct OutsideCounts: View {
    @ObservedObject var field: StrandField

    var body: some View {
        let space = field.space
        ZStack(alignment: .topLeading) {
            if field.outside.above > 0 { count(field.outside.above, "above", at: space.column.minY + 4) }
            if field.outside.below > 0 { count(field.outside.below, "below", at: space.column.maxY - 20) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func count(_ number: Int, _ word: String, at y: CGFloat) -> some View {
        Fit("\(number)", .small, color: Theme.muted, whole: true)
            .accessibilityLabel("\(number) agents \(word)")
            .offset(x: field.space.column.minX - 18, y: y)
    }
}
