import AppKit
import BuildCore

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
        guard field.space.orchestrator != .zero else { return [] }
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
            // Between two agents there is no strand at rest, so its way shows as
            // long as something is on it.
            if moving.pulse.kind == .message {
                let t = min(1, max(0, (now - moving.start) / moving.pulse.duration))
                let way = tone(Theme.signal(.message, dark: dark), Theme.Strand.way * sin(.pi * t))
                ribbon(Measured(points), 0, 1, Float(Theme.Stroke.strand), &out) { _ in way }
                for end in [points.first, points.last].compactMap({ $0 }) {
                    spot(end, Float(Theme.Stroke.port), way * 1.6, &out)
                }
            }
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
