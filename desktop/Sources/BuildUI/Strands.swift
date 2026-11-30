import AppKit
import IOKit.ps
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
    /// The lights that circle: where each head is as a share of its way, and
    /// how strong it is.
    private(set) var orbits: [String: Orbit] = [:]
    var masterWorks = false { didSet { if masterWorks != oldValue { wake() } } }

    struct Orbit: Equatable { var head: Double; var strength: Double; var card: CGRect; var radius: CGFloat }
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

    /// Moves every light by one step. A change of size moves none of them.
    private func circle(_ step: Double) -> Bool {
        var wanted: [String: (CGRect, CGFloat, Double)] = [:]
        if Preferences.glow {
            for (id, state) in states where state == .working {
                if let card = ends[id] { wanted[id] = (card, Theme.Radius.card, Theme.Orbit.card) }
            }
            if masterWorks, space.master != .zero {
                wanted["@master"] = (space.master, Theme.Radius.panel, Theme.Orbit.master)
            }
        }
        for (id, want) in wanted where orbits[id] == nil {
            orbits[id] = Orbit(head: .random(in: 0..<1), strength: 0, card: want.0, radius: want.1)
        }
        for id in orbits.keys {
            var orbit = orbits[id]!
            if let want = wanted[id] {
                orbit.card = want.0
            } else if let card = id == "@master" ? space.master : ends[id] {
                orbit.card = card
            }
            let way = OrbitRing.length(orbit.card, orbit.radius)
            let speed = wanted[id]?.2 ?? Theme.Orbit.card
            orbit.head = (orbit.head + speed * step / max(way, 1)).truncatingRemainder(dividingBy: 1)
            let change = step / Theme.Orbit.ease
            orbit.strength = min(1, max(0, orbit.strength + (wanted[id] == nil ? -change : change)))
            orbits[id] = wanted[id] == nil && orbit.strength <= 0 ? nil : orbit
        }
        return !orbits.isEmpty
    }

    /// Whether only lights circle, which needs fewer pictures a second.
    private(set) var isCalm = true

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
        let step = min(max(now - last, 0), 1.0 / 20)
        last = now
        let settles = settle(step == 0 ? 1.0 / 120 : step)
        let circles = circle(step == 0 ? 1.0 / 120 : step)
        leaving = leaving.filter { now - $0.value.at < Theme.Motion.leave }
        queue.drop(at: now)
        for moving in queue.alive where now - moving.start >= moving.pulse.duration * 0.8 {
            for case let .agent(id) in [moving.pulse.from, moving.pulse.to] where !moving.pulse.isFaint {
                lit[id] = now
            }
        }
        lit = lit.filter { now - $0.value < Theme.Motion.linger + Theme.Motion.settle }
        born = born.filter { now - $0.value < Theme.Motion.travel }
        isCalm = !settles && leaving.isEmpty && queue.isEmpty && lit.isEmpty && born.isEmpty
        return !isCalm || circles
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

/// A closed band around a card. The way along it is in the corners, the light
/// on it is made by the GPU.
struct OrbitVertex: Equatable {
    var position: SIMD2<Float>
    /// Out from the edge, in points, and along it.
    var across: Float
    var along: Float
}

struct OrbitLight {
    var area: SIMD4<Float>
    var tail: SIMD4<Float>
    var body: SIMD4<Float>
    var head: SIMD4<Float>
    /// Head, length of the tail, length of the way, strength. A negative tail
    /// is a steady rim.
    var numbers: SIMD4<Float>
}

enum OrbitRing {
    static func length(_ r: CGRect, _ radius: CGFloat) -> Double {
        let radius = min(radius, min(r.width, r.height) / 2)
        return Double(2 * (r.width + r.height) - 8 * radius + 2 * .pi * radius)
    }

    /// Clockwise from the top left, y down.
    static func band(_ r: CGRect, _ radius: CGFloat, reach: Float) -> [OrbitVertex] {
        let radius = min(radius, min(r.width, r.height) / 2)
        guard radius > 0, r.width > 2 * radius - 0.1, r.height > 2 * radius - 0.1 else { return [] }
        var line: [(point: CGPoint, out: CGVector, along: CGFloat)] = []
        var along: CGFloat = 0
        func corner(_ center: CGPoint, _ from: CGFloat) {
            for step in 0...10 {
                let a = from + .pi / 2 * CGFloat(step) / 10
                let out = CGVector(dx: cos(a), dy: sin(a))
                line.append((
                    CGPoint(x: center.x + radius * out.dx, y: center.y + radius * out.dy), out,
                    along + radius * .pi / 2 * CGFloat(step) / 10))
            }
            along += radius * .pi / 2
        }
        let w = r.width - 2 * radius, h = r.height - 2 * radius
        line.append((CGPoint(x: r.minX + radius, y: r.minY), CGVector(dx: 0, dy: -1), 0))
        along += w
        corner(CGPoint(x: r.maxX - radius, y: r.minY + radius), -.pi / 2)
        along += h
        corner(CGPoint(x: r.maxX - radius, y: r.maxY - radius), 0)
        along += w
        corner(CGPoint(x: r.minX + radius, y: r.maxY - radius), .pi / 2)
        along += h
        corner(CGPoint(x: r.minX + radius, y: r.minY + radius), .pi)
        // Inside, the band may not pass the middle of a corner.
        let inner = min(CGFloat(reach), radius * 0.95)
        return line.flatMap { item -> [OrbitVertex] in
            [(CGFloat(reach), reach), (-inner, Float(-inner))].map { distance, across in
                OrbitVertex(
                    position: SIMD2(
                        Float(item.point.x + item.out.dx * distance), Float(item.point.y + item.out.dy * distance)),
                    across: across, along: Float(item.along))
            }
        }
    }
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
            let clip = (id == "@master" ? bounds : field.space.column.insetBy(dx: -20, dy: 0)).intersection(bounds)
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

/// Whether the Mac should be spared. Read now and then, not for each picture.
@MainActor
enum Power {
    private static var read = 0.0
    private static var saving = false

    static var isSaving: Bool {
        let now = CACurrentMediaTime()
        guard now - read > 5 else { return saving }
        read = now
        let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?
        saving = ProcessInfo.processInfo.isLowPowerModeEnabled || source == kIOPMBatteryPowerKey
        return saving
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
