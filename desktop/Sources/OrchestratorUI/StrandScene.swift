import AppKit
import OrchestratorCore

/// One corner of a ribbon or a dot. `offset` is the distance to the middle.
/// `soft` is half the width of a line, or less than 0 the reach of a dot.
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
        guard field.space.orchestrator != .zero else { return [] }
        var out: [StrandVertex] = []
        for (id, state) in field.states.sorted(by: { $0.key < $1.key }) {
            guard let card = field.ends[id] else { continue }
            let line = Measured(field.space.path(to: card))
            let rest = field.tones[id] ?? field.rest(state)
            let color = NSColor(srgbRed: rest.x, green: rest.y, blue: rest.z, alpha: 1)
            let glow = field.glow(id, now)
            // Those out of sight would lie on each other.
            let seen = field.seen[id] ?? 1
            guard seen > 0.01 else { continue }
            var alpha = rest.w + glow * Theme.Strand.glow
            if state == .needsYou, !still { alpha += Theme.Strand.breath * sin(field.clock / 1.1) }
            if field.held.contains(id) { alpha = max(alpha, Theme.Strand.held) }
            let width = Theme.Stroke.strand + Theme.Stroke.lit * CGFloat(glow)
            var grown: CGFloat = 1
            if let born = field.born[id], !still {
                let t = (now - born) / Theme.Motion.travel
                grown = CGFloat(ease(t))
                if grown > 0, grown < 1 {
                    dot(line.step(grown), Theme.Stroke.source, tone(Theme.signal(.prompt, dark: dark), 0.5 * sin(.pi * Double(grown)) + 0.12), &out)
                }
            }
            ribbon(line, 0, grown, width, &out) { tone(color, seen * alpha * (grown < 1 ? min(1, Double(grown - $0) * 7) : 1)) }
            let here = min(1, max(0, (Double(grown) - 0.85) * 7))
            dot(line.step(1), Theme.Stroke.port, tone(color, (0.35 + 0.4 * glow) * here * seen), &out)
            let talk = field.talk(id, now)
            if talk > 0 {
                dot(CGPoint(x: line.step(1).x, y: card.minY), Theme.Stroke.talk, tone(Theme.signal(.message, dark: dark), 0.8 * talk), &out)
            }
        }
        // One that left takes its strand back.
        for (_, gone) in field.leaving.sorted(by: { $0.key < $1.key }) {
            let t = min(1, max(0, (now - gone.at) / Theme.Motion.leave))
            let color = NSColor(srgbRed: gone.tone.x, green: gone.tone.y, blue: gone.tone.z, alpha: 1)
            let line = Measured(field.space.path(to: gone.card))
            ribbon(line, 0, still ? 1 : 1 - CGFloat(ease(t)), Theme.Stroke.strand, &out) { _ in
                tone(color, gone.tone.w * (1 - t))
            }
        }
        dot(
            field.space.port, Theme.Stroke.source,
            tone(Theme.signal(.prompt, dark: dark), field.states.isEmpty ? 0.15 : 0.55), &out)
        for moving in field.queue.alive {
            guard moving.pulse.kind != .spawn, let points = field.line(moving.pulse) else { continue }
            // Between two agents there is no strand at rest, so its way shows as
            // long as something is on it.
            if moving.pulse.kind == .message {
                let t = min(1, max(0, (now - moving.start) / moving.pulse.duration))
                let way = tone(Theme.signal(.message, dark: dark), Theme.Strand.way * sin(.pi * t))
                ribbon(Measured(points), 0, 1, Theme.Stroke.way, &out) { _ in way }
            }
            stream(Measured(points), field, moving, now, dark, still, &out)
        }
        return out
    }

    /// Light that flows, not a ball: an even ribbon that fades in at its head
    /// and out along its tail.
    private static func stream(
        _ line: Measured, _ field: StrandField, _ moving: PulseQueue.Moving, _ now: Double, _ dark: Bool, _ still: Bool,
        _ out: inout [StrandVertex]
    ) {
        let pulse = moving.pulse
        let t = (now - moving.start) / pulse.duration
        guard t >= 0, t <= 1 || still else { return }
        let color = Theme.signal(pulse.kind, dark: dark)
        let full = pulse.isFaint ? Theme.Strand.faint : 1
        if still {
            let fade = 1 - min(1, max(0, (now - moving.start - Theme.Motion.linger) / Theme.Motion.settle))
            ribbon(line, 0, 1, Theme.Stroke.strand, &out) { _ in tone(color, 0.7 * full * fade) }
            return
        }
        let isPerson = pulse.from == .personLeft || pulse.from == .personRight
        if isPerson {
            // Around the edge of the orchestrator, from the field under it.
            let head = -0.3 + 1.6 * (t * 0.7 + smooth(t) * 0.3)
            let shown = smooth(t / 0.15) * smooth((1 - t) / 0.25)
            light(line, head - 0.34, head + 0.08, Theme.Strand.person, byLength: true, &out) { tone(color, $0 * shown) }
            if pulse.from == .personLeft, t < 0.35 {
                let from = CGPoint(x: field.space.field.midX, y: field.space.field.minY + 8)
                let to = CGPoint(x: from.x, y: field.space.orchestrator.maxY)
                let rise = Measured([from, to])
                light(rise, t * 6 - 0.5, t * 6, Theme.Strand.stream, byLength: true, &out) {
                    tone(color, $0 * sin(.pi * t / 0.35) * 0.9)
                }
            }
            return
        }
        let length = pulse.length
        let head = -length + (1 + 2 * length) * (t * 0.75 + smooth(t) * 0.25)
        let shown = smooth(t / 0.18) * smooth((1 - t) / 0.22) * full
        light(line, head - length, head + length * 0.2, Theme.Strand.stream, byLength: false, &out) { tone(color, $0 * shown) }
    }

    /// A light along a line, brightest in its middle.
    private static func light(
        _ line: Measured, _ from: Double, _ to: Double, _ parts: [(width: CGFloat, strength: Double)], byLength: Bool,
        _ out: inout [StrandVertex], _ color: (Double) -> SIMD4<Float>
    ) {
        let start = max(0, from), end = min(1, to)
        guard end > start else { return }
        for part in parts {
            ribbon(line, CGFloat(start), CGFloat(end), part.width, byLength: byLength, &out) {
                let k = sin(.pi * min(1, max(0, (Double($0) - from) / (to - from))))
                return color(k * k * part.strength)
            }
        }
    }

    static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    static func smooth(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// Premultiplied.
    private static func tone(_ color: NSColor, _ alpha: Double) -> SIMD4<Float> {
        let a = Float(min(1, max(0, alpha)))
        return SIMD4(
            Float(color.redComponent) * a, Float(color.greenComponent) * a, Float(color.blueComponent) * a, a)
    }

    private static func ribbon(
        _ line: Measured, _ from: CGFloat, _ to: CGFloat, _ width: CGFloat, byLength: Bool = false,
        _ out: inout [StrandVertex], _ color: (CGFloat) -> SIMD4<Float>
    ) {
        guard to > from, line.length > 0 else { return }
        let steps = min(96, max(8, Int(line.length * (to - from) / 4)))
        let half = Float(width / 2)
        let reach = half + 1
        func place(_ share: CGFloat) -> CGPoint { byLength ? line.at(share) : line.step(share) }
        var last: (StrandVertex, StrandVertex)?
        for step in 0...steps {
            let at = from + (to - from) * CGFloat(step) / CGFloat(steps)
            let p = place(at), a = place(at - 0.004), b = place(at + 0.004)
            let run = max(hypot(b.x - a.x, b.y - a.y), 0.0001)
            let normal = SIMD2(Float(-(b.y - a.y) / run), Float((b.x - a.x) / run))
            let middle = SIMD2(Float(p.x), Float(p.y))
            let tint = color(at)
            let left = StrandVertex(position: middle + normal * reach, offset: SIMD2(reach, 0), color: tint, soft: half)
            let right = StrandVertex(position: middle - normal * reach, offset: SIMD2(-reach, 0), color: tint, soft: half)
            if let last { out += [last.0, last.1, left, left, last.1, right] }
            last = (left, right)
        }
    }

    private static func dot(_ at: CGPoint, _ size: CGFloat, _ color: SIMD4<Float>, _ out: inout [StrandVertex]) {
        let reach = Float(size) * 4
        let corners: [SIMD2<Float>] = [[-1, -1], [1, -1], [-1, 1], [-1, 1], [1, -1], [1, 1]]
        out += corners.map {
            StrandVertex(position: SIMD2(Float(at.x), Float(at.y)) + $0 * reach, offset: $0 * reach, color: color, soft: -reach)
        }
    }
}
