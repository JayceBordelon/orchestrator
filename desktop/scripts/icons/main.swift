// Draws the icons from Mark.swift, the same picture every time.
//   icons <directory>                 icon.iconset and the looks
//   icons --sheet <directory> <old>   the review sheet beside an older picture
import AppKit
import CoreImage

enum Look: String, CaseIterable { case dark, light, tinted }

typealias RGB = SIMD3<Float>
func rgb(_ hex: UInt32) -> RGB { RGB(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255)) / 255 }
func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB { a + (b - a) * t }
func clamp(_ x: Float) -> Float { min(1, max(0, x)) }
func step(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t) }
func bell(_ x: Float) -> Float { exp(-x * x) }

/// Teal at the tail, icy in the braid, gold at the head.
func tone(_ along: Float, _ look: Look) -> RGB {
    let dark: [(Float, RGB)] = [
        (0, rgb(0x96FFF0)), (0.35, rgb(0x46D6C4)), (0.62, rgb(0x78E8D2)), (0.84, rgb(0xFFE2AA)), (1, rgb(0xFFB84E)),
    ]
    let light: [(Float, RGB)] = [
        (0, rgb(0x1FB8A6)), (0.35, rgb(0x0E9C8C)), (0.62, rgb(0x1BA796)), (0.84, rgb(0xE5A53A)), (1, rgb(0xF08A12)),
    ]
    let stops = look == .light ? light : dark
    var color = stops[stops.count - 1].1
    for index in 1..<stops.count where along <= stops[index].0 {
        color = mix(stops[index - 1].1, stops[index].1, (along - stops[index - 1].0) / (stops[index].0 - stops[index - 1].0))
        break
    }
    guard look == .tinted else { return color }
    let grey = color.x * 0.3 + color.y * 0.55 + color.z * 0.15
    return RGB(repeating: 0.35 + grey * 0.65)
}

/// One strand as seen from each pixel: how far it is from its middle, in radii.
struct Field {
    var distance: [Float], along: [Float], depth: [Float], nx: [Float], ny: [Float], radius: [Float]

    init(_ samples: [Mark.Sample], _ side: Int, _ rect: CGRect) {
        let count = side * side
        distance = [Float](repeating: 99, count: count)
        var nearest = [Float](repeating: 1e9, count: count)
        along = [Float](repeating: 0, count: count)
        depth = along; nx = along; ny = along; radius = along
        let scale = Float(rect.width * Mark.share / 2.27)
        for index in 1..<samples.count {
            let a = samples[index - 1], b = samples[index]
            let pa = Mark.place(a.at, in: rect), pb = Mark.place(b.at, in: rect)
            let (ax, ay, bx, by) = (Float(pa.x), Float(pa.y), Float(pb.x), Float(pb.y))
            let (ra, rb) = (max(Float(a.width) * scale / 2, 0.02), max(Float(b.width) * scale / 2, 0.02))
            let reach = max(ra, rb) * 1.7 + 2
            let (dx, dy) = (bx - ax, by - ay)
            let length = max(dx * dx + dy * dy, 1e-9)
            let x0 = max(0, Int(min(ax, bx) - reach)), x1 = min(side - 1, Int(max(ax, bx) + reach))
            let y0 = max(0, Int(min(ay, by) - reach)), y1 = min(side - 1, Int(max(ay, by) + reach))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    let px = Float(x) + 0.5, py = Float(y) + 0.5
                    let t = clamp(((px - ax) * dx + (py - ay) * dy) / length)
                    let cx = ax + dx * t, cy = ay + dy * t, r = ra + (rb - ra) * t
                    let far = ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
                    let at = y * side + x
                    // By the plain distance, so neighbors that differ in width do
                    // not take turns.
                    guard far < nearest[at] else { continue }
                    nearest[at] = far
                    distance[at] = far / r
                    along[at] = Float(a.along) + Float(b.along - a.along) * t
                    depth[at] = Float(a.depth) + Float(b.depth - a.depth) * t
                    nx[at] = far > 1e-4 ? (px - cx) / far : 0
                    ny[at] = far > 1e-4 ? (py - cy) / far : 0
                    radius[at] = r
                }
            }
        }
    }
}

/// Where the lights of the strands are.
let sparks: [Float] = [0.36, 0.46, 0.55, 0.63, 0.41]

