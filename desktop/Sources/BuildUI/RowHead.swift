import BuildCore
import SwiftUI

/// The time in a state. It ticks on its own, so rows do not have to.
struct Elapsed: View {
    let since: Date
    var now: Date?
    @Environment(\.textScale) private var scale

    var body: some View {
        if let now {
            label(now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        }
    }

    private func label(_ now: Date) -> some View {
        Text(Clock.short(now.timeIntervalSince(since)))
            .font(TextStyle.small.font(scale).monospacedDigit()).foregroundStyle(Theme.muted)
            .fixedSize().probe("time")
    }
}

/// Name, state and time. They go under each other when they do not fit.
struct RowHead: View {
    let row: AgentRow
    var now: Date?

    var body: some View {
        HeadLayout(spacing: Theme.unit) {
            Fit(row.name, .title)
            StateLabel(state: row.state)
            Elapsed(since: row.since, now: now)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The first view may wrap, the others are whole, and the last one goes to the
/// end of the line. Measures and places with the same whole width, so a text
/// is never drawn taller than measured. Any number of views will do, because
/// an empty text is no view at all.
struct HeadLayout: Layout {
    var spacing: CGFloat

    private func sizes(_ width: CGFloat, _ subviews: Subviews) -> (one: Bool, sizes: [CGSize]) {
        var sizes = subviews.map { view -> CGSize in
            let size = view.sizeThatFits(.unspecified)
            return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        }
        let sum = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(sizes.count - 1, 0))
        if sum <= width || sizes.count < 2 { return (true, sizes) }
        let first = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        sizes[0] = CGSize(width: width, height: first.height.rounded(.up))
        return (false, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = (proposal.width ?? .infinity).rounded(.down)
        let (one, sizes) = sizes(width, subviews)
        let full = width.isFinite
            ? width : sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(sizes.count - 1, 0))
        if one { return CGSize(width: full, height: sizes.map(\.height).max() ?? 0) }
        return CGSize(
            width: full, height: sizes[0].height + 2 + (sizes.dropFirst().map(\.height).max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width.rounded(.down)
        let (one, sizes) = sizes(width, subviews)
        var x = bounds.minX
        let tallest = sizes.map(\.height).max() ?? 0
        for index in sizes.indices {
            let size = sizes[index]
            var at = CGPoint(x: x, y: bounds.minY)
            if one {
                at.y += (tallest - size.height) / 2
                if index == sizes.count - 1, index > 0 { at.x = bounds.minX + width - size.width }
                x += size.width + spacing
            } else if index > 0 {
                at.y += sizes[0].height + 2
                x += size.width + spacing
            }
            subviews[index].place(at: at, proposal: ProposedViewSize(size))
        }
    }
}
