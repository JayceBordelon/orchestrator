import CoreGraphics

/// The layouts that LAYOUTS.md proposes, as numbers. Pure, so that its rules are
/// proven on every cell of the matrix before anyone builds it.
struct LayoutProposal: Equatable {
    enum Class: String { case wide, regular, narrow, short, tiny }
    /// How the agents are shown, from the most room to the least.
    enum Row: Int, Comparable {
        case cards, small, chips, strip, none
        static func < (a: Row, b: Row) -> Bool { a.rawValue < b.rawValue }
    }

    /// The smallest window, enforced. Larger text needs more of it.
    static func least(_ scale: CGFloat) -> CGSize {
        let strip = max(targets, 18 * scale + 6) + 8
        return CGSize(width: 440, height: (34 + strip + CGFloat(lines) * cell(11).height + 20 + 8 + field(scale) + 10 + 1).rounded(.up))
    }
    static let least = least(1)
    /// The field of the message alone. What stands over it gives way first: the
    /// strip says who asks, and a queue becomes a count in the field.
    static func field(_ scale: CGFloat) -> CGFloat { max(41, 23 * scale + 18) }
    static let columns = 60, lines = 10, mostColumns = 110
    /// From here on the text stands in the middle of its pane.
    static let wide: CGFloat = 2300
    /// What there has to be to spare before a richer form comes back. A poorer
    /// one comes at once, so nothing is ever cut while this waits.
    static let spare: CGFloat = 24
    static let targets: CGFloat = 24

    var kind: Class
    var isShort: Bool
    var row: Row
    var edge: CGFloat
    var rowFrame: CGRect
    /// The glass of the orchestrator, and the text column in it.
    var pane: CGRect
    var text: CGRect
    var bar: CGRect
    var fontSize: CGFloat
    var cardWidth: CGFloat
    var scrolls: Bool
    /// Shown as cards, chips or in the strip. The others are in its count.
    var shown: Int
    /// The row begins with those that ask.
    var asksAreFirst = true

    static func cell(_ font: CGFloat) -> CGSize { CGSize(width: font * 0.60205, height: (font * 23 / 14).rounded()) }
    var grid: (columns: Int, lines: Int) {
        let cell = Self.cell(fontSize)
        return (min(Self.mostColumns, Int(text.width / cell.width + 0.001)), Int(text.height / cell.height + 0.001))
    }

