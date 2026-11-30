import CoreGraphics
import Foundation

/// The logo: a trunk whose branch leaves at its foot, curls up and ends in a
/// free tip. It reads as a lowercase b. The only source of its geometry, for
/// the app, the icons and the SVG files.
public enum Mark {
    /// In a 1024 square with y up.
    public static let stroke: CGFloat = 112
    static let center = CGPoint(x: 530, y: 404)
    static let radius: CGFloat = 186
    static let top: CGFloat = 800
    /// Where the tip ends, counterclockwise from the right.
    static let tipAngle: CGFloat = 98 * .pi / 180

    /// The line down the middle of the mark.
    public static func spine() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x - radius, y: top))
        path.addLine(to: CGPoint(x: center.x - radius, y: center.y))
        path.addArc(
            center: center, radius: radius, startAngle: .pi, endAngle: tipAngle + 2 * .pi,
            clockwise: false)
        return path
    }

    /// The mark as one closed form, scaled into `rect`, y up.
    public static func outline(in rect: CGRect, weight: CGFloat = stroke) -> CGPath {
        let solid = spine().copy(
            strokingWithWidth: weight, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let scale = min(rect.width, rect.height) / 1024
        var transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale, tx: rect.midX - 512 * scale, ty: rect.midY - 512 * scale)
        return solid.copy(using: &transform) ?? solid
    }

    /// The mark filling the height of `rect`, for small glyphs.
    public static func glyph(in rect: CGRect, weight: CGFloat) -> CGPath {
        let solid = spine().copy(
            strokingWithWidth: weight, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let box = solid.boundingBoxOfPath
        let scale = min(rect.width / box.width, rect.height / box.height)
        var transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale, tx: rect.midX - box.midX * scale,
            ty: rect.midY - box.midY * scale)
        return solid.copy(using: &transform) ?? solid
    }

    public static func svg() -> String {
        let end = CGPoint(
            x: center.x + radius * cos(tipAngle), y: 1024 - (center.y + radius * sin(tipAngle)))
        func number(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        let left = center.x - radius
        return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
              <path d="M\(number(left)) \(number(1024 - top)) V\(number(1024 - center.y)) A\(number(radius)) \(number(radius)) 0 1 0 \(number(end.x)) \(number(end.y))"
                fill="none" stroke="currentColor" stroke-width="\(number(stroke))" stroke-linecap="round" stroke-linejoin="round"/>
            </svg>

            """
    }
}
