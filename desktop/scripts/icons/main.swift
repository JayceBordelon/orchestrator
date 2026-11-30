// Draws the icons from Mark.swift. `icons <directory>` writes icon.iconset,
// the light, dark, tinted and template versions, and the SVG.
import AppKit

enum Look: String, CaseIterable { case light, dark, tinted }

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: stops.map { color($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}

func icon(_ pixels: Int, _ look: Look) -> Data {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.interpolationQuality = .high
    // The macOS grid: an 824 body in a 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    // Small sizes need a heavier mark and no fine light.
    let small = pixels <= 32
    let mark = Mark.outline(
        in: CGRect(x: 72, y: 72, width: 880, height: 880), weight: small ? 132 : Mark.stroke)

    if !small {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0, 0.35))
        context.addPath(shape)
        context.setFillColor(color(0x10131C))
        context.fillPath()
        context.restoreGState()
    }
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let background: CGGradient
    switch look {
    case .dark: background = gradient([(0x232B45, 1, 0), (0x141827, 1, 0.55), (0x0D1019, 1, 1)])
    case .light: background = gradient([(0xF3F6FF, 1, 0), (0xDCE4FA, 1, 0.55), (0xC3D2F2, 1, 1)])
    case .tinted: background = gradient([(0x3A3A3E, 1, 0), (0x232326, 1, 1)])
    }
    context.drawLinearGradient(
        background, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 720, y: 100),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if look != .tinted {
        // Two pools of light from the palette, where the branch begins and ends.
        let strength: CGFloat = look == .dark ? 0.75 : 0.6
        for (hex, x, y, radius) in [
            (0x3DD6C0, 360, 300, 430), (0x6C7BFF, 720, 660, 460),
        ] as [(UInt32, CGFloat, CGFloat, CGFloat)] {
            context.drawRadialGradient(
                gradient([(hex, strength, 0), (hex, 0, 1)]), startCenter: CGPoint(x: x, y: y),
                startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: radius, options: [])
        }
    }
    context.restoreGState()

    if !small {
        // The mark is a solid glass form: shadow, body, inner light, edge.
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x050811, look == .light ? 0.28 : 0.55))
        context.addPath(mark)
        context.setFillColor(color(0xFFFFFF, 0.9))
        context.fillPath()
        context.restoreGState()
    }
    context.saveGState()
    context.addPath(mark)
    context.clip()
    let glass: CGGradient
    switch look {
    case .dark: glass = gradient([(0xFFFFFF, 1, 0), (0xD9E6FF, 1, 0.5), (0x8FE9DC, 1, 1)])
    case .light: glass = gradient([(0x5A6BFF, 1, 0), (0x3B7BEA, 1, 0.5), (0x16B5A2, 1, 1)])
    case .tinted: glass = gradient([(0xFFFFFF, 1, 0), (0xD0D0D4, 1, 1)])
    }
    context.drawLinearGradient(
        glass, start: CGPoint(x: 620, y: 830), end: CGPoint(x: 380, y: 200),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if !small {
        // Inner light along the upper left edge, only inside the form.
        context.setBlendMode(.screen)
        context.setShadow(offset: CGSize(width: 10, height: -14), blur: 16, color: color(0xFFFFFF, 0.9))
        let ring = CGMutablePath()
        ring.addRect(CGRect(x: -200, y: -200, width: 1424, height: 1424))
        ring.addPath(mark)
        context.addPath(ring)
        context.setFillColor(color(0xFFFFFF))
        context.fillPath(using: .evenOdd)
    }
    context.restoreGState()

    if !small {
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.addPath(shape)
        context.setLineWidth(7)
        context.replacePathWithStrokedPath()
        context.clip()
        context.drawLinearGradient(
            gradient([(0xFFFFFF, 0.75, 0), (0xFFFFFF, 0.12, 0.5), (0xFFFFFF, 0.3, 1)]),
            start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        context.restoreGState()
    }
    return NSBitmapImageRep(cgImage: context.makeImage()!)
        .representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let manager = FileManager.default
let iconset = out.appendingPathComponent("icon.iconset")
try manager.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try icon(size, .dark).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try icon(size * 2, .dark).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
for look in Look.allCases {
    for size in [16, 32, 64, 128, 256, 512, 1024] {
        try icon(size, look).write(to: out.appendingPathComponent("\(look.rawValue)-\(size).png"))
    }
}
try Mark.svg().write(to: out.appendingPathComponent("build-mark.svg"), atomically: true, encoding: .utf8)
