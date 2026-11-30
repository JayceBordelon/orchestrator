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
        var force: [Int: V] = [:]
        for a in left {
            var near: Int?, best = reach
            for (i, n) in nodes.enumerated() { let d = length(a - n.p); if d < best { best = d; near = i } }
            guard let near else { continue }
            force[near, default: .zero] += (a - nodes[near].p) / max(length(a - nodes[near].p), 1e-6)
        }
        if force.isEmpty { break }
        for index in force.keys.sorted() {
            let n = nodes[index], f = force[index]!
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
            let sorted = n.children.sorted { ($0.radius, $0.p.x) > ($1.radius, $1.p.x) }
            for side in sorted.dropFirst() { walk(n, side) }
            at = sorted.first
        }
        guard chain.count >= minimum else { return }
        var pts = chain.map(\.p), rad = chain.map(\.radius)
        if from != nil, rad.count > 2 {
            // A side limb leaves with a flare, so the joint is a curve.
            rad[0] = min(rad[0] * 0.8, rad[1] * 1.9)
            rad[1] = rad[1] * 1.25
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
        // No kinks: the line relaxes, its ends stay.
        for _ in 0..<60 { for i in 1..<pts.count - 1 { pts[i] = (pts[i - 1] + 2 * pts[i] + pts[i + 1]) / 4 } }
        // Fine at the end, whatever the rule gave it.
        let n = pts.count
        for i in 0..<n { let t = Double(i) / Double(n - 1); rad[i] *= 1 - 0.85 * pow(t, 7) }
        // Radii only change slowly along a limb.
        for _ in 0..<40 { for i in 1..<n - 1 { rad[i] = (rad[i - 1] + 2 * rad[i] + rad[i + 1]) / 4 } }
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
    leaves.sort { ($0.layer, $0.at.y, $0.at.x) < ($1.layer, $1.at.y, $1.at.x) }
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
        let w = r0 * (0.74 + 0.62 * pow(1 - u, 3.0) + 0.20 * pow(u, 3.0))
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
/// The wood as one form: drawn solid, softened and cut again at its middle,
/// which fills every joint with a round fillet. Fine ends, which that would
/// eat, are laid back over it.
func union(_ g: Grown, _ size: Int) -> CGImage {
    let big = size * 2
    let c = canvas(big, big)
    c.scaleBy(x: CGFloat(big) / 1024, y: CGFloat(big) / 1024)
    place(c)
    c.setFillColor(rgb(0xFFFFFF))
    for l in g.down + g.up { c.addPath(path(l)); c.fillPath() }
    c.addPath(g.trunk); c.fillPath()
    let solid = CIImage(cgImage: c.makeImage()!)
    let soft = solid.clampedToExtent().applyingGaussianBlur(sigma: 9.0 * Double(big) / 1024).cropped(to: solid.extent)
    let gain = 14.0
    let cut = soft.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: gain),
        "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: -0.46 * gain),
    ]).applyingFilter("CIColorClamp")
    // The soft cut is white where alpha is, so colors are set again below.
    let joined = cut.composited(over: CIImage.empty()).cropped(to: solid.extent)
    let image = ci.createCGImage(joined, from: solid.extent, format: .RGBA8, colorSpace: space)!
    let d = canvas(size, size)
    d.interpolationQuality = .high
    d.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    d.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    place(d)
    d.setFillColor(rgb(0xFFFFFF))
    for l in g.down + g.up { d.addPath(path(l)); d.fillPath() }
    return d.makeImage()!
}

