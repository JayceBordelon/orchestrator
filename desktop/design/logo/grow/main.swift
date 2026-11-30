// grow <out dir> <n1.png> <f1.png> [round]: a tree that is grown and not
// drawn. Space colonisation makes the limbs, above and below by one rule, the
// pipe rule makes their thickness, and leaves follow the tips.
import AppKit
import CoreImage

typealias V = SIMD2<Double>
func length(_ v: V) -> Double { (v * v).sum().squareRoot() }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: CGFloat(a))
}
func gradient(_ stops: [(UInt32, Double, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}
let wide: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
struct Random {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

struct Blob { var c: V; var r: V }
struct Plan {
    var seed: UInt64
    var crown: [Blob]
    var roots: [Blob]
    var trunk: [V]
    var leaf: Double
}
final class Node {
    var p: V
    var parent: Node?
    var children: [Node] = []
    var radius = 0.0
    init(_ p: V, _ parent: Node?) { self.p = p; self.parent = parent; parent?.children.append(self) }
}
struct Limb { var points: [V]; var radii: [Double]; var tip: V; var heading: V }

func inside(_ blobs: [Blob], _ p: V) -> Bool {
    blobs.contains { let d = (p - $0.c) / $0.r; return (d * d).sum() < 1 }
}
func attractors(_ blobs: [Blob], _ count: Int, _ random: inout Random) -> [V] {
    var found: [V] = []
    while found.count < count {
        let p = V(random.range(40, 984), random.range(20, 1000))
        if inside(blobs, p) { found.append(p) }
    }
    return found
}
/// Runions: each point pulls the nearest node, and is taken when reached.
func colonise(_ start: [Node], _ points: [V], step: Double, reach: Double, kill: Double, pull: V, _ random: inout Random) -> [Node] {
    var nodes = start, left = points
    for _ in 0..<260 where !left.isEmpty {
        var force: [ObjectIdentifier: (Node, V)] = [:]
        for a in left {
            var near: Node?, best = reach
            for n in nodes { let d = length(a - n.p); if d < best { best = d; near = n } }
            guard let near else { continue }
            let d = (a - near.p) / max(length(a - near.p), 1e-6)
            force[ObjectIdentifier(near), default: (near, .zero)].1 += d
        }
        if force.isEmpty { break }
        for key in force.values.sorted(by: { ($0.0.p.x, $0.0.p.y) < ($1.0.p.x, $1.0.p.y) }) {
            let (n, f) = key
            guard n.children.count < 3 else { continue }
            var d = f / max(length(f), 1e-6) + pull + V(random.range(-0.16, 0.16), random.range(-0.16, 0.16))
            if let parent = n.parent { d += (n.p - parent.p) / max(length(n.p - parent.p), 1e-6) * 0.55 }
            d = d / max(length(d), 1e-6)
            let next = n.p + d * step
            if n.children.contains(where: { length($0.p - next) < step * 0.5 }) { continue }
            nodes.append(Node(next, n))
        }
        left.removeAll { a in nodes.contains { length($0.p - a) < kill } }
    }
    return nodes
}
/// The pipe rule: what a parent carries is what its children carry.
func thicken(_ n: Node, tip: Double, power: Double) {
    for c in n.children { thicken(c, tip: tip, power: power) }
    n.radius = n.children.isEmpty ? tip : pow(n.children.map { pow($0.radius, power) }.reduce(0, +), 1 / power)
}
func limbs(_ root: Node, minimum: Int) -> [Limb] {
    var found: [Limb] = []
    func walk(_ from: Node?, _ first: Node) {
        var chain: [Node] = from.map { [$0] } ?? []
        var at: Node? = first
        while let n = at {
            chain.append(n)
            let sorted = n.children.sorted { $0.radius > $1.radius }
            for side in sorted.dropFirst() { walk(n, side) }
            at = sorted.first
        }
        guard chain.count >= minimum else { return }
        var pts = chain.map(\.p), rad = chain.map(\.radius)
        if from != nil, rad.count > 2 {
            // A side limb leaves with a flare, so the joint is a curve.
            rad[0] = min(rad[0] * 0.8, rad[1] * 1.9)
            rad[1] = rad[1] * 1.25
        if pts[0].y < 470 && pts[0].y > 402 { rad[0] = rad[1] * 1.5; rad[1] *= 1.18; pts[0] += V(0, 40) }
        }
        for _ in 0..<3 {
            var q: [V] = [pts[0]], s: [Double] = [rad[0]]
            for i in 0..<pts.count - 1 {
                q.append(pts[i] * 0.75 + pts[i + 1] * 0.25); s.append(rad[i] * 0.75 + rad[i + 1] * 0.25)
                q.append(pts[i] * 0.25 + pts[i + 1] * 0.75); s.append(rad[i] * 0.25 + rad[i + 1] * 0.75)
            }
            q.append(pts[pts.count - 1]); s.append(rad[rad.count - 1])
            pts = q; rad = s
        }
        // Fine at the end, whatever the rule gave it.
        let n = pts.count
        for i in 0..<n { let t = Double(i) / Double(n - 1); rad[i] *= 1 - 0.85 * pow(t, 7) }
        // Radii only change slowly along a limb.
        for _ in 0..<6 { for i in 1..<n - 1 { rad[i] = (rad[i - 1] + 2 * rad[i] + rad[i + 1]) / 4 } }
        let h = pts[n - 1] - pts[max(0, n - 6)]
        found.append(Limb(points: pts, radii: rad, tip: pts[n - 1], heading: h / max(length(h), 1e-6)))
    }
    walk(nil, root)
    return found
}
func path(_ l: Limb) -> CGPath {
    var a: [V] = [], b: [V] = []
    let n = l.points.count
    for i in 0..<n {
        let d = l.points[min(i + 1, n - 1)] - l.points[max(i - 1, 0)]
        let m = V(-d.y, d.x) / max(length(d), 1e-6) * l.radii[i]
        a.append(l.points[i] + m); b.append(l.points[i] - m)
    }
    let p = CGMutablePath()
    p.addLines(between: (a + b.reversed()).map { CGPoint(x: $0.x, y: $0.y) })
    p.closeSubpath()
    return p
}

struct Leaf { var at: V; var size: Double; var angle: Double; var layer: Int; var light: Double }
struct Grown { var up: [Limb]; var down: [Limb]; var leaves: [Leaf]; var trunk: CGPath }

func grow(_ plan: Plan, dense: Int) -> Grown {
    var random = Random(state: plan.seed)
    // The trunk is the start of both, so crown and roots are one plant.
    let base = Node(plan.trunk[0], nil)
    var last = base, up = [base]
    for p in plan.trunk.dropFirst() { last = Node(p, last); up.append(last) }
    let top = Array(up.suffix(2))
    _ = colonise(top, attractors(plan.crown, dense, &random), step: 13, reach: 200, kill: 25, pull: V(0, 0.08), &random)
    thicken(base, tip: 4.2, power: 1.95)
    let below = Node(plan.trunk[0] + V(0, 16), nil)
    var seeds = [below]
    for (dx, dy) in [(-30.0, -22.0), (-13, -38), (9, -40), (30, -24)] { seeds.append(Node(plan.trunk[0] + V(dx, dy), below)) }
    _ = colonise(seeds, attractors(plan.roots, dense * 2 / 3, &random), step: 13, reach: 240, kill: 30, pull: V(0, -0.05), &random)
    thicken(below, tip: 4.6, power: 1.75)
    let above = limbs(base, minimum: 4), under = limbs(below, minimum: 5)

    var leaves: [Leaf] = []
    let crownMiddle = plan.crown.reduce(V.zero) { $0 + $1.c } / Double(plan.crown.count)
    func leaf(_ at: V, _ heading: V, _ scale: Double, _ depth: Int) {
        let out = length((at - crownMiddle) / V(360, 230))
        let size = plan.leaf * [0.66, 0.95, 1.3][Int(random.next() * 2.999)] * scale * (1.1 - 0.26 * min(out, 1.2))
        let angle = atan2(heading.y, heading.x) + random.range(-0.8, 0.8)
        // Lit from the top left, darker low and inside.
        let light = 0.62 + 0.38 * max(0, min(1, 0.5 + (at.y - crownMiddle.y) / 420 - (at.x - crownMiddle.x) / 1500))
        leaves.append(Leaf(at: at, size: size, angle: angle, layer: depth, light: light * random.range(0.85, 1)))
    }
    // On the wood, near the tips.
    for l in above where l.tip.y > plan.trunk[plan.trunk.count - 1].y - 20 {
        for k in 0..<4 {
            let i = max(0, l.points.count - 1 - k * 8)
            leaf(l.points[i] + V(random.range(-24, 24), random.range(-18, 26)), l.heading, 1, [2, 1, 2, 1][k])
        }
    }
    // And through the volume of the crown, thin at its edge.
    var tries = 0
    while leaves.count < 150, tries < 4000 {
        tries += 1
        let p = V(random.range(80, 944), random.range(540, 960))
        guard inside(plan.crown, p) else { continue }
        let edge = plan.crown.map { length((p - $0.c) / $0.r) }.min()!
        if random.next() < edge * edge * 0.75 { continue }
        let away = p - V(crownMiddle.x, crownMiddle.y - 160)
        leaf(p, away / max(length(away), 1), 1.05, random.next() < 0.45 ? 0 : random.next() < 0.5 ? 1 : 2)
    }
    // As many as asked for and no more, spread evenly over the crown.
    leaves.sort { ($0.layer, $0.at.y) < ($1.layer, $1.at.y) }
    let want = 150
    if leaves.count > want {
        let stride = Double(leaves.count) / Double(want)
        leaves = (0..<want).map { leaves[Int(Double($0) * stride)] }
    }
    // The trunk as one form with its flare.
    let t = plan.trunk
    let r0 = base.radius
    let flare = CGMutablePath()
    var left: [V] = [], right: [V] = []
    let rows = 40
    for i in 0...rows {
        let u = Double(i) / Double(rows)
        let x = u * Double(t.count - 1), k = min(Int(x), t.count - 2), f = x - Double(k)
        let s = f * f * (3 - 2 * f)
        let p = t[k] * (1 - s) + t[k + 1] * s
        let w = r0 * (0.84 + 0.42 * pow(1 - u, 2.2) + 0.12 * pow(u, 4))
        left.append(p + V(-w, 0)); right.append(p + V(w, 0))
    }
    flare.addLines(between: (left + right.reversed()).map { CGPoint(x: $0.x, y: $0.y) })
    flare.closeSubpath()
    return Grown(up: above, down: under, leaves: leaves, trunk: flare)
}

func leafPath(_ l: Leaf) -> CGPath {
    // A soft drop, a little fuller on one side.
    let s = l.size
    let p = CGMutablePath()
    p.move(to: CGPoint(x: -s * 0.55, y: 0))
    p.addCurve(to: CGPoint(x: s * 0.75, y: s * 0.05), control1: CGPoint(x: -s * 0.40, y: s * 0.66), control2: CGPoint(x: s * 0.45, y: s * 0.60))
    p.addCurve(to: CGPoint(x: -s * 0.55, y: 0), control1: CGPoint(x: s * 0.50, y: -s * 0.46), control2: CGPoint(x: -s * 0.36, y: -s * 0.52))
    p.closeSubpath()
    var m = CGAffineTransform(translationX: l.at.x, y: l.at.y).rotated(by: l.angle)
    return p.copy(using: &m)!
}
func canvas(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let ci = CIContext()
func blurred(_ image: CGImage, _ radius: Double) -> CGImage {
    let i = CIImage(cgImage: image)
    return ci.createCGImage(i.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: i.extent), from: i.extent, format: .RGBA8, colorSpace: space)!
}
func place(_ c: CGContext) {
    c.translateBy(x: 512, y: 512)
    c.scaleBy(x: 0.82, y: 0.82)
    c.translateBy(x: -512, y: -520)
}
func layer(_ size: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let c = canvas(size, size)
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    place(c)
    draw(c)
    return c.makeImage()!
}
func plate(_ c: CGContext) {
    c.addPath(CGPath(roundedRect: CGRect(x: 60, y: 60, width: 904, height: 904), cornerWidth: 204, cornerHeight: 204, transform: nil))
    c.clip()
    c.drawLinearGradient(gradient([(0x0D444A, 1, 0), (0x072A33, 1, 0.5), (0x03141B, 1, 1)]), start: CGPoint(x: 380, y: 964), end: CGPoint(x: 640, y: 60), options: wide)
    c.drawRadialGradient(gradient([(0x2BC0A4, 0.50, 0), (0x2BC0A4, 0, 1)]), startCenter: CGPoint(x: 500, y: 690), startRadius: 0, endCenter: CGPoint(x: 500, y: 690), endRadius: 470, options: [])
    c.drawRadialGradient(gradient([(0xF5B550, 0.34, 0), (0xF5B550, 0, 1)]), startCenter: CGPoint(x: 512, y: 380), startRadius: 0, endCenter: CGPoint(x: 512, y: 380), endRadius: 360, options: [])
}
func icon(_ g: Grown, _ size: Int) -> CGImage {
    let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let c = canvas(size, size)
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    plate(c)
    let unit = Double(size) / 1024
    func wood(_ c: CGContext) {
        for l in g.down + g.up { c.addPath(path(l)); c.fillPath() }
        c.addPath(g.trunk); c.fillPath()
    }
    func leaves(_ depth: Int, _ c: CGContext) {
        c.setBlendMode(.plusLighter)
        for l in g.leaves where l.layer == depth {
            let p = leafPath(l), box = p.boundingBoxOfPath
            c.saveGState()
            c.addPath(p)
            c.clip()
            let a = [0.60, 0.50, 0.50][depth] * l.light
            let tint: (UInt32, UInt32) = [(0x1DA18C, 0x0F6A68), (0x39CDB0, 0x13847C), (0xB5F7E6, 0x2BB49E)][depth]
            c.drawLinearGradient(gradient([(tint.0, a, 0), (tint.1, a * 0.8, 1)]), start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: wide)
            c.restoreGState()
            // A rim from the top left, only on what is near.
            guard depth > 0 else { continue }
            c.saveGState()
            c.addPath(p)
            c.setLineWidth(depth == 2 ? 2.2 : 1.4)
            c.replacePathWithStrokedPath()
            c.clip()
            c.drawLinearGradient(gradient([(0xF2FFFB, 0.75 * l.light, 0), (0xFFFFFF, 0.04, 0.6), (0xFFFFFF, 0.12, 1)]), start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: wide)
            c.restoreGState()
        }
        c.setBlendMode(.normal)
    }
    let cloud = layer(size) { w in
        w.setFillColor(rgb(0x5FE3C8, 0.5))
        for l in g.leaves { w.addPath(leafPath(Leaf(at: l.at, size: l.size * 1.25, angle: l.angle, layer: 0, light: 1))); w.fillPath() }
    }
    c.saveGState()
    c.setAlpha(0.42)
    c.draw(blurred(cloud, 26 * unit), in: full)
    c.restoreGState()
    // The far leaves, the glow of the wood, the wood, the near leaves.
    c.draw(blurred(layer(size) { leaves(0, $0) }, 7 * unit), in: full)
    let silhouette = layer(size) { $0.setFillColor(rgb(0xFFC267)); wood($0) }
    c.saveGState()
    c.setAlpha(0.55)
    c.draw(blurred(silhouette, 16 * unit), in: full)
    c.restoreGState()
    let lit = layer(size) { w in
        w.beginTransparencyLayer(auxiliaryInfo: nil)
        w.setFillColor(rgb(0xFFFFFF))
        wood(w)
        w.setBlendMode(.sourceIn)
        w.drawLinearGradient(
            gradient([(0xDE8E24, 1, 0), (0xFFC867, 1, 0.22), (0xFFF0CC, 1, 0.42), (0xF4FFF8, 1, 0.52), (0x9BEBD6, 0.85, 0.66), (0x52CDB4, 0.42, 1)]),
            start: CGPoint(x: 512, y: 60), end: CGPoint(x: 512, y: 940), options: wide)
        w.setBlendMode(.sourceAtop)
        // Round: light from the left, a faint twist inside the trunk.
        w.addPath(g.trunk)
        w.clip()
        let box = g.trunk.boundingBoxOfPath
        w.drawLinearGradient(gradient([(0xFFFFFF, 0.55, 0), (0xFFFFFF, 0, 0.4), (0x3A2A10, 0.28, 1)]), start: CGPoint(x: box.midX - 46, y: 0), end: CGPoint(x: box.midX + 46, y: 0), options: wide)
        for k in 0..<2 {
            let twist = CGMutablePath()
            for i in 0...50 {
                let y = box.minY + box.height * CGFloat(i) / 50
                let x = box.midX + 15 * sin(CGFloat(i) / 50 * 3.2 + CGFloat(k) * 2.2)
                i == 0 ? twist.move(to: CGPoint(x: x, y: y)) : twist.addLine(to: CGPoint(x: x, y: y))
            }
            w.addPath(twist)
            w.setLineWidth(9)
            w.setStrokeColor(rgb(0xFFFFFF, 0.18))
            w.strokePath()
        }
        w.endTransparencyLayer()
    }
    c.draw(lit, in: full)
    c.draw(blurred(layer(size) { leaves(1, $0) }, 2.0 * unit), in: full)
    c.draw(layer(size) { leaves(2, $0) }, in: full)
    // Grain, so no gradient bands.
    if let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
        let grey = noise.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.3, y: 0.3, z: 0.3), "inputGVector": CIVector(x: 0.3, y: 0.3, z: 0.3), "inputBVector": CIVector(x: 0.3, y: 0.3, z: 0.3), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        if let image = ci.createCGImage(grey, from: CGRect(x: 0, y: 0, width: size, height: size)) {
            c.setBlendMode(.softLight)
            c.setAlpha(0.10)
            c.draw(image, in: full)
        }
    }
    return c.makeImage()!
}

// The small forms, drawn by hand from the grown one.
func small(_ size: Int, tall: Bool, ink: CGColor? = nil) -> CGImage {
    let px = CGFloat(size)
    let c = canvas(size, size)
    c.scaleBy(x: px / 1024, y: px / 1024)
    if ink == nil { plate(c); c.translateBy(x: 512, y: 512); c.scaleBy(x: 0.86, y: 0.86); c.translateBy(x: -512, y: -512) }
    let lift: CGFloat = tall ? 30 : 0
    let cool = ink ?? rgb(0x9CEBD7), warm = ink ?? rgb(0xFFC867), body = ink ?? rgb(0xFFF3D6)
    let lobes: [CGRect] = tall
        ? [CGRect(x: 190, y: 560 + lift, width: 330, height: 270), CGRect(x: 350, y: 640 + lift, width: 350, height: 320), CGRect(x: 530, y: 550 + lift, width: 310, height: 270)]
        : [CGRect(x: 70, y: 540, width: 400, height: 290), CGRect(x: 280, y: 630, width: 420, height: 310), CGRect(x: 560, y: 540, width: 390, height: 280)]
    c.setFillColor(cool)
    for r in lobes { c.addEllipse(in: r) }
    c.addRect(CGRect(x: 280, y: 590 + lift, width: 450, height: 150))
    c.fillPath()
    func limb(_ a: CGPoint, _ k: CGPoint, _ b: CGPoint, _ w: CGFloat, _ color: CGColor) {
        let p = CGMutablePath()
        let n = 24
        var l: [CGPoint] = [], r: [CGPoint] = []
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n), m = 1 - t
            let x = a.x * m * m + 2 * k.x * m * t + b.x * t * t, y = a.y * m * m + 2 * k.y * m * t + b.y * t * t
            let dx = 2 * (k.x - a.x) * m + 2 * (b.x - k.x) * t, dy = 2 * (k.y - a.y) * m + 2 * (b.y - k.y) * t
            let h = max(hypot(dx, dy), 0.01), half = w / 2 * (1 - 0.72 * t)
            l.append(CGPoint(x: x - dy / h * half, y: y + dx / h * half)); r.append(CGPoint(x: x + dy / h * half, y: y - dx / h * half))
        }
        p.addLines(between: l + r.reversed())
        p.closeSubpath()
        c.addPath(p); c.setFillColor(color); c.fillPath()
    }
    let few = size <= 36
    let w: CGFloat = few ? 150 : 100
    limb(CGPoint(x: 500, y: 430), CGPoint(x: 400, y: 320), CGPoint(x: few ? 130 : 150, y: 250), w, warm)
    limb(CGPoint(x: 524, y: 430), CGPoint(x: 640, y: 330), CGPoint(x: few ? 900 : 880, y: 270), w, warm)
    limb(CGPoint(x: 512, y: 440), CGPoint(x: 530, y: 260), CGPoint(x: few ? 490 : 420, y: 80), w, warm)
    if !few { limb(CGPoint(x: 520, y: 430), CGPoint(x: 580, y: 260), CGPoint(x: 660, y: 120), w, warm) }
    let t = CGMutablePath()
    t.move(to: CGPoint(x: 400, y: 390))
    t.addCurve(to: CGPoint(x: 440, y: 640 + lift), control1: CGPoint(x: 470, y: 450), control2: CGPoint(x: 462, y: 560))
    t.addLine(to: CGPoint(x: 586, y: 640 + lift))
    t.addCurve(to: CGPoint(x: 626, y: 390), control1: CGPoint(x: 564, y: 560), control2: CGPoint(x: 556, y: 450))
    t.closeSubpath()
    c.addPath(t); c.setFillColor(body); c.fillPath()
    return c.makeImage()!
}
func silhouette(_ g: Grown, _ size: Int) -> CGImage {
    let c = canvas(size, size)
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    c.setFillColor(rgb(0))
    for l in g.up + g.down { c.addPath(path(l)); c.fillPath() }
    c.addPath(g.trunk); c.fillPath()
    for l in g.leaves { c.addPath(leafPath(l)); c.fillPath() }
    return c.makeImage()!
}
let g1 = Plan(
    seed: 41,
    crown: [Blob(c: V(300, 690), r: V(210, 120)), Blob(c: V(500, 780), r: V(230, 140)), Blob(c: V(730, 700), r: V(210, 120)), Blob(c: V(610, 650), r: V(150, 80)), Blob(c: V(420, 640), r: V(140, 70))],
    roots: [Blob(c: V(290, 270), r: V(200, 110)), Blob(c: V(520, 200), r: V(190, 140)), Blob(c: V(750, 280), r: V(190, 100))],
    trunk: [V(512, 430), V(506, 470), V(500, 510), V(502, 548), V(510, 584)], leaf: 60)