/// A pixel of a glass tube: what it adds and how much it covers.
func glass(_ field: Field, _ at: Int, _ strand: Int, _ look: Look, _ fine: Bool) -> (RGB, Float) {
    let q = field.distance[at], along = field.along[at]
    // A stroke thinner than a pixel fades instead of breaking up.
    let edge = clamp((1 - q) * field.radius[at] + 0.5) * clamp(field.radius[at] / 0.55)
    guard edge > 0 else { return (.zero, 0) }
    let base = tone(along, look), gold = step(0.72, 0.95, along)
    guard fine else { return (mix(base, RGB(repeating: 1), 0.12), edge) }
    let inside = min(q, 1), z = (1 - inside * inside).squareRoot()
    // Light from the top left, y up.
    let toward = (field.nx[at] * -0.64 + field.ny[at] * 0.77) * inside
    let rim = step(0.80, 0.985, inside) * pow(clamp(toward), 1.6)
    // The end of the head is round, so what follows the side fades there.
    let body = 1 - step(0.975, 1, along)
    let caustic = bell((toward + 0.44) / 0.26) * (0.34 + 0.26 * along) * (0.35 + 0.65 * body)
    let bend = bell((toward - 0.60) / 0.20) * 0.30 * (0.4 + 0.6 * body)
    let core = bell(inside / 0.50) * (0.20 + 0.34 * gold)
    var color = base * (0.60 + 0.32 * z)
    color = mix(color, look == .light ? base * 0.62 : rgb(0x05272C), bend * (1 - 0.6 * gold))
    color += base * caustic + mix(base, RGB(repeating: 1), 0.45) * core
    color = mix(color, RGB(repeating: 1), rim * (look == .light ? 0.80 : 0.78))
    let spark = bell((along - sparks[strand % sparks.count]) / 0.012) * bell(inside / 0.62)
    if along > 0.2, along < 0.8 { color += mix(base, RGB(repeating: 1), 0.6) * spark * 0.75 }
    // Glass is thicker where one looks along it.
    let thickness = 0.60 + 0.38 * pow(1 - z, 1.4) + 0.34 * gold
    return (color, edge * min(1, thickness))
}

func icon(_ pixels: Int, _ look: Look, plate: Bool = true, size: CGFloat? = nil) -> CGImage {
    let points = size ?? CGFloat(pixels)
    // The macOS grid: an 824 body in a 1024 canvas.
    let unit = CGFloat(pixels) / 1024
    let body = plate ? CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        : CGRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels))
    let strands = Mark.strands(for: points)
    let fields = strands.map { Field($0, pixels, body) }
    let fine = points >= 48
    var flat = [Float](repeating: 0, count: pixels * pixels * 4)
    for at in 0..<pixels * pixels {
        var color = RGB.zero, alpha: Float = 0
        let near = fields.indices.filter { fields[$0].distance[at] < 1.7 }.sorted { fields[$0].depth[at] < fields[$1].depth[at] }
        for (rank, strand) in near.enumerated() {
            var (c, a) = glass(fields[strand], at, strand, look, fine)
            guard a > 0 else { continue }
            // What lies over it keeps some light away.
            if fine {
                for over in near[(rank + 1)...] {
                    let q = fields[over].distance[at]
                    if q > 1 { c *= 1 - 0.30 * (1 - step(1, 1.55, q)) }
                }
            }
            color = c * a + color * (1 - a)
            alpha = a + alpha * (1 - a)
        }
        flat[at * 4] = color.x; flat[at * 4 + 1] = color.y; flat[at * 4 + 2] = color.z; flat[at * 4 + 3] = alpha
    }
    return compose(flat, pixels, body, look, plate, fine)
}

