import CoreGraphics
import Foundation

/// The logo: a braided O. One stroke runs round from a thin tail to a full head,
/// parts into strands along its lower side and comes together again. One, many,
/// one. The only source of its form, for the app, the icons and the menu bar.
public enum Mark {
    /// Along the stroke, 0 at the tail and 1 at the head.
    public struct Sample: Sendable {
        public var at: CGPoint
        public var width: CGFloat
        public var along: CGFloat
        /// Which strand lies over which, larger is nearer.
        public var depth: CGFloat
    }

    /// A strand: how far it swings inward (negative) or out, its width where the
    /// strands are apart, where its swing has its middle, and its depth at
    /// the parting and at the joining.
    struct Strand {
        var swing: CGFloat, width: CGFloat, skew: CGFloat, parting: CGFloat, joining: CGFloat
    }

    static let five: [Strand] = [
        Strand(swing: -0.60, width: 0.078, skew: 0.10, parting: 0.1, joining: 0.9),
        Strand(swing: -0.40, width: 0.128, skew: -0.05, parting: 0.8, joining: 0.3),
        Strand(swing: -0.20, width: 0.104, skew: 0.07, parting: 0.4, joining: 0.7),
        Strand(swing: 0.00, width: 0.172, skew: 0.00, parting: 1.0, joining: 1.0),
        Strand(swing: 0.145, width: 0.088, skew: 0.05, parting: 0.2, joining: 0.1),
    ]
    static let three = [five[0], five[1], five[3]]
    static let two = [five[0], five[3]]

    private static let turn: CGFloat = 0.30
    private static let tilt: CGFloat = 0.97
    private static let lean: CGFloat = -0.10
    private static let gap: CGFloat = 0.03
    private static let part: CGFloat = 0.10
    private static let join: CGFloat = 0.885

    /// Rises from 0 to 1 with no edge in its curve.
    static func smooth(_ t: CGFloat) -> CGFloat {
        let t = min(1, max(0, t))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// The middle of the stroke, moved out by `out`, around 0 with radius 1 and
    /// y up.
    static func point(_ along: CGFloat, out: CGFloat) -> CGPoint {
        let angle = turn - .pi / 2 + (gap + along * (1 - 2 * gap)) * 2 * .pi
        let radius = 1 + 0.035 * sin(angle * 2 + 0.7) + out
        let x = cos(angle) * radius, y = sin(angle) * radius * tilt
        return CGPoint(x: x * cos(lean) - y * sin(lean), y: -(x * sin(lean) + y * cos(lean)))
    }

    /// The width of the whole stroke, from a point at the tail to a full head.
    static func width(_ along: CGFloat) -> CGFloat {
        let body = 0.05 + 0.175 * pow(smooth(along * 0.94 + 0.03), 1.05)
        return body * smooth((along + 0.004) / 0.10)
    }

    /// How far the strands are apart, 0 outside the parted side.
    static func apart(_ along: CGFloat, skew: CGFloat) -> CGFloat {
        let u = min(1, max(0, (along - part) / (join - part)))
        // A shift that keeps its order, so the curve has no ridge.
        let shifted = u + skew * sin(2 * .pi * u) / (2 * .pi) * 2
        // The third power, so its curvature starts and ends at nothing.
        return pow(max(0, sin(.pi * shifted)), 3)
    }

    static func samples(_ strand: Strand, boldness: CGFloat, steps: Int = 900) -> [Sample] {
        (0...steps).map { step in
            let along = CGFloat(step) / CGFloat(steps)
            let swung = apart(along, skew: strand.skew)
            let alone = strand.width * boldness
            // Small forms keep a tail one can see.
            let whole = width(along) * (1 + (boldness - 1) * 0.45) + (boldness - 1) * 0.045 * smooth((along + 0.02) / 0.12)
            let share = smooth(min(1, swung * 1.35))
            let second = smooth((along - part) / (join - part))
            return Sample(
                at: point(along, out: strand.swing * 0.9 * swung),
                width: whole + (alone - whole) * share, along: along,
                depth: strand.parting + (strand.joining - strand.parting) * second)
        }
    }

    /// The strands for a size in points. The smaller, the fewer and thicker.
    public static func strands(for size: CGFloat) -> [[Sample]] {
        switch size {
        case 100...: five.map { samples($0, boldness: 1) }
        case 48..<100: five.map { samples($0, boldness: 1.15) }
        case 24..<48: three.map { samples($0, boldness: 1.55) }
        default: two.map { samples($0, boldness: 2.1) }
        }
    }

    /// The share of a square the ring takes.
    public static let share: CGFloat = 0.78
    /// Where the middle of the form is, so it sits in the middle by eye.
    private static let middle = CGPoint(x: 0.012, y: -0.006)

    /// From the mark's own place into `rect`, y up.
    public static func place(_ at: CGPoint, in rect: CGRect, share: CGFloat = Mark.share) -> CGPoint {
        let scale = min(rect.width, rect.height) * share / 2.27
        return CGPoint(x: rect.midX + (at.x - middle.x) * scale, y: rect.midY + (at.y - middle.y) * scale)
    }

    /// A strand as one closed form.
    static func outline(_ samples: [Sample], in rect: CGRect, share: CGFloat) -> CGPath {
        let scale = min(rect.width, rect.height) * share / 2.27
        var left: [CGPoint] = [], right: [CGPoint] = []
        for index in samples.indices {
            let a = samples[max(index - 1, 0)].at, b = samples[min(index + 1, samples.count - 1)].at
            let run = max(hypot(b.x - a.x, b.y - a.y), 0.00001)
            let normal = CGVector(dx: -(b.y - a.y) / run, dy: (b.x - a.x) / run)
            let half = samples[index].width * scale / 2
            let p = place(samples[index].at, in: rect, share: share)
            left.append(CGPoint(x: p.x + normal.dx * half, y: p.y + normal.dy * half))
            right.append(CGPoint(x: p.x - normal.dx * half, y: p.y - normal.dy * half))
        }
        let path = CGMutablePath()
        path.addLines(between: left)
        // The head is round and one form with the stroke.
        if let head = samples.last, let l = left.last {
            let p = place(head.at, in: rect, share: share)
            let start = atan2(l.y - p.y, l.x - p.x)
            path.addArc(
                center: p, radius: head.width * scale / 2, startAngle: start, endAngle: start - .pi, clockwise: true)
        }
        path.addLines(between: right.reversed())
        path.closeSubpath()
        return path
    }

    /// The mark with every strand, for a place where it may be fine.
    public static func fine(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        for strand in three { path.addPath(outline(samples(strand, boldness: 1), in: rect, share: fineShare)) }
        return path
    }

    static let fineShare: CGFloat = 0.92
    /// Where the head is.
    static func head(in rect: CGRect) -> CGPoint { place(point(1, out: 0), in: rect, share: fineShare) }

    /// The mark as flat forms, for glyphs.
    public static func glyph(in rect: CGRect, size: CGFloat) -> CGPath {
        // A bolder form reaches further out.
        let share: CGFloat = size < 24 ? 0.90 : size < 48 ? 0.93 : 0.96
        let path = CGMutablePath()
        for strand in strands(for: size) { path.addPath(outline(strand, in: rect, share: share)) }
        return path
    }
}
