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
// One trunk and three roots, with the calm split at 32 and up.
let roots32 = stroke("M512 520 C512 700 420 800 250 800", 74) + stroke("M512 520 V850", 74)
    + stroke("M512 520 C512 700 604 800 774 800", 74)
let beads32 = "<circle cx=\"236\" cy=\"800\" r=\"74\"/><circle cx=\"512\" cy=\"852\" r=\"74\"/><circle cx=\"788\" cy=\"800\" r=\"74\"/>"
let roots16 = stroke("M512 500 C512 690 400 800 220 810", 124) + stroke("M512 500 V880", 124)
    + stroke("M512 500 C512 690 624 800 804 810", 124)
let t1b = stroke("M512 150 C512 230 400 260 400 350 C400 440 512 450 512 540", 84)
    + stroke("M512 150 C512 230 624 260 624 350 C624 440 512 450 512 540", 84)
let t2b = stroke("M456 150 C456 270 568 270 568 390 C568 470 512 480 512 540", 74)
    + stroke("M568 150 C568 270 456 270 456 390 C456 470 512 480 512 540", 74)
let t3b = stroke("M512 170 V560", 130)
let t16 = stroke("M512 150 V560", 150)
let forms: [(String, String, String)] = [
    ("t1-split", t1b + roots32 + beads32, t16 + roots16),
    ("t2-twist", t2b + roots32 + beads32, t16 + roots16),
    ("t3-plain", t3b + roots32 + beads32, t16 + roots16),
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
