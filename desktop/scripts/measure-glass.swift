// measure-glass <shots dir> [light]: checks a compositor capture. Rows of text have to
// keep their contrast, and the empty parts their color.
import AppKit

let directory = CommandLine.arguments[1]
let bitmap = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: directory + "/window-1.png")))!
let lines = try String(contentsOfFile: directory + "/window-1.rows", encoding: .utf8).split(separator: "\n")
let size = lines[0].split(separator: " ").compactMap { Double($0) }
let scale = Double(bitmap.pixelsWide) / size[0]
func color(_ x: Double, _ y: Double) -> (Double, Double, Double)? {
    let px = Int(x * scale), py = Int(y * scale)
    guard px >= 0, py >= 0, px < bitmap.pixelsWide, py < bitmap.pixelsHigh,
        let c = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB)
    else { return nil }
    return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
}
func luminance(_ c: (Double, Double, Double)) -> Double {
    func part(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * part(c.0) + 0.7152 * part(c.1) + 0.0722 * part(c.2)
}
var localRow = ""
var local = 0.0, worst = 99.0, under = 0, rows = 0, worstRow = ""
var panes: [String: Double] = [:]
for line in lines.dropFirst() {
    let f = line.split(separator: " ")
    guard f.count == 6, let x = Double(f[2]), let y = Double(f[3]), let w = Double(f[4]), let h = Double(f[5]) else { continue }
    if f[0] == "row" || f[0] == "panel" {
        // The empty foot of a card or pane, away from text and edge.
        let at = f[0] == "row" ? (x + w * 0.62, y + h - 5) : (x + w * 0.5, y + h - 40)
        if let c = color(at.0, at.1) {
            let ns = NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
            if CommandLine.arguments.count > 3 { } else { print(String(format: "EMPTY %@ %@ hue %.0f saturation %.2f brightness %.2f", String(f[0]), String(f[1]), ns.hueComponent * 360, ns.saturationComponent, ns.brightnessComponent)) }
        }
        continue
    }
    // One row of a terminal: its ink against the ground around it.
    var values: [Double] = []
    for px in stride(from: x, to: x + w, by: 1 / scale) {
        for py in stride(from: y + 1, to: y + h - 1, by: 1 / scale) { if let c = color(px, py) { values.append(luminance(c)) } }
    }
    guard values.count > 200 else { continue }
    values.sort()
    let median = values[values.count / 2], low = values[values.count / 100], high = values[values.count * 99 / 100]
    // Letters are light in the dark look and dark in the light one.
    let ink = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "light" ? low : high
    // The part of the ground that is closest to the ink is the worst of it.
    let ground = ink > median ? values[values.count * 70 / 100] : values[values.count * 30 / 100]
    let ratio = (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
    rows += 1
    // The ground under the text against the empty part right of it.
    if x + w + 26 < size[0] * 0.6, let beside = color(x + w + 26, y + h / 2) {
        let step = abs(luminance(beside) - median)
        if step > local { local = step; localRow = "\(f[1]) ground \(median) beside \(luminance(beside))" }
    }
    if ratio < 4.5 { under += 1 }
    if ratio < worst { worst = ratio; worstRow = "\(f[0]) row \(f[1])" }
}
print(String(format: "ROWS %d, under 4.5: %d, worst %.2f at %@, local %.3f at row %@", rows, under, worst, worstRow, local, localRow))
