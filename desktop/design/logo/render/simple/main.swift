// simple <renders dir> <out dir>: the small forms as SVG and a sheet of all.
import AppKit

let renders = CommandLine.arguments[1], out = CommandLine.arguments[2]
typealias Form = (name: String, svg: String)
func stroke(_ d: String, _ w: Int) -> String {
    "<path d=\"\(d)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"\(w)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
}
func svg(_ body: String) -> String {
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" color=\"COLOR\" fill=\"currentColor\">\(body)</svg>\n"
}
// A: trunk, two ribbons in the bowl, one tip. At 16 the inner one goes.
let a32 = stroke("M316 190 V600 A212 212 0 0 0 528 812 A212 212 0 0 0 740 600 A212 212 0 0 0 560 391", 92)
    + stroke("M316 600 C316 640 420 690 528 690 C600 690 628 640 628 596", 52)
let a16 = stroke("M316 190 V600 A212 212 0 1 0 560 391", 128)
// B: a trunk that opens into two ribbons and closes again in a tip.
let b32 = stroke("M512 850 V690 C512 600 320 560 320 420 C320 300 512 280 512 170", 84)
    + stroke("M512 690 C512 600 704 560 704 420 C704 300 512 280 512 170", 84)
let b16 = stroke("M512 860 V690 C512 590 300 560 300 420 C300 290 512 280 512 170", 120)
    + stroke("M512 690 C512 590 724 560 724 420 C724 290 512 280 512 170", 120)
// C: a block with the b left out of it.
func block(_ w: Int) -> String {
    "<mask id=\"m\"><rect width=\"1024\" height=\"1024\" fill=\"#fff\"/><path d=\"M376 270 V580 A146 146 0 1 0 538 435\" fill=\"none\" stroke=\"#000\" stroke-width=\"\(w)\" stroke-linecap=\"round\"/></mask><rect x=\"120\" y=\"120\" width=\"784\" height=\"784\" rx=\"200\" mask=\"url(#m)\"/>"
}
let forms: [(String, String, String)] = [
    ("a-ribbon", a32, a16), ("b-trunk", b32, b16), ("c-block", block(84), block(112)),
]
func image(_ body: String, _ color: String) -> NSImage {
    NSImage(data: Data(svg(body).replacingOccurrences(of: "COLOR", with: color).utf8))!
}
for (name, big, small) in forms {
    for (suffix, body) in [("32", big), ("16", small)] {
        try svg(body).replacingOccurrences(of: "COLOR", with: "#000").write(
            toFile: "\(out)/\(name)-\(suffix).svg", atomically: true, encoding: .utf8)
    }
}
let sheet = NSImage(size: NSSize(width: 1800, height: 1020))
sheet.lockFocus()
NSColor(srgbRed: 0.06, green: 0.065, blue: 0.09, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: 1800, height: 1020).fill()
for (index, (name, big, small)) in forms.enumerated() {
    let x = CGFloat(index) * 600
    let tile = NSRect(x: x + 40, y: 460, width: 520, height: 520)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: tile, xRadius: 118, yRadius: 118).addClip()
    NSImage(contentsOfFile: "\(renders)/\(name).png")!.draw(in: tile)
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 1, alpha: 0.22).setStroke()
    let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 1, dy: 1), xRadius: 117, yRadius: 117)
    edge.lineWidth = 2
    edge.stroke()
    var at = x + 40
    for size in [128, 64] as [CGFloat] {
        NSGraphicsContext.saveGraphicsState()
        let r = NSRect(x: at, y: 290, width: size, height: size)
        NSBezierPath(roundedRect: r, xRadius: size * 0.226, yRadius: size * 0.226).addClip()
        NSImage(contentsOfFile: "\(renders)/\(name).png")!.draw(in: r)
        NSGraphicsContext.restoreGraphicsState()
        at += size + 24
    }
    for (size, body) in [(32, big), (16, small)] as [(CGFloat, String)] {
        let r = NSRect(x: at, y: 290, width: size, height: size)
        NSGradient(
            starting: NSColor(srgbRed: 0.16, green: 0.17, blue: 0.36, alpha: 1),
            ending: NSColor(srgbRed: 0.05, green: 0.16, blue: 0.2, alpha: 1))!
            .draw(in: NSBezierPath(roundedRect: r, xRadius: size * 0.226, yRadius: size * 0.226), angle: -60)
        image(body, "#E8F4FF").draw(in: r.insetBy(dx: size * 0.06, dy: size * 0.06))
        at += size + 24
    }
    // Menu bar glyphs on light and dark, at 16 and enlarged.
    for (row, (back, front)) in [("#F2F2F4", "#000000"), ("#202226", "#FFFFFF")].enumerated() {
        let bar = NSRect(x: x + 40, y: CGFloat(60 + (1 - row) * 100), width: 520, height: 84)
        (row == 0 ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.13, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 14, yRadius: 14).fill()
        _ = back
        image(small, front).draw(in: NSRect(x: bar.minX + 24, y: bar.midY - 8, width: 16, height: 16))
        image(small, front).draw(in: NSRect(x: bar.minX + 70, y: bar.midY - 9, width: 18, height: 18))
        image(small, front).draw(in: NSRect(x: bar.minX + 130, y: bar.midY - 32, width: 64, height: 64))
        image(big, front).draw(in: NSRect(x: bar.minX + 220, y: bar.midY - 32, width: 64, height: 64))
    }
}
sheet.unlockFocus()
try NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "\(out)/logo-directions.png"))
