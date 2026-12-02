import CoreGraphics
import Foundation

/// A critically damped spring, exact for any step. It never overshoots.
struct Spring: Equatable {
    var value: Double
    var speed = 0.0
    var target: Double
    /// How hard it pulls, per second.
    var pull: Double

    init(_ value: Double, pull: Double) {
        self.value = value
        target = value
        self.pull = pull
    }

    var isAtRest: Bool { value == target && speed == 0 }

    mutating func step(_ seconds: Double, close: Double, fastest: Double = .infinity) {
        guard !isAtRest else { return }
        let before = value
        let gap = value - target
        let k = (speed + gap * pull) * seconds
        let fade = exp(-pull * seconds)
        value = target + (gap + k) * fade
        speed = (speed - k * pull) * fade
        if abs(value - before) > fastest * seconds {
            speed = value > before ? fastest : -fastest
            value = before + speed * seconds
        }
        if abs(value - target) < close, abs(speed) < close * pull {
            value = target
            speed = 0
        }
    }
}

/// Every moving thing in the row, from one model, so cards and the ends of their
/// strands can not be apart. A card has one number, how present it is. Places
/// are summed up from those, so cards can not overlap.
struct RowMotion {
    struct Item: Equatable {
        let id: String
        var presence: Spring
        var isLeaving = false
    }

    struct Place: Equatable {
        var id: String
        /// In the row, y from its top.
        var frame: CGRect
        /// The width its content is laid out for.
        var contentWidth: CGFloat
        var opacity: Double
    }

    static let pull = 2.8

    private(set) var items: [Item] = []
    private(set) var width = Spring(Double(Stage.widest), pull: pull)
    private(set) var height = Spring(0, pull: pull)
    private(set) var gap = Spring(Double(Stage.cardGap(1)), pull: pull)
    /// Edge, window controls, over the row, under it, and over the bar.
    private var rooms: [Spring] = [19, 49, 0, 0, 14].map { Spring($0, pull: pull) }
    var room: Stage.Room {
        let v = rooms.map { CGFloat($0.value) }
        return Stage.Room(edge: v[0], chrome: v[1], over: v[2], under: v[3], gap: v[4])
    }
    private var didShow = false
    /// The width no card gets narrower than, the row scrolls instead.
    private var least = Spring(Double(Stage.narrowest), pull: pull)
    /// How far the row is scrolled, when its cards do not fit.
    var scroll: CGFloat = 0
    private var fastest = Double.infinity

    var isAtRest: Bool {
        width.isAtRest && least.isAtRest && height.isAtRest && gap.isAtRest && rooms.allSatisfy(\.isAtRest)
            && items.allSatisfy { $0.presence.isAtRest && !$0.isLeaving }
    }

    /// The agents in their own order, which does not change with their states.
    mutating func follow(
        _ ids: [String], inner: CGFloat, height full: CGFloat, least: CGFloat = Stage.narrowest, animated: Bool,
        width wanted: CGFloat? = nil, room: Stage.Room = Stage.Room(), isSeen: Bool = true
    ) {
        let target = [room.edge, room.chrome, ids.isEmpty ? 0 : room.over, ids.isEmpty ? 0 : room.under, room.gap]
        for index in rooms.indices { rooms[index].target = Double(target[index]) }
        reorder(ids)
        for index in items.indices where !ids.contains(items[index].id) {
            items[index].isLeaving = true
            items[index].presence.target = 0
        }
        for (order, id) in ids.enumerated() {
            if let index = items.firstIndex(where: { $0.id == id }) {
                items[index].isLeaving = false
                items[index].presence.target = 1
            } else {
                // After the one it follows, so the order is kept.
                let before = ids[..<order].last { other in items.contains { $0.id == other } }
                let place = before.flatMap { other in items.firstIndex { $0.id == other } }.map { $0 + 1 } ?? 0
                var item = Item(id: id, presence: Spring(0, pull: Self.pull))
                item.presence.target = 1
                items.insert(item, at: place)
            }
        }
        let wide = Double(wanted ?? Stage.cardWidth(count: ids.count, inner: inner, least: least))
        width.target = wide
        self.least.target = Double(least)
        // Each card moves by the change of all before it, so a long row changes its
        // width at no more than so much.
        let before = Double(min(CGFloat(ids.count), inner / max(CGFloat(min(wide, width.value)), 1)))
        fastest = 0.9 * max(7, Double(inner) * 0.003) * 120 / max(before, 1)
        // What is not shown has nothing to ease.
        if !isSeen {
            width.value = wide
            width.speed = 0
            self.least.value = self.least.target
            self.least.speed = 0
        }
        gap.target = Double(Stage.cardGap(ids.count))
        height.target = ids.isEmpty ? 0 : Double(full)
        if !animated || !didShow { settle() }
        // The first card does not grow from the width of none.
        if items.allSatisfy({ $0.presence.value == 0 }) { width.value = width.target }
        didShow = true
    }

