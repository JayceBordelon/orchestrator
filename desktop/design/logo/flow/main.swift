// flow <out dir>: the tree as a few unbroken ribbons, each one line from the
// tip of a root through the trunk into its leaf. Uniform cubic B-splines, so
// every ribbon is curvature continuous by construction, and checked below.
import AppKit

typealias V = SIMD2<Double>
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: CGFloat(a))
}
func mix(_ stops: [(Double, UInt32)], _ t: Double) -> CGColor {
    var i = 0
    while i < stops.count - 2 && t > stops[i + 1].0 { i += 1 }
    let (t0, a) = stops[i], (t1, b) = stops[i + 1]
    let f = max(0, min(1, (t - t0) / (t1 - t0)))
    func part(_ s: UInt32) -> CGFloat { CGFloat(Double(a >> s & 255) * (1 - f) + Double(b >> s & 255) * f) / 255 }
    return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
}
func smooth(_ x: Double) -> Double { let t = max(0, min(1, x)); return t * t * t * (t * (6 * t - 15) + 10) }

struct Ribbon {
    var points: [V]
    var leaf: Double
    var body: Double
    var side: Double

    /// Position and its first two derivatives.
    func at(_ t: Double) -> (V, V, V) {
        let p = [points[0], points[0]] + points + [points[points.count - 1], points[points.count - 1]]
        let spans = Double(p.count - 3)
        let x = min(max(t, 0), 0.999999) * spans
        let i = Int(x), u = x - Double(i)
        let (a, b, c, d) = (p[i], p[i + 1], p[i + 2], p[i + 3])
        let m = 1 - u, uu = u * u, uuu = uu * u
        let w0 = m * m * m / 6, w1 = (3 * uuu - 6 * uu + 4) / 6
        let w2 = (-3 * uuu + 3 * uu + 3 * u + 1) / 6, w3 = uuu / 6
        var pos = a * w0
        pos += b * w1
        pos += c * w2
        pos += d * w3
        let e0 = -m * m / 2, e1 = (3 * uu - 4 * u) / 2, e2 = (-3 * uu + 2 * u + 1) / 2, e3 = uu / 2
        var d1 = a * e0
        d1 += b * e1
        d1 += c * e2
        d1 += d * e3
        var d2 = a * m
        d2 += b * (3 * u - 2)
        d2 += c * (1 - 3 * u)
        d2 += d * u
        return (pos, d1, d2)
    }
    func curvature(_ t: Double) -> Double {
        let (_, a, b) = at(t)
        let l = max((a * a).sum().squareRoot(), 1e-6)
        return (a.x * b.y - a.y * b.x) / (l * l * l)
    }
    /// A brush: fine at the root tip, full in the trunk, slim in the branch,
    /// swelling into the leaf, which closes in a soft point.
    func width(_ t: Double) -> Double {
        let root = body * pow(smooth(t / 0.42), 0.8)
        let waist = 1 - 0.42 * smooth((t - 0.54) / 0.16)
        let u = max(0, (t - 0.60) / 0.40)
        let petal = leaf * pow(sin(.pi * pow(u, 0.92)), 1.25)
        return root * waist * (1 - smooth((t - 0.86) / 0.14)) + petal + 1.2
    }
    func sides(_ from: Double = 0, _ to: Double = 1, _ scale: Double = 1) -> (left: [V], right: [V]) {
        var left: [V] = [], right: [V] = []
        for i in 0...220 {
            let t = from + (to - from) * Double(i) / 220
            let (p, d, _) = at(t)
            let l = max((d * d).sum().squareRoot(), 1e-6)
            let n = V(-d.y, d.x) / l
            let w = width(t) / 2 * scale
            // A leaf is fuller on its outer side, like a real one.
            let lean = 0.18 * side * smooth((t - 0.66) / 0.2)
            left.append(p + n * (w * (1 + lean)))
            right.append(p - n * (w * (1 - lean)))
        }
        return (left, right)
    }
    func path(_ scale: Double = 1) -> CGPath {
        let (l, r) = sides(0, 1, scale)
        let path = CGMutablePath()
        path.addLines(between: (l + r.reversed()).map { CGPoint(x: $0.x, y: $0.y) })
        path.closeSubpath()
        return path
    }
}

