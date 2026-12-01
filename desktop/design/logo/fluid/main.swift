import AppKit

// Twelve black thumbnails each of three fluid directions. `fluid <out>`
typealias P = CGPoint
func canvas(_ w: Int, _ h: Int) -> CGContext { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)! }
/// A line with its own width along the way, as one closed form.
func brush(_ p: [P], _ width: (CGFloat) -> CGFloat) -> CGPath {
    var l: [P] = [], r: [P] = []
    for i in p.indices {
        let a = p[max(i - 1, 0)], b = p[min(i + 1, p.count - 1)], n = max(hypot(b.x - a.x, b.y - a.y), 0.001), w = width(CGFloat(i) / CGFloat(p.count - 1)) / 2
        l.append(P(x: p[i].x - (b.y - a.y) / n * w, y: p[i].y + (b.x - a.x) / n * w)); r.append(P(x: p[i].x + (b.y - a.y) / n * w, y: p[i].y - (b.x - a.x) / n * w))
    }
    let path = CGMutablePath(); path.addLines(between: l + r.reversed()); path.closeSubpath(); return path
}
/// A path from a heading whose turn changes smoothly, so it is always fluid.
func walk(_ from: P, _ heading: CGFloat, _ length: CGFloat, _ turn: (CGFloat) -> CGFloat) -> [P] {
    var p = from, h = heading, out = [from]
    for i in 0..<160 { let t = CGFloat(i) / 160; h += turn(t) / 160; p = P(x: p.x + cos(h) * length / 160, y: p.y + sin(h) * length / 160); out.append(p) }
    return out
}
struct Seed { var s: UInt64; mutating func n() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(s >> 33 & 0xFFFFFF) / CGFloat(0xFFFFFF) } }