    /// `bar` is the height the message would like, with what stands over it.
    /// `need` is how tall and how wide the texts of a form are in cards of a width.
    init(
        size: CGSize, agents: Int, asks: Int, scale: CGFloat, font wanted: CGFloat = 14, bar wantedBar: CGFloat,
        after last: LayoutProposal? = nil, need: (Row, CGFloat) -> CGSize
    ) {
        let wasNarrow = last.map { $0.kind == .narrow || $0.kind == .tiny } ?? false, wasShort = last?.isShort ?? false
        let isNarrow = size.width < 700 + (wasNarrow ? Self.spare : 0)
        isShort = size.height < 560 + (wasShort ? Self.spare : 0)
        let isWide = size.width >= Self.wide
        kind = isNarrow && isShort ? .tiny : isNarrow ? .narrow : isWide ? .wide : isShort ? .short : .regular
        edge = isNarrow || isShort ? 10 : 19
        let inset: CGFloat = isNarrow || isShort ? 10 : 23
        let chrome: CGFloat = isShort ? 34 : 49
        let gap: CGFloat = isShort ? 8 : 14
        let inner = size.width - 2 * edge

        // The program's font gives way only where 60 columns need it.
        let fits = (inner - 2 * inset) / (CGFloat(Self.columns) * 0.60205)
        let rowLeast = agents == 0 ? 0 : max(Self.targets, 18 * scale + 6) + 8
        let tall = (size.height - chrome - rowLeast - gap - edge - Self.field(scale) - (isNarrow || isShort ? 20 : 44)) / CGFloat(Self.lines)
        let byHeight = (tall * 14 / 23 - 0.35)
        func font(_ spare: CGFloat) -> CGFloat {
            let across = fits - spare / (CGFloat(Self.columns) * 0.60205), along = byHeight - spare / CGFloat(Self.lines) * 14 / 23
            return max(11, min(wanted, (min(across, along) * 2).rounded(.down) / 2))
        }
        let now = font(0)
        // Down at once, up when there is room to spare.
        fontSize = last.map { now > $0.fontSize ? max($0.fontSize, font(Self.spare)) : now } ?? now

        // What the orchestrator always has: ten lines.
        let padding: CGFloat = isNarrow || isShort ? 20 : 44
        let leastPane = CGFloat(Self.lines) * Self.cell(fontSize).height + padding

        // The message never takes more than what is left, and scrolls in itself.
        // The least row comes before the rest of the message.
        let leastRow = agents == 0 ? 0 : max(Self.targets, 18 * scale + 6) + 8
        let barRoom = size.height - chrome - leastRow - gap - leastPane - edge
        let barHeight = max(Self.field(scale), min(wantedBar, barRoom, size.height * 0.4))
        bar = CGRect(x: edge, y: size.height - edge - barHeight, width: inner, height: barHeight)

        // The richest row that fits.
        let left = bar.minY - gap - leastPane - chrome + 0.01
        let space: CGFloat = agents > 6 ? 8 : 12
        let shared = agents == 0 ? 0 : (inner - space * CGFloat(agents - 1)) / CGFloat(agents)
        func width(_ row: Row) -> CGFloat {
            // No word of a card breaks inside, and a chip is as wide as its name.
            let least = need(row, 10_000).width
            return min(row == .chips ? max(200, least) : 330, max(least, shared))
        }
        // As tall as the texts need, so nothing is cut. What is too tall for the
        // room takes the next form.
        let forms: [(Row, over: CGFloat, under: CGFloat)] = [(.cards, 34, 82), (.small, 14, 44), (.chips, 4, 24), (.strip, 0, 8)]
        // Up to ten stand in one row: a form where all are in sight comes before
        // a richer one that scrolls.
        var fitting: [(Row, height: CGFloat, over: CGFloat, under: CGFloat)] = []
        for form in forms where agents > 0 {
            // Richer than what stands there now, so it needs room to spare.
            // Coming from no row at all is no switch, the first agent shows at once.
            let spare: CGFloat = last.map { $0.row != .none && form.0 < $0.row ? Self.spare : 0 } ?? 0
            let height: CGFloat = form.0 == .strip ? max(Self.targets, 18 * scale + 6) : need(form.0, width(form.0)).height
            if height + form.over + form.under + spare <= left { fitting.append((form.0, height, form.over, form.under)) }
        }
        func whole(_ row: Row) -> Bool {
            // Out of a row that scrolls it needs room to spare too. Cards share out
            // all the room there is, so what is asked is of their least width.
            let spare: CGFloat = last.map { $0.row != .none && (row < $0.row || $0.scrolls) ? Self.spare : 0 } ?? 0
            return need(row, 10_000).width * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) + spare <= inner + 0.5
                && width(row) * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) <= inner + 0.5
        }
        let whole10 = agents <= 10 ? fitting.first { $0.0 != .strip && whole($0.0) } : nil
        let found = whole10 ?? fitting.first
        row = found?.0 ?? .none
        cardWidth = row == .strip || row == .none ? 0 : width(row)
        scrolls = row != .strip && row != .none && cardWidth * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) > inner + 0.5
        // A strip says who asks by name and how many the others are.
        shown = row == .strip ? min(asks, 1) : scrolls ? Int((inner - 64 + space) / (cardWidth + space)) : row == .none ? 0 : agents
        let top = chrome + (found?.over ?? 0)
        rowFrame = CGRect(x: edge, y: top, width: inner, height: found?.height ?? 0)
        let paneTop = found.map { top + $0.height + $0.under } ?? chrome
        pane = CGRect(x: edge, y: paneTop, width: inner, height: bar.minY - gap - paneTop)
        let most = CGFloat(Self.mostColumns) * Self.cell(fontSize).width
        let textWidth = min(most, pane.width - 2 * inset)
        // At the left as in the mockup, in the middle of a wide window, and on the
        // way between them by the width, so there is nowhere it jumps.
        let middle = (pane.width - textWidth) / 2 - inset
        let way = min(1, max(0, (size.width - 1450) / (Self.wide - 1450)))
        let beside = size.width - (pane.minX + inset + textWidth)
        let shift = min(max(0, middle), max(middle * way * way * (3 - 2 * way), beside - size.width / 3 + 1, 0))
        text = CGRect(x: pane.minX + inset + shift, y: pane.minY + padding * 0.4, width: textWidth, height: pane.height - padding)
    }

    /// Every rule of the brief that numbers can tell.
    func broken(size: CGSize, agents: Int, asks: Int) -> [String] {
        var out: [String] = []
        let window = CGRect(origin: .zero, size: size)
        if !window.insetBy(dx: -0.01, dy: -0.01).contains(bar) || bar.height < 41 { out.append("bar not whole") }
        if grid.columns < Self.columns { out.append("\(grid.columns) columns") }
        if grid.columns > Self.mostColumns { out.append("\(grid.columns) columns are too many") }
        if grid.lines < Self.lines { out.append("\(grid.lines) lines") }
        if !window.insetBy(dx: -0.01, dy: -0.01).contains(pane) || (row != .none && rowFrame.maxY > pane.minY + 0.01) || pane.maxY > bar.minY { out.append("overlap") }
        if asks > 0, agents > 0, shown < 1 || row == .none { out.append("the one that asks is out of sight") }
        if agents > 0, row == .none { out.append("no row") }
        if row != .none, rowFrame.height < Self.targets { out.append("targets under 24") }
        // Not in a wide window, and not where the text is in the middle already:
        // 110 columns at a font that gave way to ten lines can be no wider.
        let isInTheMiddle = abs(text.midX - pane.midX) < 1
        let bands = size.width >= Self.wide || isInTheMiddle ? [] : [text.minX, window.maxX - text.maxX]
        if bands.contains(where: { $0 > size.width / 3 }) { out.append("an empty band of \(Int(bands.max()!)) in \(Int(size.width))") }
        return out
    }
}