/// Everything sits in one oval, 400 by 440 around the middle.
func tree(_ ks: [Double], body: Double, leaf: Double, wind: Double, heavy: Double = 1) -> [Ribbon] {
    let most = ks.map(abs).max()!
    let bend: (V) -> V = { p in
        // A gentle turn: nothing at the ground, more toward the top, a little
        // the other way below.
        let h = (p.y - 430) / 480
        return V(p.x + wind * (h > 0 ? 120 * h * h : -46 * h * h), p.y - (h > 0 ? abs(wind) * 12 * h * h : 0))
    }
    return ks.enumerated().map { index, k in
        let u = k / most
        let a = abs(u)
        // Each strand crosses the trunk once, so the crown's left comes from
        // the right root. That is the braid.
        let r = -u
        let uneven = [0.0, 18, -14, 10, -20, 14, -8][index % 7]
        let root = V(512 + r * 372 + uneven * 0.6, 96 + a * a * 150 + uneven)
        let tip = V(512 + u * 392, 916 - a * a * 250 - abs(uneven) * 0.5)
        let points = [
            root,
            V(512 + r * 292, 190 + a * a * 96 + uneven * 0.6),
            V(512 + r * 156, 296 + a * 22),
            V(512 + r * 54, 372),
            V(512 + r * 16, 428),
            V(512 + u * 14, 494),
            V(512 + u * 46, 556),
            V(512 + u * 128, 636 - a * 10),
            V(512 + u * 262, 750 - a * 84),
            V(512 + u * 348, 836 - a * 150),
            tip,
        ].map(bend)
        return Ribbon(points: points, leaf: leaf * (1 - 0.10 * a), body: body * heavy, side: u >= 0 ? 1 : -1)
    }
}
let f1: (Int) -> [Ribbon] = { detail in
    switch detail {
    case 2: tree([-3, 3, -2, 2, -1, 1, 0], body: 70, leaf: 172, wind: 0)
    case 1: tree([-2, 2, -1, 1, 0], body: 88, leaf: 214, wind: 0)
    default: tree([-1, 1, 0], body: 150, leaf: 300, wind: 0)
    }
}
let f2: (Int) -> [Ribbon] = { detail in
    switch detail {
    case 2: tree([-3, 3, -2, 2, -1, 1, 0], body: 70, leaf: 172, wind: 1)
    case 1: tree([-2, 2, -1, 1, 0], body: 88, leaf: 214, wind: 0.9)
    default: tree([-1, 1, 0], body: 150, leaf: 300, wind: 0.7)
    }
}
let along: [(Double, UInt32)] = [(0, 0xE79A2E), (0.18, 0xFFCF73), (0.40, 0xFFF0CF), (0.56, 0xF2FFF9), (0.72, 0x8DE9D3), (0.88, 0x35BFA6), (1, 0xBFF6EA)]