enum Others { case sparks, saplings }
/// The agents: the ends of the longest roots, spread out.
func agents(_ g: Grown) -> [(limb: Limb, light: Double, size: Double)] {
    var picked: [Limb] = []
    for l in g.down.sorted(by: { $0.points.count > $1.points.count }) {
        if l.tip.y > 330 && abs(l.tip.x - 512) < 250 { continue }
        if picked.allSatisfy({ length($0.tip - l.tip) > 92 }) { picked.append(l) }
        if picked.count == 6 { break }
    }
    let lights = [1.0, 0.95, 0.42, 1.0, 0.8, 0.6], sizes = [1.0, 0.82, 0.9, 1.15, 0.78, 0.95]
    return picked.sorted { $0.tip.x < $1.tip.x }.enumerated().map { ($1, lights[$0 % 6], sizes[$0 % 6]) }
}
/// From the core down the trunk and out along a root.
func thread(_ l: Limb, core: V) -> [V] {
    let foot = l.points[0]
    var line: [V] = []
    for i in 0...18 {
        let t = Double(i) / 18, m = 1 - t
        line.append(core * (m * m) + V(core.x + (foot.x - core.x) * 0.2, foot.y + 60) * (2 * m * t) + foot * (t * t))
    }
    return line + l.points.dropFirst()
}
func glow(_ c: CGContext, _ at: V, _ radius: Double, _ stops: [(UInt32, Double, CGFloat)]) {
    c.drawRadialGradient(gradient(stops), startCenter: CGPoint(x: at.x, y: at.y), startRadius: 0, endCenter: CGPoint(x: at.x, y: at.y), endRadius: radius, options: [])
}
func orchestration(_ g: Grown, _ core: V, _ others: Others, _ c: CGContext) {
    c.setBlendMode(.plusLighter)
    c.setLineCap(.round)
    for a in agents(g) {
        let line = thread(a.limb, core: core)
        for i in 0..<line.count - 1 {
            let t = Double(i) / Double(line.count - 1)
            // Brighter near the core, with pulses on the way.
            let pulse = 0.55 + 0.45 * pow(max(0, sin(t * 15 + a.size * 9)), 6)
            let strength = (1 - 0.62 * t) * pulse * (0.55 + 0.45 * a.light)
            c.move(to: CGPoint(x: line[i].x, y: line[i].y))
            c.addLine(to: CGPoint(x: line[i + 1].x, y: line[i + 1].y))
            c.setLineWidth(3.4 - 1.6 * t)
            c.setStrokeColor(rgb(0xFFF4D2, 0.75 * strength))
            c.strokePath()
        }
    }
    for a in agents(g) where others == .sparks {
        let p = a.limb.tip, r = 19 * a.size
        glow(c, p, 74 * a.size, [(0xFFD98C, 0.75 * a.light, 0), (0xFFC25A, 0.22 * a.light, 0.4), (0xFFC25A, 0, 1)])
        c.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        c.setLineWidth(1.8)
        c.setStrokeColor(rgb(0xFFF3D6, 0.35 + 0.5 * a.light))
        c.strokePath()
        glow(c, p, 13 * a.size, [(0xFFFFFF, 0.55 + 0.45 * a.light, 0), (0xFFE9B5, 0.8 * a.light, 0.5), (0xFFE9B5, 0, 1)])
    }
    // The heart of the tree.
    glow(c, core, 120, [(0xFFF0C4, 0.75, 0), (0xFFD27A, 0.26, 0.35), (0xFFD27A, 0, 1)])
    glow(c, core, 30, [(0xFFFFFF, 1, 0), (0xFFFDF2, 0.95, 0.45), (0xFFE7AE, 0, 1)])
    c.setBlendMode(.normal)
}
/// A small tree of the same glass at the end of a root.
func saplings(_ g: Grown, _ c: CGContext) {
    for a in agents(g) {
        let at = a.limb.tip + V(0, 4), k = 0.115 * a.size
        c.saveGState()
        c.translateBy(x: at.x, y: at.y)
        c.scaleBy(x: k, y: k)
        c.translateBy(x: -512, y: -430)
        c.setFillColor(rgb(0xFFE9BE, 0.65 + 0.35 * a.light))
        for l in g.up { c.addPath(path(Limb(points: l.points, radii: l.radii.map { $0 * 2.2 }, tip: l.tip, heading: l.heading))); c.fillPath() }
        c.addPath(g.trunk); c.fillPath()
        c.setBlendMode(.plusLighter)
        for l in g.leaves {
            c.addPath(leafPath(Leaf(at: l.at, size: l.size * 1.5, angle: l.angle, layer: 0, light: 1)))
            c.setFillColor(rgb(0x6FE6CC, 0.26 * (0.45 + 0.55 * a.light)))
            c.fillPath()
        }
        glow(c, V(510, 600), 220, [(0xFFF6DA, a.light, 0), (0xFFD98C, 0.4 * a.light, 0.4), (0xFFD98C, 0, 1)])
        c.restoreGState()
    }
}
func icon(_ g: Grown, _ size: Int, others: Others? = nil) -> CGImage {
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
    let form = union(g, size)
    let core = V(508, 566)
    let silhouette: CGImage = {
        let w = canvas(size, size)
        w.draw(form, in: CGRect(x: 0, y: 0, width: size, height: size))
        w.setBlendMode(.sourceIn)
        w.setFillColor(rgb(0xFFC267))
        w.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return w.makeImage()!
    }()
    c.saveGState()
    c.setAlpha(0.55)
    c.draw(blurred(silhouette, 16 * unit), in: full)
    c.restoreGState()
    let lit = layer(size) { w in
        w.beginTransparencyLayer(auxiliaryInfo: nil)
        w.saveGState()
        w.concatenate(w.ctm.inverted())
        w.draw(form, in: CGRect(x: 0, y: 0, width: size, height: size))
        w.restoreGState()
        w.setBlendMode(.sourceIn)
        w.drawLinearGradient(
            gradient([(0xDE8E24, 1, 0), (0xFFC867, 1, 0.22), (0xFFF0CC, 1, 0.42), (0xF4FFF8, 1, 0.52), (0x9BEBD6, 0.85, 0.66), (0x52CDB4, 0.42, 1)]),
            start: CGPoint(x: 512, y: 60), end: CGPoint(x: 512, y: 940), options: wide)
        w.setBlendMode(.sourceAtop)
        // Light from the left over the whole form, so the trunk is round and
        // has no edge of its own.
        w.drawLinearGradient(
            gradient([(0xFFFFFF, 0.30, 0), (0xFFFFFF, 0, 0.46), (0x4A3410, 0.16, 0.56), (0x4A3410, 0, 1)]),
            start: CGPoint(x: 430, y: 0), end: CGPoint(x: 610, y: 0), options: [])
        w.endTransparencyLayer()
    }
    c.draw(lit, in: full)
    c.draw(blurred(layer(size) { leaves(1, $0) }, 2.0 * unit), in: full)
    c.draw(layer(size) { leaves(2, $0) }, in: full)
    if let others {
        if others == .saplings { c.draw(layer(size) { saplings(g, $0) }, in: full) }
        c.draw(layer(size) { orchestration(g, core, others, $0) }, in: full)
    }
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
func small(_ size: Int, tall: Bool, ink: CGColor? = nil, lights: Bool = false) -> CGImage {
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
    if lights {
        let r: CGFloat = few ? 74 : 52
        // Cut out of a template, bright on a plate.
        if ink != nil { c.setBlendMode(.clear) } else { c.setFillColor(rgb(0x0B3A3C)) }
        c.addEllipse(in: CGRect(x: 512 - r, y: 566 - r, width: 2 * r, height: 2 * r)); c.fillPath()
        c.setBlendMode(.normal)
        if ink == nil {
            c.setFillColor(rgb(0xFFF7DC))
            c.addEllipse(in: CGRect(x: 512 - r * 0.72, y: 566 - r * 0.72, width: 1.44 * r, height: 1.44 * r)); c.fillPath()
        }
        c.setFillColor(ink ?? rgb(0xFFE3A0))
        for p in few ? [V(130, 226), V(490, 92), V(900, 246)] : [V(150, 240), V(420, 92), V(660, 112), V(880, 258)] {
            let d: CGFloat = ink == nil ? (few ? 56 : 40) : 0
            c.addEllipse(in: CGRect(x: p.x - d, y: p.y - d, width: 2 * d, height: 2 * d)); c.fillPath()
        }
    }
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
let g = grow(g1, dense: 520)
print("limbs", g.up.count, "roots", g.down.count, "leaves", g.leaves.count, "agents", agents(g).count)
let forms: [(String, Others)] = [("h1-sparks", .sparks), ("h2-saplings", .saplings)]
for (name, others) in forms {
    save(icon(g, 1024, others: others), "\(out)/\(name)-1024.png")
    save(icon(g, 128, others: others), "\(out)/\(name)-64@2x.png")
    for s in [32, 16] { save(small(s * 2, tall: false, lights: true), "\(out)/\(name)-\(s)@2x.png") }
}
let sheet = canvas(2400, 1260)
sheet.setFillColor(rgb(0x0E1013)); sheet.fill(CGRect(x: 0, y: 0, width: 2400, height: 1260))
if let image = NSImage(contentsOfFile: CommandLine.arguments[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    sheet.draw(image, in: CGRect(x: 20, y: 680, width: 560, height: 560))
}
for (i, (_, others)) in forms.enumerated() {
    let x = 620 + i * 600
    let big = icon(g, 1024, others: others)
    sheet.draw(big, in: CGRect(x: x, y: 680, width: 560, height: 560))
    sheet.draw(icon(g, 256, others: others), in: CGRect(x: x + 20, y: 540, width: 128, height: 128))
    sheet.draw(icon(g, 128, others: others), in: CGRect(x: x + 180, y: 570, width: 64, height: 64))
    sheet.draw(small(64, tall: false, lights: true), in: CGRect(x: x + 280, y: 586, width: 32, height: 32))
    sheet.draw(small(32, tall: false, lights: true), in: CGRect(x: x + 350, y: 594, width: 16, height: 16))
    // Beside real icons of this Mac, at true size.
    for (k, app) in ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app", "/Applications/Xcode.app"].enumerated() {
        for (row, size) in [64, 32, 16].enumerated() {
            var rect = CGRect(x: 0, y: 0, width: size, height: size)
            if let image = NSWorkspace.shared.icon(forFile: app).cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                sheet.draw(image, in: CGRect(x: x + 400 + k * 52 - (row == 0 ? k * -18 : 0), y: [590, 552, 530][row], width: size, height: size))
            }
        }
    }
    for (row, (bar, ink)) in [(UInt32(0xF2F2F4), UInt32(0)), (0x202226, 0xFFFFFF)].enumerated() {
        let y = 420 - row * 100
        sheet.setFillColor(rgb(bar))
        sheet.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 560, height: 88), cornerWidth: 14, cornerHeight: 14, transform: nil))
        sheet.fillPath()
        sheet.draw(small(36, tall: false, ink: rgb(ink), lights: true), in: CGRect(x: x + 24, y: y + 35, width: 18, height: 18))
        sheet.draw(small(128, tall: false, ink: rgb(ink), lights: true), in: CGRect(x: x + 80, y: y + 12, width: 64, height: 64))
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
// The joins of the trunk, four times as large.
let close = icon(g, 2048, others: .sparks)
for (k, r) in [CGRect(x: 800, y: 780, width: 440, height: 440), CGRect(x: 800, y: 1040, width: 440, height: 440)].enumerated() {
    if let crop = close.cropping(to: r) { sheet.draw(crop, in: CGRect(x: 1840, y: 680 - k * 570 + 0, width: 540, height: 540)) }
}
save(sheet.makeImage()!, "\(out)/logo-orchestrator.png")
