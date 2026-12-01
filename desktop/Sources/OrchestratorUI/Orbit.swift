import AppKit

/// A closed band around a card. The way along it is in the corners, the light
/// on it is made by the GPU.
struct OrbitVertex: Equatable {
    var position: SIMD2<Float>
    /// Out from the edge, in points, and along it.
    var across: Float
    var along: Float
}

struct OrbitLight {
    var area: SIMD4<Float>
    var tail: SIMD4<Float>
    var body: SIMD4<Float>
    var head: SIMD4<Float>
    /// Head, length of the tail, length of the way, strength. A negative tail
    /// is a steady rim.
    var numbers: SIMD4<Float>
}

enum OrbitRing {
    static func length(_ r: CGRect, _ radius: CGFloat) -> Double {
        let radius = min(radius, min(r.width, r.height) / 2)
        return Double(2 * (r.width + r.height) - 8 * radius + 2 * .pi * radius)
    }

    /// From the middle of the lower edge up one side to the middle of the top.
    static func rise(_ r: CGRect, _ radius: CGFloat, left: Bool) -> [CGPoint] {
        let side: CGFloat = left ? -1 : 1
        let edge = r.midX + side * r.width / 2
        var line = [CGPoint(x: r.midX, y: r.maxY), CGPoint(x: edge - side * radius, y: r.maxY)]
        for step in 1...8 {
            let a = CGFloat(step) / 8 * .pi / 2
            line.append(CGPoint(x: edge - side * radius + side * radius * sin(a), y: r.maxY - radius + radius * cos(a)))
        }
        for step in 0...8 {
            let a = CGFloat(step) / 8 * .pi / 2
            line.append(CGPoint(x: edge - side * radius + side * radius * cos(a), y: r.minY + radius - radius * sin(a)))
        }
        return line + [CGPoint(x: r.midX, y: r.minY)]
    }

    /// Clockwise from the top left, y down.
    static func band(_ r: CGRect, _ radius: CGFloat, reach: Float) -> [OrbitVertex] {
        let radius = min(radius, min(r.width, r.height) / 2)
        guard radius > 0, r.width > 2 * radius - 0.1, r.height > 2 * radius - 0.1 else { return [] }
        var line: [(point: CGPoint, out: CGVector, along: CGFloat)] = []
        var along: CGFloat = 0
        func corner(_ center: CGPoint, _ from: CGFloat) {
            for step in 0...10 {
                let a = from + .pi / 2 * CGFloat(step) / 10
                let out = CGVector(dx: cos(a), dy: sin(a))
                line.append((
                    CGPoint(x: center.x + radius * out.dx, y: center.y + radius * out.dy), out,
                    along + radius * .pi / 2 * CGFloat(step) / 10))
            }
            along += radius * .pi / 2
        }
        let w = r.width - 2 * radius, h = r.height - 2 * radius
        line.append((CGPoint(x: r.minX + radius, y: r.minY), CGVector(dx: 0, dy: -1), 0))
        along += w
        corner(CGPoint(x: r.maxX - radius, y: r.minY + radius), -.pi / 2)
        along += h
        corner(CGPoint(x: r.maxX - radius, y: r.maxY - radius), 0)
        along += w
        corner(CGPoint(x: r.minX + radius, y: r.maxY - radius), .pi / 2)
        along += h
        corner(CGPoint(x: r.minX + radius, y: r.minY + radius), .pi)
        // Inside, the band may not pass the middle of a corner.
        let inner = min(CGFloat(reach), radius * 0.95)
        return line.flatMap { item -> [OrbitVertex] in
            [(CGFloat(reach), reach), (-inner, Float(-inner))].map { distance, across in
                OrbitVertex(
                    position: SIMD2(
                        Float(item.point.x + item.out.dx * distance), Float(item.point.y + item.out.dy * distance)),
                    across: across, along: Float(item.along))
            }
        }
    }
}