func canvas(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func gradient(_ stops: [(UInt32, Double, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}
/// One ribbon on its own layer: color runs along it, the leaf is clear glass,
/// the light edge fades in and out with it.
func paint(_ r: Ribbon, in c: CGContext, size: Int, opaque: Bool) {
    let unit = CGFloat(size) / 1024
    c.saveGState()
    if !opaque { c.setShadow(offset: CGSize(width: 0, height: -5 * unit), blur: 20 * unit, color: rgb(0x00130F, 0.30)) }
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    c.saveGState()
    c.addPath(r.path())
    c.clip()
    let n = 240
    for i in 0..<n {
        let t = Double(i) / Double(n)
        let (p, d, _) = r.at(t), (q, e, _) = r.at(min(t + 3.0 / Double(n), 1))
        func normal(_ d: V) -> V { let l = max((d * d).sum().squareRoot(), 1e-6); return V(-d.y, d.x) / l }
        let a = normal(d) * 260, b = normal(e) * 260
        c.addLines(between: [p + a, p - a, q - b, q + b].map { CGPoint(x: $0.x, y: $0.y) })
        c.closePath()
        c.setFillColor(mix(along, t))
        c.fillPath()
    }
    if !opaque {
        // Light across the leaf.
        let (tip, _, _) = r.at(0.98), (base, _, _) = r.at(0.66)
        c.setBlendMode(.softLight)
        c.drawLinearGradient(
            gradient([(0x00332D, 0.55, 0), (0xFFFFFF, 0.0, 0.5), (0xFFFFFF, 0.75, 1)]),
            start: CGPoint(x: base.x + 90 * r.side, y: base.y - 60), end: CGPoint(x: tip.x - 90 * r.side, y: tip.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setBlendMode(.normal)
    }
    c.restoreGState()
    if !opaque {
        // Clear toward the leaf, solid below. One gradient, no seam.
        c.setBlendMode(.destinationIn)
        c.drawLinearGradient(gradient([(0, 1, 0), (0, 1, 0.42), (0, 0.60, 0.72), (0, 0.66, 1)]), start: CGPoint(x: 512, y: 60), end: CGPoint(x: 512, y: 940), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setBlendMode(.normal)
        // The edge of light, thin as the ribbon thins.
        let (l, rr) = r.sides()
        for (edge, power) in [(r.side > 0 ? l : rr, 0.95), (r.side > 0 ? rr : l, 0.35)] {
            for i in 0..<edge.count - 1 {
                let t = Double(i) / 220
                let strength = smooth((t - 0.50) / 0.22) * power
                guard strength > 0.01 else { continue }
                c.move(to: CGPoint(x: edge[i].x, y: edge[i].y))
                c.addLine(to: CGPoint(x: edge[i + 1].x, y: edge[i + 1].y))
                c.setLineCap(.round)
                c.setLineWidth(CGFloat(1.2 + 3.4 * strength))
                c.setStrokeColor(rgb(0xF4FFFC, strength * 0.8))
                c.strokePath()
            }
        }
    }
    c.endTransparencyLayer()
    c.restoreGState()
}
func icon(_ ribbons: [Ribbon], _ size: Int, flat: Bool = false) -> CGImage {
    let c = canvas(size, size)
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    c.addPath(CGPath(roundedRect: CGRect(x: 60, y: 60, width: 904, height: 904), cornerWidth: 204, cornerHeight: 204, transform: nil))
    c.clip()
    let all: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    c.drawLinearGradient(gradient([(0x0C4148, 1, 0), (0x062630, 1, 0.5), (0x03131A, 1, 1)]), start: CGPoint(x: 400, y: 964), end: CGPoint(x: 620, y: 60), options: all)
    c.drawRadialGradient(gradient([(0x23B39A, 0.5, 0), (0x23B39A, 0, 1)]), startCenter: CGPoint(x: 512, y: 700), startRadius: 0, endCenter: CGPoint(x: 512, y: 700), endRadius: 500, options: [])
    c.drawRadialGradient(gradient([(0xF2AE45, 0.34, 0), (0xF2AE45, 0, 1)]), startCenter: CGPoint(x: 512, y: 330), startRadius: 0, endCenter: CGPoint(x: 512, y: 330), endRadius: 400, options: [])
    c.translateBy(x: 512, y: 512)
    c.scaleBy(x: 0.82, y: 0.82)
    c.translateBy(x: -512, y: -506)
    if !flat {
        // The glow of the roots and the trunk.
        for r in ribbons {
            c.saveGState()
            c.setShadow(offset: .zero, blur: 26 * CGFloat(size) / 1024, color: rgb(0xFFBE5C, 0.55))
            c.clip(to: CGRect(x: 0, y: 0, width: 1024, height: 560))
            c.addPath(r.path())
            c.setFillColor(rgb(0xFFD48A))
            c.fillPath()
            c.restoreGState()
        }
    }
    for r in ribbons { paint(r, in: c, size: size, opaque: flat) }
    return c.makeImage()!
}
func glyph(_ ribbons: [Ribbon], _ size: Int, _ ink: CGColor) -> CGImage {
    let c = canvas(size, size)
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    c.setFillColor(ink)
    for r in ribbons { c.addPath(r.path()); c.fillPath() }
    return c.makeImage()!
}
func save(_ image: CGImage, _ path: String) {
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
let out = CommandLine.arguments[1]
let versions: [(String, (Int) -> [Ribbon])] = [("f1-calm", f1), ("f2-wind", f2)]
for (name, make) in versions {
    save(icon(make(2), 1024), "\(out)/\(name)-1024.png")
    save(icon(make(1), 128), "\(out)/\(name)-64@2x.png")
    for s in [32, 16] { save(icon(make(0), s * 2, flat: true), "\(out)/\(name)-\(s)@2x.png") }
    // Curvature has no jumps when the step between samples shrinks with them.
    var worst = 0.0
    for r in make(2) {
        let n = 20_000
        var last = r.curvature(0.02)
        for i in 1...n {
            let t = 0.02 + 0.96 * Double(i) / Double(n)
            let k = r.curvature(t)
            worst = max(worst, abs(k - last))
            last = k
        }
    }
    print(name, "largest curvature step over 20000 samples", String(format: "%.6f per unit", worst))
}
let sheet = canvas(1800, 1260)
sheet.setFillColor(rgb(0x0E1013)); sheet.fill(CGRect(x: 0, y: 0, width: 1800, height: 1260))
let n1 = NSImage(contentsOfFile: CommandLine.arguments[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil)
if let n1 { sheet.draw(n1, in: CGRect(x: 20, y: 680, width: 560, height: 560)) }
for (i, (_, make)) in versions.enumerated() {
    let x = 620 + i * 600
    sheet.draw(icon(make(2), 1024), in: CGRect(x: x, y: 680, width: 560, height: 560))
    sheet.draw(icon(make(2), 256), in: CGRect(x: x + 20, y: 540, width: 128, height: 128))
    sheet.draw(icon(make(1), 128), in: CGRect(x: x + 180, y: 570, width: 64, height: 64))
    sheet.draw(icon(make(0), 64, flat: true), in: CGRect(x: x + 280, y: 586, width: 32, height: 32))
    sheet.draw(icon(make(0), 32, flat: true), in: CGRect(x: x + 350, y: 594, width: 16, height: 16))
    for (row, (bar, ink)) in [(UInt32(0xF2F2F4), UInt32(0)), (0x202226, 0xFFFFFF)].enumerated() {
        let y = 430 - row * 100
        sheet.setFillColor(rgb(bar))
        sheet.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 560, height: 88), cornerWidth: 14, cornerHeight: 14, transform: nil))
        sheet.fillPath()
        sheet.draw(glyph(make(0), 36, rgb(ink)), in: CGRect(x: x + 24, y: y + 35, width: 18, height: 18))
        sheet.draw(glyph(make(0), 128, rgb(ink)), in: CGRect(x: x + 80, y: y + 12, width: 64, height: 64))
        sheet.draw(glyph(make(2), 160, rgb(ink)), in: CGRect(x: x + 180, y: y + 4, width: 80, height: 80))
    }
    let walls: [(UInt32, UInt32)] = [(0xF4F1EA, 0xCFD8E6), (0x2B1B4B, 0x0B2A3F), (0xFF9A6B, 0x6B3FA0)]
    for (w, (a, b)) in walls.enumerated() {
        let r = CGRect(x: x + w * 188, y: 40, width: 180, height: 180)
        sheet.saveGState(); sheet.clip(to: r)
        sheet.drawLinearGradient(gradient([(a, 1, 0), (b, 1, 1)]), start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
        sheet.restoreGState()
        sheet.draw(icon(make(2), 512), in: r.insetBy(dx: 24, dy: 24))
    }
}
save(sheet.makeImage()!, "\(out)/logo-flow.png")
