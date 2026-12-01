import CoreGraphics
import Foundation

/// Where everything stands now, also on its way from one `WindowLayout` to another: the
/// agents in a row on top, the orchestrator under them, the message bar at the
/// bottom. Pure, y down.
struct Stage: Equatable {
    /// The middle of the window's first button.
    static func buttons(short: Bool) -> CGPoint { CGPoint(x: short ? 26 : 43, y: short ? 17 : 25) }
    /// Between cards, less when there are many.
    static func cardGap(_ count: Int) -> CGFloat { count > 6 ? 8 : 12 }
    static let widest: CGFloat = 330
    /// The least there is, when no word needs more.
    static let narrowest: CGFloat = 88
    /// A card gets no taller than this, at the usual text size, and no lower.
    static let tallest: CGFloat = 240
    static let lowest: CGFloat = 122
    /// Under this a card leaves its task text away.
    static let withTask: CGFloat = 200

    /// The room around things, which moves from one layout to another.
    struct Room: Equatable {
        var edge: CGFloat = 19, chrome: CGFloat = 49, over: CGFloat = 0, under: CGFloat = 0, gap: CGFloat = 14
    }

    var size: CGSize
    var room = Room()
    /// 0 when there are no agents, and all between while the row opens.
    var rowHeight: CGFloat
    var barHeight: CGFloat

    var inner: CGFloat { max(size.width - 2 * room.edge, 1) }

    var bar: CGRect {
        CGRect(x: room.edge, y: size.height - room.edge - barHeight, width: inner, height: barHeight)
    }

    var row: CGRect { CGRect(x: room.edge, y: room.chrome + room.over, width: inner, height: rowHeight) }

    var orchestrator: CGRect {
        let top = row.maxY + room.under
        return CGRect(x: room.edge, y: top, width: inner, height: max(bar.minY - room.gap - top, 0))
    }

    /// The width of a card when `count` share the row. Ten fit at every window
    /// the app allows. Past the narrowest the row scrolls.
    static func cardWidth(count: Int, inner: CGFloat, least: CGFloat = narrowest) -> CGFloat {
        guard count > 0 else { return widest }
        let shared = (inner - cardGap(count) * CGFloat(count - 1)) / CGFloat(count)
        return min(widest, max(least, shared))
    }
}
