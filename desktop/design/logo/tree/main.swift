// tree <out dir>: the three tree directions, as glass, as small forms and as
// plain black silhouettes to judge the shape alone.
import AppKit

typealias V = CGPoint
func v(_ x: CGFloat, _ y: CGFloat) -> V { V(x: x, y: y) }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: a)
}
func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}
func bezier(_ a: V, _ b: V, _ c: V, _ d: V, _ t: CGFloat) -> V {
    let m = 1 - t
    return v(
        a.x * m * m * m + 3 * b.x * m * m * t + 3 * c.x * m * t * t + d.x * t * t * t,
        a.y * m * m * m + 3 * b.y * m * m * t + 3 * c.y * m * t * t + d.y * t * t * t)
}
/// A line that starts `wide` and ends in a fine point.
func taper(_ a: V, _ b: V, _ c: V, _ d: V, wide: CGFloat, fine: CGFloat = 2) -> CGPath {
    var left: [V] = [], right: [V] = []
    let count = 60
    for i in 0...count {
        let t = CGFloat(i) / CGFloat(count)
        let p = bezier(a, b, c, d, t), q = bezier(a, b, c, d, min(t + 0.01, 1)), o = bezier(a, b, c, d, max(t - 0.01, 0))
        let dx = q.x - o.x, dy = q.y - o.y, l = max(hypot(dx, dy), 0.001)
        let w = (fine + (wide - fine) * pow(1 - t, 0.9)) / 2
        left.append(v(p.x - dy / l * w, p.y + dx / l * w))
        right.append(v(p.x + dy / l * w, p.y - dx / l * w))
    }
    let path = CGMutablePath()
    path.addLines(between: left + right.reversed())
    path.closeSubpath()
    return path
}
func polygon(_ points: [V], corner: CGFloat = 0) -> CGPath {
    let path = CGMutablePath()
    guard corner > 0 else {
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }
    let n = points.count
    for i in 0..<n {
        let a = points[i], b = points[(i + 1) % n], c = points[(i + 2) % n]
        if i == 0 { path.move(to: v((a.x + b.x) / 2, (a.y + b.y) / 2)) }
        path.addArc(tangent1End: b, tangent2End: v((b.x + c.x) / 2, (b.y + c.y) / 2), radius: corner)
    }
    path.closeSubpath()
    return path
}
func mirror(_ p: V) -> V { v(1024 - p.x, p.y) }

/// Roots of different length, each forked once, all ending in fine points.
/// Detail 2 is the whole system, 1 is five plain roots, 0 is three.
func roots(_ detail: Int, top: V, wide: CGFloat) -> [CGPath] {
    if detail == 0 {
        return [
            taper(v(top.x - 20, top.y + 40), v(470, top.y - 110), v(360, top.y - 150), v(150, top.y - 210), wide: wide * 1.4, fine: 26),
            taper(v(top.x, top.y + 60), v(512, top.y - 60), v(520, top.y - 180), v(512, top.y - 330), wide: wide * 1.5, fine: 26),
            taper(v(top.x + 20, top.y + 40), v(554, top.y - 110), v(664, top.y - 150), v(874, top.y - 210), wide: wide * 1.4, fine: 26),
        ]
    }
    let y = top.y
    var paths = [
        taper(v(488, y + 40), v(470, y - 70), v(360, y - 80), v(150, y - 150), wide: wide),
        taper(v(496, y + 30), v(486, y - 110), v(400, y - 170), v(300, y - 310), wide: wide * 0.9),
        taper(v(512, y + 40), v(512, y - 100), v(530, y - 220), v(496, y - 372), wide: wide),
        taper(v(528, y + 30), v(540, y - 100), v(640, y - 160), v(704, y - 330), wide: wide * 0.9),
        taper(v(536, y + 40), v(556, y - 60), v(690, y - 110), v(888, y - 186), wide: wide),
    ]
    if detail == 2 {
        paths += [
            taper(v(330, y - 98), v(270, y - 120), v(220, y - 180), v(178, y - 256), wide: wide * 0.42),
            taper(v(404, y - 176), v(400, y - 230), v(404, y - 290), v(384, y - 366), wide: wide * 0.38),
            taper(v(516, y - 160), v(540, y - 220), v(580, y - 270), v(590, y - 350), wide: wide * 0.40),
            taper(v(606, y - 158), v(680, y - 206), v(760, y - 226), v(800, y - 300), wide: wide * 0.46),
            taper(v(664, y - 96), v(740, y - 112), v(810, y - 84), v(870, y - 92), wide: wide * 0.40),
            taper(v(352, y - 84), v(290, y - 74), v(220, y - 52), v(160, y - 70), wide: wide * 0.36),
        ]
    }
    return paths
}
/// A short trunk that flares into the roots and opens into the crown.
func trunk(_ bottom: CGFloat, _ top: CGFloat, waist: CGFloat, foot: CGFloat, head: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let middle = (bottom + top) / 2
    path.move(to: v(512 - foot, bottom))
    path.addCurve(to: v(512 - head, top), control1: v(512 - waist, middle - 30), control2: v(512 - waist, middle + 20))
    path.addLine(to: v(512 + head, top))
    path.addCurve(to: v(512 + foot, bottom), control1: v(512 + waist, middle + 20), control2: v(512 + waist, middle - 30))
    path.closeSubpath()
    return path
}