func gesture(_ c: CGContext, _ k: Int) {
    var s = Seed(s: UInt64(k * 7919 + 13)); for _ in 0..<4 { _ = s.n() }
    let turn = 4.6 + s.n() * 1.9, size = 1050 + s.n() * 350, lean = -0.5 + s.n() * 0.9
    // Sweeps in, once around itself.
    let inward = walk(P(x: 0, y: 0), lean, size, { t in turn * (0.35 + 1.5 * t * t) })
    var all: [CGPath] = [brush(inward) { 8 + 58 * pow(sin(.pi * min(0.5, $0 * 0.62)), 1.4) }]
    let end = inward.last!, before = inward[inward.count - 3], h = atan2(end.y - before.y, end.x - before.x)
    var points = inward
    for i in 0..<5 {
        let f = CGFloat(i) - 2, len = 430 + s.n() * 330
        // Streams away and curls back toward the heart.
        let strand = walk(end, h + f * 0.10, len, { t in -0.9 + f * 0.25 + t * t * (4.4 + f * 0.7) })
        all.append(brush(strand) { (46 - abs(f) * 6) * pow(1 - $0, 0.8) + 3 }); points += strand
    }
    draw(c, all, points)
}
func current(_ c: CGContext, _ k: Int) {
    var s = Seed(s: UInt64(k * 104729 + 7)); for _ in 0..<4 { _ = s.n() }
    let lobes = [2, 3][k % 2], swing = 70 + s.n() * 90, sweep = 3.6 + s.n() * 1.7, squash = 0.72 + s.n() * 0.28, tilt = s.n() * 3
    var strands: [[P]] = []
    for i in 0..<5 {
        let o = CGFloat(i) / 5 * 2 * .pi
        strands.append((0...200).map { j in
            let t = CGFloat(j) / 200, a = o + t * sweep, r = 250 + swing * sin(CGFloat(lobes) * a * 0.5 + o * 1.5) + (t - 0.5) * 120
            let x = r * cos(a), y = r * sin(a) * squash
            return P(x: x * cos(tilt) - y * sin(tilt), y: x * sin(tilt) + y * cos(tilt))
        })
    }
    let box = fit(strands.flatMap { $0 })
    c.concatenate(box)
    // Over and under: a strand clears a gap around itself where it is on top.
    for part in 0..<2 {
        for (i, line) in strands.enumerated() {
            let half = part == 0 ? Array(line[0...104]) : Array(line[96...200])
            let w: (CGFloat) -> CGFloat = { t in let u = part == 0 ? t * 0.52 : 0.48 + t * 0.52; return 10 + 46 * pow(sin(.pi * u), 0.9) }
            c.setBlendMode(.clear); c.addPath(brush(half) { w($0) + 24 * min(1, min($0, 1 - $0) * 12) }); c.fillPath()
            c.setBlendMode(.normal); c.addPath(brush(half, w)); c.fillPath(); _ = i
        }
    }
}
/// Liquid: where the sum of the fields passes one.
func drop(_ c: CGContext, _ k: Int) {
    var s = Seed(s: UInt64(k * 15485863 + 3)); for _ in 0..<4 { _ = s.n() }
    let lean = 0.2 + s.n() * 0.9, body = P(x: 330 + s.n() * 60, y: 700)
    var balls: [(P, CGFloat)] = [(body, 175 + s.n() * 35)], necks: [(P, P, CGFloat)] = []
    // Five moments of parting, flowing down and to one side.
    for i in 0..<5 {
        let a = -.pi * (0.94 - 0.17 * CGFloat(i)) + lean * 0.75, far = [0.92, 1.18, 1.5, 1.85, 2.25][i] * 190 * (0.86 + s.n() * 0.26)
        let p = P(x: body.x + cos(a) * far * 1.15, y: body.y + sin(a) * far * 1.25), r = [92, 80, 72, 62, 56][i] * (0.85 + s.n() * 0.3)
        balls.append((p, CGFloat(r))); if i < 4 { necks.append((body, p, [34, 25, 17, 9][i])) }
    }
    var xs: [P] = []; for b in balls { xs += [P(x: b.0.x - b.1, y: b.0.y - b.1), P(x: b.0.x + b.1, y: b.0.y + b.1)] }
    let m = fit(xs).inverted(), n = 220
    var bytes = [UInt8](repeating: 0, count: n * n)
    for y in 0..<n { for x in 0..<n {
        let q = P(x: (CGFloat(x) + 0.5) / CGFloat(n) * 1000, y: (CGFloat(y) + 0.5) / CGFloat(n) * 1000).applying(m)
        var f: CGFloat = 0
        for b in balls { let d = hypot(q.x - b.0.x, q.y - b.0.y) / b.1; f += exp(-(d * d - 1) * 2.2) }
        for e in necks { let v = P(x: e.1.x - e.0.x, y: e.1.y - e.0.y), l = v.x * v.x + v.y * v.y, t = min(1, max(0, ((q.x - e.0.x) * v.x + (q.y - e.0.y) * v.y) / l)); let d = hypot(q.x - e.0.x - v.x * t, q.y - e.0.y - v.y * t) / e.2; f += exp(-(d * d - 1) * 1.3) * 0.75 }
        bytes[(n - 1 - y) * n + x] = UInt8(max(0, min(255, (f - 0.94) / 0.12 * 255)))
    } }
    let mask = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    c.clip(to: CGRect(x: 0, y: 0, width: 1000, height: 1000), mask: mask); c.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
}
func fit(_ p: [P]) -> CGAffineTransform {
    let x0 = p.map(\.x).min()!, x1 = p.map(\.x).max()!, y0 = p.map(\.y).min()!, y1 = p.map(\.y).max()!, k = 820 / max(x1 - x0, y1 - y0)
    return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: 500 - (x0 + x1) / 2 * k, ty: 500 - (y0 + y1) / 2 * k)
}
func draw(_ c: CGContext, _ paths: [CGPath], _ points: [P]) { c.concatenate(fit(points)); for p in paths { c.addPath(p); c.fillPath() } }

let out = CommandLine.arguments[1], cell = 150
let sheet = canvas(12 * cell + 20, 3 * (cell + 70) + 20)
sheet.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)); sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
for (row, make) in [gesture, drop, current].enumerated() {
    for k in 0..<12 {
        let c = canvas(600, 600); c.scaleBy(x: 0.6, y: 0.6); c.setFillColor(CGColor(gray: 0, alpha: 1)); make(c, k)
        let image = c.makeImage()!, y = sheet.height - (row + 1) * (cell + 70)
        sheet.interpolationQuality = .high
        sheet.draw(image, in: CGRect(x: 10 + k * cell + 10, y: y + 50, width: cell - 20, height: cell - 20))
        sheet.draw(image, in: CGRect(x: 10 + k * cell + 58, y: y + 10, width: 32, height: 32))
    }
}
try! NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/thumbnails.png"))
