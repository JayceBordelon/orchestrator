import CoreGraphics
import Foundation

/// Where everything stands: the agents in a row on top, the orchestrator under
/// them, the message bar at the bottom. Pure, y down.
struct Stage: Equatable {
    /// The height of the window's own controls.
    static let chrome: CGFloat = 40
    /// Room over the row for what agents send each other.
    static let arcs: CGFloat = 34
    /// The calm gap the strands rise through.
    static let strands: CGFloat = 82
    static let edge: CGFloat = 18
    static let barGap: CGFloat = 14
    static let cardGap: CGFloat = 12
    static let widest: CGFloat = 300
    /// The least there is, when no word needs more.
    static let narrowest: CGFloat = 88
    /// Under this a state is its word alone.
    static let withSymbol: CGFloat = 110
    /// How many shares a card takes that shows a question.
    static let questionShares: CGFloat = 2
    /// The row gets no taller than this, at the usual text size. What does not
    /// fit in a card scrolls there, and the bar says what matters.
    static let tallest: CGFloat = 150
    /// Under this a card leaves its task text away.
    static let withTask: CGFloat = 200
    /// The orchestrator never gets less than this.
    static let leastOrchestrator: CGFloat = 160

    var size: CGSize
    /// 0 when there are no agents, and all between while the row opens.
    var rowHeight: CGFloat
    var barHeight: CGFloat

    var inner: CGFloat { max(size.width - 2 * Self.edge, 1) }

    /// How far the row is open, so its gaps open with it.
    private func open(_ full: CGFloat) -> CGFloat { full <= 0 ? 0 : min(1, rowHeight / full) }

    var bar: CGRect {
        CGRect(x: Self.edge, y: size.height - Self.edge - barHeight, width: inner, height: barHeight)
    }

    func row(full: CGFloat) -> CGRect {
        CGRect(x: Self.edge, y: Self.chrome + Self.arcs * open(full), width: inner, height: rowHeight)
    }

    func orchestrator(full: CGFloat) -> CGRect {
        let top = row(full: full).maxY + Self.strands * open(full)
        return CGRect(x: Self.edge, y: top, width: inner, height: max(bar.minY - Self.barGap - top, 0))
    }

    /// The tallest row that leaves the orchestrator enough.
    static func tallestRow(_ size: CGSize, bar: CGFloat) -> CGFloat {
        let rest = size.height - chrome - arcs - strands - leastOrchestrator - barGap - bar - edge
        return max(rest, 60)
    }

    /// The width of a card when `count` share the row. Ten fit at every window
    /// the app allows. Past the narrowest the row scrolls.
    static func cardWidth(
        count: Int, shares: CGFloat? = nil, inner: CGFloat, least: CGFloat = narrowest
    ) -> CGFloat {
        guard count > 0 else { return widest }
        let shared = (inner - cardGap * CGFloat(count - 1)) / (shares ?? CGFloat(count))
        return min(widest, max(least, shared.rounded(.down)))
    }
}
