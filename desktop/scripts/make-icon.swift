// Draws the app icon: one thick trunk, master, with three wires to its agents.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data? {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let unit = CGFloat(pixels) / 1024
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x * unit, y: y * unit, width: w * unit, height: h * unit)
    }
    func color(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    let body = NSBezierPath(
        roundedRect: rect(100, 100, 824, 824), xRadius: 185 * unit, yRadius: 185 * unit)
    NSGradient(starting: color(0x2A2E36), ending: color(0x16181C))?.draw(in: body, angle: -90)
    color(0xE9EAEC).setFill()
    NSBezierPath(
        roundedRect: rect(268, 272, 72, 480), xRadius: 36 * unit, yRadius: 36 * unit).fill()
    for (y, hex) in [(680, 0xFF7366), (512, 0x74B4F5), (344, 0x74C98C)] as [(CGFloat, UInt32)] {
        color(0x5C6068).setFill()
        rect(340, y - 10, 268, 20).fill()
        color(hex).setFill()
        NSBezierPath(
            roundedRect: rect(600, y - 52, 172, 104), xRadius: 30 * unit, yRadius: 30 * unit).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        try draw(size * scale)?.write(to: out.appendingPathComponent(name))
    }
}