struct Tree { var panes: [(CGPath, Int)]; var trunk: [CGPath]; var roots: [CGPath]; var strands: [CGPath] = [] }

/// N1: overlapping panes that make one wide, low canopy.
func n1(_ detail: Int) -> Tree {
    let all: [([V], Int)] = [
        ([v(120, 600), v(200, 742), v(372, 790), v(470, 660), v(430, 540), v(230, 520)], 0),
        ([v(904, 612), v(830, 752), v(660, 800), v(554, 668), v(594, 540), v(790, 526)], 1),
        ([v(220, 700), v(316, 862), v(500, 898), v(590, 742), v(500, 600), v(310, 610)], 2),
        ([v(806, 708), v(716, 874), v(520, 910), v(436, 752), v(524, 600), v(716, 616)], 3),
        ([v(334, 640), v(400, 800), v(520, 846), v(640, 806), v(694, 646), v(512, 520)], 4),
    ]
    let panes = (detail == 0 ? [] : all).map { (polygon($0.0, corner: 26), $0.1) }
    let small = [(polygon([v(110, 600), v(190, 760), v(340, 880), v(512, 924), v(684, 880), v(834, 760), v(914, 600), v(740, 500), v(512, 530), v(284, 500)], corner: 40), 4)]
    return Tree(
        panes: detail == 0 ? small : panes, trunk: [trunk(392, 620, waist: 34, foot: 62, head: 70)],
        roots: roots(detail, top: v(512, 400), wide: detail == 0 ? 74 : 46))
}
/// N2: a front emblem, crown and roots as mirrored fans of thin strands.
func n2(_ detail: Int) -> Tree {
    var strands: [CGPath] = []
    let tips: [(CGFloat, CGFloat)] = [(120, 640), (176, 742), (262, 828), (378, 892), (512, 914), (646, 892), (762, 828), (848, 742), (904, 640)]
    for (x, y) in detail == 0 ? [tips[0], tips[2], tips[4], tips[6], tips[8]] : tips {
        let side = (x - 512) / 392
        let wide: CGFloat = detail == 0 ? 74 : 32
        strands.append(taper(v(512 + side * 16, 440), v(512 + side * 24, 580), v(512 + side * 230, 590 + 80 * (1 - abs(side))), v(x, y), wide: wide, fine: detail == 0 ? 60 : 12))
    }
    let dome = polygon([v(104, 612), v(160, 752), v(258, 852), v(380, 914), v(512, 936), v(644, 914), v(766, 852), v(864, 752), v(920, 612), v(730, 520), v(512, 500), v(294, 520)], corner: 60)
    return Tree(
        panes: detail == 0 ? [] : [(dome, 5)], trunk: [trunk(380, 560, waist: 30, foot: 60, head: 46)],
        roots: roots(detail, top: v(512, 400), wide: detail == 0 ? 74 : 42), strands: strands)
}
/// N3: geometry only. A hexagon canopy of three panes, five straight roots.
func n3(_ detail: Int) -> Tree {
    let hex = [v(112, 640), v(290, 906), v(734, 906), v(912, 640), v(700, 500), v(324, 500)]
    let base = v(512, 500)
    let panes: [(CGPath, Int)] = detail == 0
        ? [(polygon(hex, corner: 36), 4)]
        : [
            (polygon([hex[0], hex[1], v(420, 906), base, hex[5]], corner: 22), 0),
            (polygon([v(350, 906), v(674, 906), base], corner: 20), 2),
            (polygon([v(604, 906), hex[2], hex[3], hex[4], base], corner: 22), 1),
        ]
    let body = polygon([v(468, 560), v(556, 560), v(546, 460), v(576, 384), v(448, 384), v(478, 460)])
    func straight(_ a: V, _ knee: V, _ b: V, _ w: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let dx = knee.x - a.x, dy = knee.y - a.y, l = hypot(dx, dy)
        let ex = b.x - knee.x, ey = b.y - knee.y, m = hypot(ex, ey)
        path.addLines(between: [
            v(a.x - dy / l * w / 2, a.y + dx / l * w / 2), v(knee.x - (dy / l + ey / m) * w / 5, knee.y + (dx / l + ex / m) * w / 5), b,
            v(knee.x + (dy / l + ey / m) * w / 5, knee.y - (dx / l + ex / m) * w / 5), v(a.x + dy / l * w / 2, a.y - dx / l * w / 2),
        ])
        path.closeSubpath()
        return path
    }
    let w: CGFloat = detail == 0 ? 92 : 50
    var legs = [
        straight(v(470, 400), v(380, 320), v(150, 264), w), straight(v(512, 400), v(512, 240), v(512, 78), w),
        straight(v(554, 400), v(644, 320), v(874, 240), w),
    ]
    if detail > 0 {
        legs += [straight(v(490, 400), v(430, 260), v(318, 118), w * 0.9), straight(v(534, 400), v(594, 250), v(724, 150), w * 0.9)]
    }
    return Tree(panes: panes, trunk: [body], roots: legs)
}

