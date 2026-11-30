import AppKit

// An agent that directs others, four directions. `agent <out>`
typealias P = CGPoint
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
}
func gradient(_ s: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: s.map { rgb($0.0, $0.1) } as CFArray, locations: s.map { $0.2 })!
}
func canvas(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
enum Light { case working, asking, done, idle, core
    var tint: UInt32 { switch self { case .working: 0x8CF5DF; case .asking: 0xFFB27A; case .done: 0xA9F0BC; case .idle: 0x6FA8A2; case .core: 0xFFE7B0 } }
    var strength: CGFloat { switch self { case .core: 1; case .working: 1; case .asking: 0.95; case .done: 0.7; case .idle: 0.4 } }
}
enum Kind: String, CaseIterable { case a1 = "A1 orb", a2 = "A2 ribbon", a3 = "A3 conductor", a4 = "A4 minimal" }
let states: [Light] = [.done, .working, .asking, .working, .idle]

func glow(_ c: CGContext, _ p: P, _ r: CGFloat, _ h: UInt32, _ a: CGFloat) {
    c.saveGState(); c.setBlendMode(.plusLighter)
    c.drawRadialGradient(gradient([(h, a, 0), (h, a * 0.3, 0.4), (h, 0, 1)]), startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
    c.restoreGState()
}
/// The cursor of a terminal, which says agent.
func spark(_ c: CGContext, _ p: P, _ r: CGFloat, _ l: Light) {
    let rect = CGRect(x: p.x - r * 0.17, y: p.y - r * 0.32, width: r * 0.34, height: r * 0.64)
    glow(c, p, r * 1.1, l.tint, 0.65 * l.strength)
    c.setFillColor(rgb(l == .idle ? 0x9CCBC5 : 0xFFFFFF, 0.35 + 0.65 * l.strength))
    c.addPath(CGPath(roundedRect: rect, cornerWidth: r * 0.08, cornerHeight: r * 0.08, transform: nil)); c.fillPath()
}
func glass(_ c: CGContext, _ shape: CGPath, _ l: Light) {
    let b = shape.boundingBoxOfPath
    c.saveGState(); c.addPath(shape); c.clip()
    c.drawLinearGradient(gradient([(0xE9FFFA, 0.62, 0), (0x7FE9D6, 0.34, 0.5), (0x0E5F60, 0.55, 1)]), start: P(x: b.minX, y: b.maxY), end: P(x: b.maxX, y: b.minY), options: [])
    c.drawRadialGradient(gradient([(l.tint, 0.55 * l.strength, 0), (l.tint, 0, 1)]), startCenter: P(x: b.midX, y: b.midY - b.height * 0.1), startRadius: 0, endCenter: P(x: b.midX, y: b.midY), endRadius: b.width * 0.55, options: [])
    c.drawLinearGradient(gradient([(0xFFFFFF, 0.5, 0), (0xFFFFFF, 0, 1)]), start: P(x: b.midX, y: b.maxY), end: P(x: b.midX, y: b.midY + b.height * 0.12), options: [])
    c.restoreGState()
    c.saveGState(); c.addPath(shape); c.setLineWidth(max(3, b.width * 0.022)); c.replacePathWithStrokedPath(); c.clip()
    c.drawLinearGradient(gradient([(0xFFFFFF, 0.95, 0), (l.tint, 0.5, 0.5), (0xFFFFFF, 0.35, 1)]), start: P(x: b.minX, y: b.maxY), end: P(x: b.maxX, y: b.minY), options: [])
    c.restoreGState()
}
func circle(_ p: P, _ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), transform: nil) }
func soft(_ p: P, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), cornerWidth: r * 0.62, cornerHeight: r * 0.62, transform: nil)
}
func cellShape(_ k: Kind, _ p: P, _ r: CGFloat) -> CGPath { k == .a3 ? hexagon(p, r) : soft(p, r) }
func hexagon(_ p: P, _ r: CGFloat) -> CGPath {
    let points = (0..<6).map { P(x: p.x + r * cos(CGFloat($0) * .pi / 3 + .pi / 6), y: p.y + r * sin(CGFloat($0) * .pi / 3 + .pi / 6)) }
    let path = CGMutablePath()
    path.move(to: P(x: (points[5].x + points[0].x) / 2, y: (points[5].y + points[0].y) / 2))
    for i in 0..<6 { path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % 6], radius: r * 0.34) }
    path.closeSubpath(); return path
}
func cubic(_ a: P, _ b: P, _ d: P, _ e: P, _ t: CGFloat) -> P {
    let u = 1 - t, k = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
    return P(x: k.0 * a.x + k.1 * b.x + k.2 * d.x + k.3 * e.x, y: k.0 * a.y + k.1 * b.y + k.2 * d.y + k.3 * e.y)
}
/// A strand that tapers, as a closed form.
func strand(_ pts: [P], _ w0: CGFloat, _ w1: CGFloat) -> CGPath {
    var left: [P] = [], right: [P] = []
    for i in pts.indices {
        let a = pts[max(i - 1, 0)], b = pts[min(i + 1, pts.count - 1)], n = max(hypot(b.x - a.x, b.y - a.y), 0.01)
        let t = CGFloat(i) / CGFloat(pts.count - 1), w = (w0 + (w1 - w0) * t * t * (3 - 2 * t)) / 2
        left.append(P(x: pts[i].x - (b.y - a.y) / n * w, y: pts[i].y + (b.x - a.x) / n * w))
        right.append(P(x: pts[i].x + (b.y - a.y) / n * w, y: pts[i].y - (b.x - a.x) / n * w))
    }
    let path = CGMutablePath(); path.addLines(between: left + right.reversed()); path.closeSubpath(); return path
}
struct Plan { var core: P; var r: CGFloat; var cells: [(P, CGFloat)]; var lines: [[P]]; var w0: CGFloat; var w1: CGFloat }
func curve(_ a: P, _ b: P, _ d: P, _ e: P) -> [P] { (0...60).map { cubic(a, b, d, e, CGFloat($0) / 60) } }
func plan(_ k: Kind) -> Plan {
    switch k {
    case .a1:
        // Strands leave from inside the core's foot, a hand's width apart.
        let cells: [(P, CGFloat)] = [(P(x: 178, y: 372), 60), (P(x: 338, y: 282), 70), (P(x: 512, y: 246), 82), (P(x: 686, y: 282), 70), (P(x: 846, y: 372), 60)]
        return Plan(core: P(x: 512, y: 690), r: 190, cells: cells, lines: cells.enumerated().map { i, c in
            let x = 512 + CGFloat(i - 2) * 46
            return curve(P(x: x, y: 560), P(x: x, y: 450), P(x: c.0.x, y: c.0.y + 190), P(x: c.0.x, y: c.0.y + c.1 * 0.8)) }, w0: 22, w1: 12)
    case .a2:
        // One ribbon of strands that arches over the core and comes down.
        let core = P(x: 512, y: 600)
        let cells: [(P, CGFloat)] = [(P(x: 170, y: 300), 66), (P(x: 341, y: 300), 66), (P(x: 512, y: 300), 66), (P(x: 683, y: 300), 66), (P(x: 854, y: 300), 66)]
        func arch(_ rx: CGFloat, _ ry: CGFloat) -> [P] {
            [P(x: 512 - rx, y: 340)] + (0...60).map { let a = CGFloat.pi * (1 - CGFloat($0) / 60); return P(x: 512 + rx * cos(a), y: 560 + ry * sin(a)) } + [P(x: 512 + rx, y: 340)]
        }
        return Plan(core: core, r: 112, cells: cells, lines: [arch(342, 310), arch(171, 190), curve(P(x: 512, y: 520), P(x: 512, y: 450), P(x: 512, y: 400), P(x: 512, y: 340))], w0: 26, w1: 26)
    case .a3:
        let core = P(x: 512, y: 590)
        let cells: [(P, CGFloat)] = (0..<5).map { i in let a = (180 + CGFloat(i) * 45) * .pi / 180; return (P(x: 512 + 352 * cos(a), y: 590 + 352 * sin(a)), [78, 88, 100, 88, 78][i]) }
        return Plan(core: core, r: 208, cells: cells, lines: cells.map { c in
            let d = P(x: c.0.x - core.x, y: c.0.y - core.y), n = hypot(d.x, d.y)
            func at(_ r: CGFloat) -> P { P(x: core.x + d.x / n * r, y: core.y + d.y / n * r) }
            return curve(at(215), at(230), at(240), at(n - c.1)) }, w0: 0, w1: 0)
    case .a4:
        let cells: [(P, CGFloat)] = [(P(x: 248, y: 300), 104), (P(x: 512, y: 300), 104), (P(x: 776, y: 300), 104)]
        return Plan(core: P(x: 512, y: 650), r: 190, cells: cells, lines: [curve(P(x: 400, y: 600), P(x: 330, y: 560), P(x: 248, y: 480), P(x: 248, y: 340)), curve(P(x: 512, y: 560), P(x: 512, y: 480), P(x: 512, y: 440), P(x: 512, y: 340)), curve(P(x: 624, y: 600), P(x: 694, y: 560), P(x: 776, y: 480), P(x: 776, y: 340))], w0: 62, w1: 62)
    }
}
func coreShape(_ k: Kind, _ p: Plan) -> CGPath {
    switch k { case .a3: hexagon(p.core, p.r); default: soft(p.core, p.r) }
}
func plate(_ c: CGContext) {
    let shape = CGPath(roundedRect: CGRect(x: 62, y: 62, width: 900, height: 900), cornerWidth: 205, cornerHeight: 205, transform: nil)
    c.saveGState(); c.addPath(shape); c.clip()
    c.drawLinearGradient(gradient([(0x15706A, 1, 0), (0x0B3B45, 1, 0.5), (0x041A22, 1, 1)]), start: P(x: 300, y: 962), end: P(x: 700, y: 62), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([(0x2FD0B6, 0.30, 0), (0x2FD0B6, 0, 1)]), startCenter: P(x: 512, y: 720), startRadius: 0, endCenter: P(x: 512, y: 720), endRadius: 520, options: [])
    c.restoreGState()
    c.addPath(shape); c.setStrokeColor(rgb(0xFFFFFF, 0.16)); c.setLineWidth(4); c.strokePath()
}
func icon(_ k: Kind, _ size: Int) -> CGImage {
    let c = canvas(size, size); c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    plate(c)
    let p = plan(k), all = CGMutablePath()
    for l in p.lines { all.addPath(strand(l, p.w0, p.w1)) }
    // One union, so no joint shows.
    let form = all.normalized(using: .winding)
    glow(c, P(x: p.core.x, y: p.core.y), 330, 0x7FF0DA, 0.28)
    if k != .a3 {
    c.saveGState(); c.addPath(form); c.clip(using: .winding)
    c.drawLinearGradient(gradient([(0xFFE9B8, 0.95, 0), (0xFFD27A, 0.85, 0.35), (0x7FEBD6, 0.75, 0.75), (0x53C9B5, 0.7, 1)]), start: P(x: 512, y: 800), end: P(x: 512, y: 180), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawLinearGradient(gradient([(0xFFFFFF, 0.35, 0), (0xFFFFFF, 0, 1)]), start: P(x: 350, y: 800), end: P(x: 620, y: 500), options: [])
    c.restoreGState()
    c.addPath(form); c.setStrokeColor(rgb(0xFFFFFF, 0.28)); c.setLineWidth(3); c.strokePath()
    }
    // Pulses: three going down, one coming back.
    for (i, l) in p.lines.enumerated() where i != 4 {
        if k == .a3 { let q = l[l.count / 2]; glow(c, q, 120, i == 1 ? 0xA9FFE9 : 0xFFE2A0, 0.9); continue }
        let at = [0.72, 0.5, 0.86, 0.62, 0][i % 5]
        let q = l[Int(Double(l.count - 1) * at)]
        glow(c, q, 46, i == 1 ? 0xA9FFE9 : 0xFFE2A0, 0.8)
    }
    for (i, cell) in p.cells.enumerated() {
        let l = p.cells.count == 3 ? [Light.working, .asking, .done][i] : states[i]
        glow(c, cell.0, cell.1 * 1.9, l.tint, 0.4 * l.strength)
        glass(c, cellShape(k, cell.0, cell.1), l); spark(c, cell.0, cell.1, l)
    }
    glass(c, coreShape(k, p), .core)
    spark(c, p.core, p.r * 0.95, .core)
    return c.makeImage()!
}
/// Drawn for its size: three cells and thick strands.
func small(_ k: Kind, _ size: Int, ink: CGColor? = nil) -> CGImage {
    let c = canvas(size, size); c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    if ink == nil { plate(c) } else { c.translateBy(x: 512, y: 512); c.scaleBy(x: 1.2, y: 1.2); c.translateBy(x: -512, y: -512) }
    let body = ink ?? rgb(0xA8F5E6)
    c.setStrokeColor(body); c.setFillColor(body); c.setLineWidth(60); c.setLineCap(.butt)
    var core = soft(P(x: 512, y: 660), 200), middle = P(x: 512, y: 660)
    let cells: [P]
    switch k {
    case .a1, .a4:
        cells = [P(x: 226, y: 290), P(x: 512, y: 250), P(x: 798, y: 290)]
        for p in cells { let m = CGMutablePath(); let x = 512 + (p.x - 512) * 0.36; m.move(to: P(x: x, y: 520)); m.addCurve(to: p, control1: P(x: x, y: 400), control2: P(x: p.x, y: 440)); c.addPath(m); c.strokePath(); c.addPath(soft(p, 104)); c.fillPath() }
    case .a2:
        cells = [P(x: 220, y: 280), P(x: 512, y: 280), P(x: 804, y: 280)]
        let m = CGMutablePath(); m.move(to: cells[0]); m.addLine(to: P(x: 220, y: 540)); m.addArc(center: P(x: 512, y: 540), radius: 292, startAngle: .pi, endAngle: 0, clockwise: true); m.addLine(to: cells[2])
        c.addPath(m); c.strokePath(); c.move(to: P(x: 512, y: 520)); c.addLine(to: cells[1]); c.strokePath()
        for p in cells { c.addPath(soft(p, 96)); c.fillPath() }
        core = soft(P(x: 512, y: 570), 150); middle = P(x: 512, y: 570)
    case .a3:
        cells = []
        for a in [205.0, 270, 335] { let r = a * .pi / 180; c.addPath(hexagon(P(x: 512 + 352 * cos(r), y: 600 + 352 * sin(r)), 124)); c.fillPath() }
        core = hexagon(P(x: 512, y: 600), 214); middle = P(x: 512, y: 600)
    }
    c.addPath(core); c.fillPath()
    if ink != nil { c.setBlendMode(.clear) } else { c.setFillColor(rgb(0x0A3A42)) }
    let h: CGFloat = k == .a2 ? 130 : 180
    c.addPath(CGPath(roundedRect: CGRect(x: middle.x - h * 0.27, y: middle.y - h / 2, width: h * 0.54, height: h), cornerWidth: 16, cornerHeight: 16, transform: nil)); c.fillPath()
    return c.makeImage()!
}
func silhouette(_ k: Kind, _ size: Int) -> CGImage {
    let c = canvas(size, size); c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let p = plan(k); c.setFillColor(rgb(0))
    for l in p.lines { c.addPath(strand(l, p.w0, p.w1)); c.fillPath() }
    for q in p.cells { c.addPath(cellShape(k, q.0, q.1)); c.fillPath() }
    c.addPath(coreShape(k, p)); c.fillPath()
    return c.makeImage()!
}
func save(_ i: CGImage, _ f: String) { try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: f)) }
let out = CommandLine.arguments[1]
let s = canvas(2000, 1060); s.setFillColor(rgb(0x0E1013)); s.fill(CGRect(x: 0, y: 0, width: 2000, height: 1060))
for (i, k) in Kind.allCases.enumerated() {
    let x = 20 + i * 495, name = k.rawValue.split(separator: " ")[0].lowercased()
    let big = icon(k, 1024); save(big, "\(out)/\(name)-1024.png")
    for n in [32, 16] { save(small(k, n * 2), "\(out)/\(name)-\(n)@2x.png") }
    s.draw(big, in: CGRect(x: x, y: 580, width: 465, height: 465))
    s.draw(icon(k, 128), in: CGRect(x: x + 10, y: 490, width: 64, height: 64))
    s.draw(small(k, 64), in: CGRect(x: x + 95, y: 506, width: 32, height: 32)); s.draw(small(k, 32), in: CGRect(x: x + 145, y: 514, width: 16, height: 16))
    for (n, app) in ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app"].enumerated() {
        for (m, size) in [64, 32, 16].enumerated() { var r = CGRect(x: 0, y: 0, width: size, height: size)
            if let im = NSWorkspace.shared.icon(forFile: app).cgImage(forProposedRect: &r, context: nil, hints: nil) { s.draw(im, in: CGRect(x: x + 190 + n * 140 + [0, 68, 104][m], y: [490, 506, 514][m], width: size, height: size)) } }
    }
    s.setFillColor(rgb(0xF2F2F4)); s.fill(CGRect(x: x, y: 290, width: 465, height: 180))
    s.draw(silhouette(k, 340), in: CGRect(x: x + 10, y: 295, width: 170, height: 170))
    s.draw(small(k, 36, ink: rgb(0)), in: CGRect(x: x + 220, y: 370, width: 18, height: 18)); s.draw(small(k, 200, ink: rgb(0)), in: CGRect(x: x + 290, y: 320, width: 100, height: 100))
    for (w, (a, b)) in [(UInt32(0xF4F1EA), UInt32(0xCFD8E6)), (0x2B1B4B, 0x0B2A3F), (0xFF9A6B, 0x6B3FA0)].enumerated() {
        let r = CGRect(x: x + w * 156, y: 30, width: 150, height: 240); s.saveGState(); s.clip(to: r)
        s.drawLinearGradient(gradient([(a, 1, 0), (b, 1, 1)]), start: P(x: r.minX, y: r.maxY), end: P(x: r.maxX, y: r.minY), options: []); s.restoreGState()
        s.draw(big, in: CGRect(x: r.minX + 10, y: r.minY + 55, width: 130, height: 130))
    }
}
save(s.makeImage()!, "\(out)/agent-directions.png")