let g2 = Plan(
    seed: 77,
    crown: [Blob(c: V(380, 720), r: V(180, 130)), Blob(c: V(520, 830), r: V(190, 130)), Blob(c: V(660, 730), r: V(180, 120)), Blob(c: V(560, 660), r: V(170, 90)), Blob(c: V(270, 660), r: V(100, 64))],
    roots: [Blob(c: V(350, 250), r: V(180, 110)), Blob(c: V(520, 170), r: V(160, 150)), Blob(c: V(690, 250), r: V(180, 110))],
    trunk: [V(512, 420), V(500, 466), V(492, 512), V(496, 556), V(510, 600), V(520, 630)], leaf: 55)

func save(_ image: CGImage, _ path: String) {
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
let out = CommandLine.arguments[1]
let round = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : "final"
let grown = [("g1-spread", grow(g1, dense: 520), false), ("g2-tall", grow(g2, dense: 500), true)]
for (name, g, tall) in grown {
    print(name, "limbs", g.up.count, "roots", g.down.count, "leaves", g.leaves.count)
    save(icon(g, 1024), "\(out)/\(name)-1024-\(round).png")
    for s in [64, 32, 16] { save(small(s * 2, tall: tall), "\(out)/\(name)-\(s)@2x.png") }
}
let sheet = canvas(2400, 1260)
sheet.setFillColor(rgb(0x0E1013)); sheet.fill(CGRect(x: 0, y: 0, width: 2400, height: 1260))
for (i, file) in [CommandLine.arguments[2], CommandLine.arguments[3]].enumerated() {
    if let image = NSImage(contentsOfFile: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        sheet.draw(image, in: CGRect(x: 20 + i * 600, y: 680, width: 560, height: 560))
    }
}
for (i, (_, g, tall)) in grown.enumerated() {
    let x = 1220 + i * 600
    let big = icon(g, 1024)
    sheet.draw(big, in: CGRect(x: x, y: 680, width: 560, height: 560))
    sheet.draw(icon(g, 256), in: CGRect(x: x + 20, y: 540, width: 128, height: 128))
    sheet.draw(small(128, tall: tall), in: CGRect(x: x + 180, y: 570, width: 64, height: 64))
    sheet.draw(small(64, tall: tall), in: CGRect(x: x + 280, y: 586, width: 32, height: 32))
    sheet.draw(small(32, tall: tall), in: CGRect(x: x + 350, y: 594, width: 16, height: 16))
    for (row, (bar, ink)) in [(UInt32(0xF2F2F4), UInt32(0)), (0x202226, 0xFFFFFF)].enumerated() {
        let y = 430 - row * 100
        sheet.setFillColor(rgb(bar))
        sheet.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 560, height: 88), cornerWidth: 14, cornerHeight: 14, transform: nil))
        sheet.fillPath()
        sheet.draw(small(36, tall: tall, ink: rgb(ink)), in: CGRect(x: x + 24, y: y + 35, width: 18, height: 18))
        sheet.draw(small(128, tall: tall, ink: rgb(ink)), in: CGRect(x: x + 80, y: y + 12, width: 64, height: 64))
        if row == 0 { sheet.draw(silhouette(g, 320), in: CGRect(x: x + 190, y: y + 2, width: 84, height: 84)) }
    }
    for (w, (a, b)) in [(UInt32(0xF4F1EA), UInt32(0xCFD8E6)), (0x2B1B4B, 0x0B2A3F), (0xFF9A6B, 0x6B3FA0)].enumerated() {
        let r = CGRect(x: x + w * 188, y: 40, width: 180, height: 180)
        sheet.saveGState(); sheet.clip(to: r)
        sheet.drawLinearGradient(gradient([(a, 1, 0), (b, 1, 1)]), start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
        sheet.restoreGState()
        sheet.draw(big, in: r.insetBy(dx: 24, dy: 24))
    }
}
save(sheet.makeImage()!, "\(out)/logo-grown.png")