func context(_ size: Int) -> CGContext {
    let c = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    return c
}
func save(_ c: CGContext, _ path: String) {
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: path))
}
func silhouette(_ tree: Tree, _ color: CGColor, in c: CGContext) {
    c.setFillColor(color)
    for p in tree.panes.map(\.0) + tree.trunk + tree.roots + tree.strands {
        c.addPath(p)
        c.fillPath()
    }
}
/// The small drawing: solid, crisp, crown cool and roots warm.
func simple(_ tree: Tree, _ size: Int, plate: Bool, ink: CGColor? = nil) -> CGContext {
    let c = context(size)
    if plate {
        c.addPath(CGPath(roundedRect: CGRect(x: 60, y: 60, width: 904, height: 904), cornerWidth: 204, cornerHeight: 204, transform: nil))
        c.clip()
        c.drawLinearGradient(gradient([(0x0E4D4B, 1, 0), (0x071F24, 1, 1)]), start: v(300, 964), end: v(724, 60), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.translateBy(x: 512, y: 512)
        c.scaleBy(x: 0.86, y: 0.86)
        c.translateBy(x: -512, y: -512)
    }
    if let ink {
        silhouette(tree, ink, in: c)
    } else {
        c.setFillColor(rgb(0xBFF5E6))
        for p in tree.panes.map(\.0) + tree.strands { c.addPath(p); c.fillPath() }
        c.setFillColor(rgb(0xF2FFFB))
        for p in tree.trunk { c.addPath(p); c.fillPath() }
        c.setFillColor(rgb(0xF6C667))
        for p in tree.roots { c.addPath(p); c.fillPath() }
    }
    return c
}
func glass(_ tree: Tree, _ size: Int, lightRoots: Bool) -> CGContext {
    let c = context(size)
    c.addPath(CGPath(roundedRect: CGRect(x: 60, y: 60, width: 904, height: 904), cornerWidth: 204, cornerHeight: 204, transform: nil))
    c.clip()
    c.drawLinearGradient(gradient([(0x0B3A40, 1, 0), (0x06222B, 1, 0.5), (0x04141B, 1, 1)]), start: v(400, 964), end: v(620, 60), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([(0x1FA38C, 0.55, 0), (0x1FA38C, 0, 1)]), startCenter: v(512, 720), startRadius: 0, endCenter: v(512, 720), endRadius: 520, options: [])
    c.drawRadialGradient(gradient([(0xF0B24A, 0.30, 0), (0xF0B24A, 0, 1)]), startCenter: v(512, 330), startRadius: 0, endCenter: v(512, 330), endRadius: 420, options: [])
    c.translateBy(x: 512, y: 512)
    c.scaleBy(x: 0.84, y: 0.84)
    c.translateBy(x: -512, y: -500)

    // Roots: lines of warm light, bright at the trunk, fine at the end.
    for (pass, alpha) in [(26, 0.5), (10, 0.8), (0, 1.0)] as [(CGFloat, CGFloat)] {
        c.saveGState()
        if pass > 0 { c.setShadow(offset: .zero, blur: pass * CGFloat(size) / 1024 * 1.6, color: rgb(0xFFB84D, alpha)) }
        for p in tree.roots {
            c.saveGState()
            c.addPath(p)
            if pass > 0 { c.setFillColor(rgb(0xF2B552)); c.fillPath(); c.restoreGState(); continue }
            c.clip()
            c.drawLinearGradient(
                gradient([(0xFFF6DA, 1, 0), (0xFFD27A, 1, 0.35), (0xD98E2B, 1, 1)]), start: v(512, 440), end: v(512, 60),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            c.restoreGState()
        }
        c.restoreGState()
    }
    // Panes, back to front, each with its own tint, light edge and shadow.
    let tints: [(UInt32, UInt32)] = [(0x0FA37F, 0x0B5E63), (0x18B68F, 0x0C6570), (0x52D8B4, 0x118378), (0x7BE3CB, 0x15938A), (0xDDFBF3, 0x45C2AE), (0x3CC6A2, 0x0E6C6C)]
    for (p, index) in tree.panes {
        let (light, deep) = tints[index]
        let see: CGFloat = index == 5 ? 0.34 : 0.56
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -8), blur: 26, color: rgb(0x01100F, 0.45))
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.saveGState()
        c.addPath(p)
        c.clip()
        let box = p.boundingBoxOfPath
        c.drawLinearGradient(gradient([(light, see + 0.2, 0), (deep, see, 1)]), start: v(box.minX + box.width * 0.2, box.maxY), end: v(box.maxX - box.width * 0.2, box.minY), options: [])
        // A sheen across the pane.
        c.drawLinearGradient(gradient([(0xFFFFFF, 0.34, 0), (0xFFFFFF, 0, 0.42), (0xFFFFFF, 0.10, 1)]), start: v(box.minX, box.maxY), end: v(box.maxX, box.minY), options: [])
        c.restoreGState()
        c.endTransparencyLayer()
        c.restoreGState()
        c.saveGState()
        c.addPath(p)
        c.setLineWidth(7)
        c.replacePathWithStrokedPath()
        c.clip()
        c.drawLinearGradient(gradient([(0xFFFFFF, 0.95, 0), (0xFFFFFF, 0.18, 0.55), (0xDFFFF7, 0.55, 1)]), start: v(box.minX, box.maxY), end: v(box.maxX, box.minY), options: [])
        c.restoreGState()
    }
    for p in tree.strands {
        c.saveGState()
        c.addPath(p)
        c.clip()
        c.drawLinearGradient(gradient([(0xFFE9B8, 1, 0), (0xC9F7EA, 1, 0.45), (0xF4FFFC, 1, 1)]), start: v(512, 440), end: v(512, 920), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    // The trunk: clear, lit from its foot, with a braid of strands in it.
    for p in tree.trunk {
        c.saveGState()
        c.setShadow(offset: .zero, blur: 18, color: rgb(0xFFD896, 0.5))
        c.addPath(p)
        c.setFillColor(rgb(0xEAFBF4))
        c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(p)
        c.clip()
        c.drawLinearGradient(gradient([(0xFFE2A0, 1, 0), (0xF4FFFA, 1, 0.5), (0x8FE6D0, 1, 1)]), start: v(512, 390), end: v(512, 620), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setLineWidth(5)
        for k in 0..<3 {
            let path = CGMutablePath()
            for i in 0...40 {
                let y = 372 + CGFloat(i) * 6.4
                let x = 512 + 30 * sin(CGFloat(i) / 40 * 4.4 + CGFloat(k) * 2.09)
                i == 0 ? path.move(to: v(x, y)) : path.addLine(to: v(x, y))
            }
            c.addPath(path)
            c.setStrokeColor(rgb(0x1C8F82, 0.42))
            c.strokePath()
        }
        c.restoreGState()
    }
    return c
}

let out = CommandLine.arguments[1]
let directions: [(String, (Int) -> Tree)] = [("n1-canopy", n1), ("n2-fans", n2), ("n3-geometric", n3)]
for (name, make) in directions {
    save(glass(make(2), 1024, lightRoots: true), "\(out)/\(name)-1024.png")
    save(glass(make(1), 128, lightRoots: true), "\(out)/\(name)-64@2x.png")
    for size in [32, 16] { save(simple(make(0), size * 2, plate: true), "\(out)/\(name)-\(size)@2x.png") }
}
func sheet(_ draw: (CGContext) -> Void, _ width: Int, _ height: Int, _ path: String) {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(c)
    save(c, path)
}
func image(_ c: CGContext) -> CGImage { c.makeImage()! }
sheet({ c in
    c.setFillColor(rgb(0xFFFFFF)); c.fill(CGRect(x: 0, y: 0, width: 1500, height: 520))
    for (i, (_, make)) in directions.enumerated() {
        let x = i * 500
        c.draw(image(simple(make(2), 800, plate: false, ink: rgb(0))), in: CGRect(x: x + 50, y: 120, width: 400, height: 400))
        c.draw(image(simple(make(0), 128, plate: false, ink: rgb(0))), in: CGRect(x: x + 60, y: 30, width: 64, height: 64))
        c.draw(image(simple(make(0), 64, plate: false, ink: rgb(0))), in: CGRect(x: x + 170, y: 40, width: 32, height: 32))
        c.draw(image(simple(make(0), 32, plate: false, ink: rgb(0))), in: CGRect(x: x + 250, y: 46, width: 16, height: 16))
    }
}, 1500, 520, "\(out)/silhouettes.png")
sheet({ c in
    c.setFillColor(rgb(0x0E1013)); c.fill(CGRect(x: 0, y: 0, width: 1800, height: 1020))
    for (i, (_, make)) in directions.enumerated() {
        let x = i * 600
        c.draw(image(glass(make(2), 1024, lightRoots: true)), in: CGRect(x: x + 20, y: 430, width: 560, height: 560))
        c.draw(image(glass(make(2), 256, lightRoots: true)), in: CGRect(x: x + 40, y: 280, width: 128, height: 128))
        c.draw(image(glass(make(1), 128, lightRoots: true)), in: CGRect(x: x + 200, y: 300, width: 64, height: 64))
        c.draw(image(simple(make(0), 64, plate: true)), in: CGRect(x: x + 300, y: 310, width: 32, height: 32))
        c.draw(image(simple(make(0), 32, plate: true)), in: CGRect(x: x + 370, y: 318, width: 16, height: 16))
        for (row, (bar, ink)) in [(0xF2F2F4, 0x000000), (0x202226, 0xFFFFFF)].enumerated() {
            let y = 150 - row * 100
            c.setFillColor(rgb(UInt32(bar)))
            c.addPath(CGPath(roundedRect: CGRect(x: x + 40, y: y, width: 520, height: 84), cornerWidth: 14, cornerHeight: 14, transform: nil))
            c.fillPath()
            c.draw(image(simple(make(0), 36, plate: false, ink: rgb(UInt32(ink)))), in: CGRect(x: x + 70, y: y + 33, width: 18, height: 18))
            c.draw(image(simple(make(0), 128, plate: false, ink: rgb(UInt32(ink)))), in: CGRect(x: x + 130, y: y + 10, width: 64, height: 64))
            c.draw(image(simple(make(1), 128, plate: false, ink: rgb(UInt32(ink)))), in: CGRect(x: x + 230, y: y + 10, width: 64, height: 64))
        }
    }
}, 1800, 1020, "\(out)/logo-trees.png")
