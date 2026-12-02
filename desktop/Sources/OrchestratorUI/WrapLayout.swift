import SwiftUI

/// Puts views next to each other and goes on in the next line.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(Int, CGSize)], height: CGFloat)] {
        var rows: [(items: [(Int, CGSize)], height: CGFloat)] = []
        var used: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            // A single one that is too wide wraps inside.
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if rows.isEmpty || used + spacing + size.width > width {
                rows.append(([(index, size)], size.height))
                used = size.width
            } else {
                rows[rows.count - 1].items.append((index, size))
                rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
                used += spacing + size.width
            }
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal.width ?? .infinity, subviews)
        let width = rows.map { row in
            row.items.reduce(CGFloat(0)) { $0 + $1.1.width } + spacing * CGFloat(row.items.count - 1)
        }.max() ?? 0
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}

/// Its whole height up to a limit. Past that it scrolls, which is the one way
/// text that is taller than its pane can be shown.
struct Tall: ViewModifier {
    let limit: CGFloat
    /// What is more than there is room for goes out softly at the foot.
    var fades = false
    var fade = Theme.fade

    func body(content: Content) -> some View {
        ViewThatFits(in: .vertical) {
            content
            if fades {
                ScrollView { content.padding(.bottom, fade) }.modifier(FootFade(over: fade))
            } else {
                ScrollView { content }
            }
        }
        .frame(maxHeight: limit)
        .fixedSize(horizontal: false, vertical: true)
    }
}
