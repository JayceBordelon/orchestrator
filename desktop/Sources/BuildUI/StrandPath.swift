import CoreGraphics

/// Where a strand runs. It stays in the gaps between the panes, so it is never
/// over a text.
struct StrandSpace: Equatable {
    var master: CGRect = .zero
    /// The panes between master and the agents, when there are any.
    var detail: CGRect?
    /// The part of the column that shows cards.
    var column: CGRect = .zero
    /// Where the gutter beside the cards ends.
    var right: CGFloat = 0

    /// The cards' left edge and what is above and below the visible part.
    func end(_ card: CGRect) -> CGPoint {
        CGPoint(x: card.minX, y: min(max(card.midY, column.minY), column.maxY))
    }

    var port: CGPoint { CGPoint(x: master.maxX, y: master.midY) }

    /// From master to a card: one stem that leaves the port, then parts.
    func path(to card: CGRect) -> [CGPoint] {
        let a = port
        let b = end(card)
        guard let detail else {
            let gap = b.x - a.x
            let stem = CGPoint(x: a.x + gap * 0.22, y: a.y)
            return [a] + Self.curve(
                stem, CGPoint(x: stem.x + gap * 0.40, y: stem.y), CGPoint(x: b.x - gap * 0.40, y: b.y), b)
        }
        // Under the panes between them, through the lower gap.
        let first = (a.x + detail.minX) / 2
        let second = (detail.maxX + b.x) / 2
        let floor = max(master.maxY, detail.maxY) + Theme.gap / 2
        return Self.rounded(
            [a, CGPoint(x: first, y: a.y), CGPoint(x: first, y: floor), CGPoint(x: second, y: floor),
             CGPoint(x: second, y: b.y), b], radius: Theme.gap / 2)
    }

    /// From one card to another, outside on the right, so it is never taken
    /// for something master sent.
    func path(from: CGRect, to: CGRect) -> [CGPoint] {
        let a = CGPoint(x: from.maxX, y: end(from).y)
        let b = CGPoint(x: to.maxX, y: end(to).y)
        let room = max(right - max(a.x, b.x) - 4, 2)
        // A curve reaches three quarters of its handles.
        let reach = min(max(38, abs(a.y - b.y) * 0.35), room / 0.75)
        return Self.curve(a, CGPoint(x: a.x + reach, y: a.y), CGPoint(x: b.x + reach, y: b.y), b)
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

    static func rounded(_ corners: [CGPoint], radius: CGFloat) -> [CGPoint] {
        guard corners.count > 2 else { return corners }
        var out = [corners[0]]
        for index in 1..<corners.count - 1 {
            let (before, at, after) = (corners[index - 1], corners[index], corners[index + 1])
            func toward(_ other: CGPoint) -> CGPoint {
                let length = max(hypot(other.x - at.x, other.y - at.y), 0.01)
                let r = min(radius, length / 2)
                return CGPoint(x: at.x + (other.x - at.x) / length * r, y: at.y + (other.y - at.y) / length * r)
            }
            let (from, to) = (toward(before), toward(after))
            out += curve(
                from, CGPoint(x: (from.x + 2 * at.x) / 3, y: (from.y + 2 * at.y) / 3),
                CGPoint(x: (to.x + 2 * at.x) / 3, y: (to.y + 2 * at.y) / 3), to, steps: 8)
        }
        return out + [corners[corners.count - 1]]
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