func compose(_ mark: [Float], _ n: Int, _ body: CGRect, _ look: Look, _ plate: Bool, _ fine: Bool) -> CGImage {
    let glow = plate && fine && look != .tinted ? blurred(mark, n, Float(n) * 0.026) : []
    let wide = plate && fine && look != .tinted ? blurred(mark, n, Float(n) * 0.07) : []
    var out = [UInt8](repeating: 0, count: n * n * 4)
    let radius = Float(body.width) * 0.2257
    let half = Float(body.width) / 2, cx = Float(body.midX), cy = Float(body.midY)
    for y in 0..<n {
        for x in 0..<n {
            let at = y * n + x, px = Float(x) + 0.5, py = Float(y) + 0.5
            var color = RGB.zero, alpha: Float = 0
            if plate {
                // A rounded square as a distance, so its edge is smooth.
                let dx = max(abs(px - cx) - (half - radius), 0), dy = max(abs(py - cy) - (half - radius), 0)
                alpha = clamp(radius - (dx * dx + dy * dy).squareRoot() + 0.5)
                let far = ((px - cx + half * 0.28) * (px - cx + half * 0.28) + (py - cy - half * 0.60) * (py - cy - half * 0.60)).squareRoot() / (half * 1.75)
                switch look {
                case .dark: color = far < 0.55 ? mix(rgb(0x10524E), rgb(0x0A2F33), far / 0.55) : mix(rgb(0x0A2F33), rgb(0x040F16), clamp((far - 0.55) / 0.6))
                case .light: color = mix(rgb(0xF7FDFB), rgb(0xC3E3DD), clamp(far))
                case .tinted: color = mix(rgb(0x3A3A3C), rgb(0x1A1A1C), clamp(far))
                }
                // A fine light edge at the top.
                let rimAt = radius - (dx * dx + dy * dy).squareRoot()
                color += RGB(repeating: 0.10) * step(3, 0, rimAt * 1024 / Float(n) / 1.6) * clamp((py - cy) / half)
            }
            if !glow.isEmpty {
                let k: Float = look == .light ? 0.22 : 0.50
                let g = RGB(glow[at * 4], glow[at * 4 + 1], glow[at * 4 + 2]), w = RGB(wide[at * 4], wide[at * 4 + 1], wide[at * 4 + 2])
                if look == .light { color = mix(color, color * RGB(0.72, 0.90, 0.87), clamp(glow[at * 4 + 3] * 0.6)) } else { color += g * k + w * 0.26 }
            }
            let a = mark[at * 4 + 3]
            color = RGB(mark[at * 4], mark[at * 4 + 1], mark[at * 4 + 2]) + color * (1 - a)
            alpha = plate ? alpha : a
            // Grain, the same one every time, so nothing bands.
            var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            let grain = (Float((h ^ (h >> 16)) & 255) / 255 - 0.5) * (fine ? 2.2 : 0) / 255
            let cover = plate ? alpha : 1
            for channel in 0..<3 {
                out[((n - 1 - y) * n + x) * 4 + channel] = UInt8(clamp((color[channel] + grain * (plate ? 1 : a)) * cover) * 255 + 0.5)
            }
            out[((n - 1 - y) * n + x) * 4 + 3] = UInt8(clamp(alpha) * 255 + 0.5)
        }
    }
    let context = CGContext(
        data: &out, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return context.makeImage()!
}

/// Three box blurs, which are as good as a Gaussian one.
func blurred(_ source: [Float], _ n: Int, _ sigma: Float) -> [Float] {
    let r = max(1, Int(sigma * 0.95))
    var a = source, b = source
    for _ in 0..<3 {
        for (stride, line) in [(4, n * 4), (n * 4, 4)] {
            for row in 0..<n {
                for channel in 0..<4 {
                    let start = row * line + channel
                    var sum: Float = 0
                    for k in -r...r where k >= 0 { sum += a[start + min(k, n - 1) * stride] }
                    for k in 0..<n {
                        b[start + k * stride] = sum / Float(2 * r + 1)
                        if k + r + 1 < n { sum += a[start + (k + r + 1) * stride] }
                        if k - r >= 0 { sum -= a[start + (k - r) * stride] }
                    }
                }
            }
            swap(&a, &b)
        }
    }
    return a
}

/// A glyph in one color, for the menu bar.
func glyph(_ pixels: Int, _ points: CGFloat, _ ink: CGColor) -> CGImage {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.addPath(Mark.glyph(in: CGRect(x: 0, y: 0, width: pixels, height: pixels), size: points))
    context.setFillColor(ink)
    context.fillPath(using: .winding)
    return context.makeImage()!
}

func write(_ image: CGImage, _ file: URL) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: file)
}