    /// One that gets another place in the row comes in there, and where it was
    /// closes softly, so no other card jumps.
    private mutating func reorder(_ ids: [String]) {
        let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let there = items.filter { !$0.isLeaving && rank[$0.id] != nil }.map(\.id)
        // The most that can stay where they are, so only those move that have to.
        let stays = Self.inOrder(there.map { rank[$0]! })
        for id in ids where there.contains(id) && !stays.contains(rank[id]!) {
            guard let from = items.firstIndex(where: { $0.id == id }) else { continue }
            var gone = Item(id: Self.trace + id, presence: items[from].presence, isLeaving: true)
            gone.presence.target = 0
            var coming = Item(id: id, presence: Spring(0, pull: Self.pull))
            coming.presence.target = 1
            items[from] = gone
            // Behind the one it follows now, which stands where it should already.
            let before = ids.prefix(rank[id]!).last { there.contains($0) }
            let place = before.flatMap { other in items.firstIndex { $0.id == other } }.map { $0 + 1 } ?? 0
            items.insert(coming, at: place)
        }
    }

    /// The longest part of a list that is in order already.
    static func inOrder(_ list: [Int]) -> Set<Int> {
        var length = [Int](repeating: 1, count: list.count), last = [Int?](repeating: nil, count: list.count)
        for index in list.indices {
            for other in 0..<index where list[other] < list[index] && length[other] + 1 > length[index] {
                length[index] = length[other] + 1
                last[index] = other
            }
        }
        var found: Set<Int> = [], at = length.indices.max { length[$0] < length[$1] }
        while let index = at {
            found.insert(list[index])
            at = last[index]
        }
        return found
    }

    /// Where a card was, with no card in it.
    static let trace = "trace of "

    /// Everything at its end at once.
    mutating func settle() {
        items.removeAll(where: \.isLeaving)
        for index in items.indices {
            items[index].presence.value = items[index].presence.target
            items[index].presence.speed = 0
        }
        width.value = width.target
        width.speed = 0
        height.value = height.target
        height.speed = 0
        least.value = least.target
        least.speed = 0
        gap.value = gap.target
        gap.speed = 0
        for index in rooms.indices {
            rooms[index].value = rooms[index].target
            rooms[index].speed = 0
        }
    }

    /// A part of the way at once, for what stands around the orchestrator.
    mutating func skip(_ part: Double) {
        func skip(_ spring: inout Spring) {
            spring.value += (spring.target - spring.value) * part
            spring.speed *= 1 - part
        }
        skip(&height)
        for index in rooms.indices { skip(&rooms[index]) }
    }

    /// Moves on. False when everything rests.
    mutating func advance(_ seconds: Double) -> Bool {
        width.step(seconds, close: 0.1, fastest: fastest)
        least.step(seconds, close: 0.1, fastest: fastest)
        height.step(seconds, close: 0.1)
        gap.step(seconds, close: 0.05)
        for index in rooms.indices { rooms[index].step(seconds, close: 0.05) }
        for index in items.indices {
            items[index].presence.step(seconds, close: 0.002)
        }
        items.removeAll { $0.isLeaving && $0.presence.value <= 0.002 }
        return !isAtRest
    }

    /// A gap is between two, so it opens with the later one and only as far as
    /// there is something before it.
    private var gaps: [CGFloat] {
        var sum = 0.0
        return items.map { item -> CGFloat in
            defer { sum += max(item.presence.value, 0) }
            return CGFloat(gap.value * max(item.presence.value, 0) * min(1, sum))
        }
    }

    /// The width of a card that is all there. Those that join push before the
    /// shared width has followed, so a row that does not scroll yields to the room
    /// there is.
    private func unit(inner: CGFloat, gaps: [CGFloat]) -> CGFloat {
        let presence = items.reduce(0) { $0 + CGFloat($1.presence.value) }
        let free = (inner - gaps.dropFirst().reduce(0, +)) / max(presence, 0.001)
        return max(min(CGFloat(width.value), free), min(CGFloat(width.value), CGFloat(least.value)))
    }

    /// The narrowest a card that is all there gets from now until the row rests,
    /// so its text can be laid out for that at once and is never cut (B63).
    func narrowestAhead(inner: CGFloat) -> CGFloat {
        var ahead = self
        var least = unit(inner: inner, gaps: gaps)
        for _ in 0..<600 where !ahead.isAtRest {
            _ = ahead.advance(1.0 / 60)
            least = min(least, ahead.unit(inner: inner, gaps: ahead.gaps))
        }
        return least
    }

    func places(inner: CGFloat, full: CGFloat) -> [Place] {
        let gaps = gaps
        let unit = unit(inner: inner, gaps: gaps)
        let parts = items.map { (item: $0, width: unit * CGFloat(max($0.presence.value, 0))) }
        let total = parts.reduce(0) { $0 + $1.width } + gaps.dropFirst().reduce(0, +)
        let room = max(total - inner, 0)
        var x = room > 0 ? -min(max(scroll, 0), room) : (inner - total) / 2
        return parts.enumerated().map { index, part in
            if index > 0 { x += gaps[index] }
            defer { x += part.width }
            let presence = part.item.presence.value
            let shown = min(1, max(0, (presence - 0.35) / 0.65))
            return Place(
                id: part.item.id, frame: CGRect(x: x, y: 0, width: part.width, height: CGFloat(height.value)),
                contentWidth: unit, opacity: shown * shown * (3 - 2 * shown))
        }
    }

    /// How far the row can be scrolled.
    func scrollRoom(inner: CGFloat) -> CGFloat {
        let count = CGFloat(items.count { !$0.isLeaving })
        // A width that was shared out fits but for rounding.
        let over = CGFloat(width.target) * count + CGFloat(gap.target) * max(count - 1, 0) - inner
        return over > 0.5 ? over : 0
    }
}
