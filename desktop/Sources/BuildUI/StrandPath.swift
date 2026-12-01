import CoreGraphics

/// Where strands run: up from the orchestrator to the cards, and over the row
/// from card to card. Both are gaps, so a strand is never over a text.
struct StrandSpace: Equatable {
    var orchestrator: CGRect = .zero
    /// The part of the row one can see.
    var row: CGRect = .zero
    /// The room over the row.
    var over: CGFloat = 34
    /// The part of the row where no count stands.
    var clear: CGRect?
    /// Where the person writes.
    var field: CGRect = .zero

    /// Where a card is joined, kept to the part of the row one can see.
    private func across(_ card: CGRect) -> CGFloat { min(max(card.midX, row.minX), row.maxX) }

    func foot(_ card: CGRect) -> CGPoint { CGPoint(x: across(card), y: card.maxY) }

    var port: CGPoint { CGPoint(x: orchestrator.midX, y: orchestrator.minY) }

    /// From the orchestrator's top to a card's foot. One stem that parts.
    func path(to card: CGRect) -> [CGPoint] {
        let a = port, b = foot(card)
        let rise = a.y - b.y
        return Self.curve(a, CGPoint(x: a.x, y: a.y - rise * 0.62), CGPoint(x: b.x, y: b.y + rise * 0.62), b)
    }

    /// From one card to another, in an arc over the row.
    func path(from: CGRect, to: CGRect) -> [CGPoint] {
        let a = CGPoint(x: across(from), y: from.minY), b = CGPoint(x: across(to), y: to.minY)
        // A curve reaches three quarters of its handles.
        let lift = min(26 + abs(a.x - b.x) * 0.06, 58) * min(1, over / 34)
        return Self.curve(a, CGPoint(x: a.x, y: a.y - lift), CGPoint(x: b.x, y: b.y - lift), b)
    }

    static func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, steps: Int = 40) -> [CGPoint] {
        (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps), u = 1 - t
            let k = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
            return CGPoint(
                x: k.0 * a.x + k.1 * b.x + k.2 * c.x + k.3 * d.x,
                y: k.0 * a.y + k.1 * b.y + k.2 * c.y + k.3 * d.y)
        }
    }
}

/// A line that can be read by the share of its length.
struct Measured {
    let points: [CGPoint]
    private let marks: [CGFloat]
    var length: CGFloat { marks.last ?? 0 }

    init(_ points: [CGPoint]) {
        self.points = points
        var marks: [CGFloat] = [0]
        for index in points.indices.dropFirst() {
            marks.append(marks[index - 1] + hypot(
                points[index].x - points[index - 1].x, points[index].y - points[index - 1].y))
        }
        self.marks = marks
    }

    /// By the share of its points, as a curve is drawn.
    func step(_ share: CGFloat) -> CGPoint {
        guard points.count > 1 else { return points.first ?? .zero }
        let at = min(max(share, 0), 1) * CGFloat(points.count - 1)
        let low = min(Int(at), points.count - 2), t = at - CGFloat(low)
        return CGPoint(
            x: points[low].x + (points[low + 1].x - points[low].x) * t,
            y: points[low].y + (points[low + 1].y - points[low].y) * t)
    }

    func at(_ share: CGFloat) -> CGPoint {
        guard points.count > 1, length > 0 else { return points.first ?? .zero }
        let want = min(max(share, 0), 1) * length
        var low = 0, high = marks.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if marks[middle] <= want { low = middle } else { high = middle }
        }
        let span = max(marks[high] - marks[low], 0.0001)
        let t = (want - marks[low]) / span
        return CGPoint(
            x: points[low].x + (points[high].x - points[low].x) * t,
            y: points[low].y + (points[high].y - points[low].y) * t)
    }
}
