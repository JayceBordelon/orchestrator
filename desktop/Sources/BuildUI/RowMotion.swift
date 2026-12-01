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

    mutating func step(_ seconds: Double, close: Double) {
        guard !isAtRest else { return }
        let gap = value - target
        let k = (speed + gap * pull) * seconds
        let fade = exp(-pull * seconds)
        value = target + (gap + k) * fade
        speed = (speed - k * pull) * fade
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
    private var least = Stage.narrowest
    /// How far the row is scrolled, when its cards do not fit.
    var scroll: CGFloat = 0

    var isAtRest: Bool {
        width.isAtRest && height.isAtRest && gap.isAtRest && rooms.allSatisfy(\.isAtRest)
            && items.allSatisfy { $0.presence.isAtRest && !$0.isLeaving }
    }

    /// The agents in their own order, which does not change with their states.
    mutating func follow(
        _ ids: [String], inner: CGFloat, height full: CGFloat, least: CGFloat = Stage.narrowest, animated: Bool,
        width wanted: CGFloat? = nil, room: Stage.Room = Stage.Room()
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
        self.least = least
        width.target = Double(wanted ?? Stage.cardWidth(count: ids.count, inner: inner, least: least))
        // With more cards each moves by the change of all before it.
        width.pull = Self.pull * min(1, 10 / Double(max(ids.count, 1)))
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
        for (place, id) in ids.enumerated() {
            let there = items.indices.filter { !items[$0].isLeaving && ids.contains(items[$0].id) }
            let known = ids.prefix(place).filter { id in there.contains { items[$0].id == id } }
            guard there.contains(where: { items[$0].id == id }) else { continue }
            let at = known.count
            guard at < there.count, items[there[at]].id != id, let from = items.firstIndex(where: { $0.id == id }) else { continue }
            var gone = items[from]
            gone = Item(id: Self.trace + id, presence: gone.presence, isLeaving: true)
            gone.presence.target = 0
            var coming = Item(id: id, presence: Spring(0, pull: Self.pull))
            coming.presence.target = 1
            items[from] = gone
            items.insert(coming, at: there[at])
        }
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
        gap.value = gap.target
        gap.speed = 0
        for index in rooms.indices {
            rooms[index].value = rooms[index].target
            rooms[index].speed = 0
        }
    }

    /// Moves on. False when everything rests.
    mutating func advance(_ seconds: Double) -> Bool {
        width.step(seconds, close: 0.1)
        height.step(seconds, close: 0.1)
        gap.step(seconds, close: 0.05)
        for index in rooms.indices { rooms[index].step(seconds, close: 0.05) }
        for index in items.indices {
            items[index].presence.step(seconds, close: 0.002)
        }
        items.removeAll { $0.isLeaving && $0.presence.value <= 0.002 }
        return !isAtRest
    }

    func places(inner: CGFloat, full: CGFloat) -> [Place] {
        let gaps = items.map { CGFloat(gap.value * max($0.presence.value, 0)) }
        // Those that join push before the shared width has followed, so a row
        // that does not scroll yields to the room there is.
        let presence = items.reduce(0) { $0 + CGFloat($1.presence.value) }
        let free = (inner - gaps.dropFirst().reduce(0, +)) / max(presence, 0.001)
        let unit = max(min(CGFloat(width.value), free), min(CGFloat(width.value), least))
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