func sheet(_ out: URL, _ old: String) throws {
    let page = CGContext(
        data: nil, width: 2000, height: 1500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func solid(_ c: UInt32) -> CGColor {
        let red = CGFloat(c >> 16 & 255) / 255, green = CGFloat(c >> 8 & 255) / 255, blue = CGFloat(c & 255) / 255
        return CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
    func fill(_ r: CGRect, _ c: UInt32) {
        page.setFillColor(solid(c))
        page.fill(r)
    }
    fill(CGRect(x: 0, y: 0, width: 2000, height: 1500), 0x0E1013)
    page.interpolationQuality = .high
    let new = icon(1024, .dark)
    try write(new, out.appendingPathComponent("o2-dark-1024.png"))
    if let image = NSImage(contentsOfFile: old)?.cgImage(forProposedRect: nil, context: nil, hints: nil) { page.draw(image, in: CGRect(x: 20, y: 960, width: 520, height: 520)) }
    page.draw(new, in: CGRect(x: 560, y: 960, width: 520, height: 520))
    for (i, look) in [Look.light, .tinted].enumerated() { let im = icon(1024, look); try write(im, out.appendingPathComponent("o2-\(look.rawValue)-1024.png")); page.draw(im, in: CGRect(x: 1100 + i * 440, y: 1040, width: 420, height: 420)) }
    let huge = icon(2048, .dark, size: 1024)
    let corners: [CGPoint] = [CGPoint(x: 820, y: 330), CGPoint(x: 340, y: 760), CGPoint(x: 820, y: 1120), CGPoint(x: 1400, y: 800)]
    for (index, corner) in corners.enumerated() {
        let crop = huge.cropping(to: CGRect(origin: corner, size: CGSize(width: 420, height: 420)))!
        page.draw(crop, in: CGRect(x: 20 + index * 400, y: 560, width: 380, height: 380))
    }
    for (row, (look, ground)) in [(Look.dark, UInt32(0x1B1D22)), (.light, 0xECEDEF)].enumerated() {
        let y = 400 - row * 150
        fill(CGRect(x: 20, y: y - 10, width: 1160, height: 150), ground)
        var x = 40
        for s in [128, 64, 32, 16] { page.draw(icon(s * 2, look, size: CGFloat(s)), in: CGRect(x: x, y: y, width: s, height: s)); x += s + 26 }
        for app in ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Xcode.app"] {
            for s in [64, 32, 16] { var r = CGRect(x: 0, y: 0, width: s, height: s); if let im = NSWorkspace.shared.icon(forFile: app).cgImage(forProposedRect: &r, context: nil, hints: nil) { page.draw(im, in: CGRect(x: x, y: y, width: s, height: s)) }; x += s + 14 }
            x += 20
        }
    }
    for (i, (ground, ink)) in [(UInt32(0xF2F2F4), CGColor(gray: 0, alpha: 1)), (0x202226, CGColor(gray: 1, alpha: 1))].enumerated() {
        fill(CGRect(x: 1200 + i * 390, y: 390, width: 370, height: 140), ground)
        for (k, s) in [16, 18].enumerated() { page.draw(glyph(s * 2, CGFloat(s), ink), in: CGRect(x: 1220 + i * 390 + k * 34, y: 450, width: s, height: s)) }
        page.draw(glyph(220, 18, ink), in: CGRect(x: 1310 + i * 390, y: 405, width: 110, height: 110))
        page.draw(glyph(220, 256, ink), in: CGRect(x: 1440 + i * 390, y: 405, width: 110, height: 110))
    }
    for (w, (a, b)) in [(UInt32(0xF4F1EA), UInt32(0xCFD8E6)), (0x2B1B4B, 0x0B2A3F), (0xFF9A6B, 0x6B3FA0)].enumerated() {
        let r = CGRect(x: 20 + w * 390, y: 20, width: 370, height: 200)
        let g = CGGradient(colorsSpace: nil, colors: [solid(a), solid(b)] as CFArray, locations: [0, 1])!
        page.saveGState(); page.clip(to: r); page.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: []); page.restoreGState()
        page.draw(new, in: CGRect(x: r.midX - 80, y: 40, width: 160, height: 160))
    }
    try write(page.makeImage()!, out.appendingPathComponent("o2-sheet.png"))
}

let arguments = CommandLine.arguments
if arguments.count > 2, arguments[1] == "--sheet" {
    let out = URL(fileURLWithPath: arguments[2])
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try sheet(out, arguments.count > 3 ? arguments[3] : "")
} else {
    let out = URL(fileURLWithPath: arguments[1])
    let set = out.appendingPathComponent("icon.iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try write(icon(points * scale, .dark, size: CGFloat(points)), set.appendingPathComponent(name))
        }
    }
    for look in Look.allCases { try write(icon(1024, look), out.appendingPathComponent("icon-\(look.rawValue).png")) }
}
