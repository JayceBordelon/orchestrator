import CoreGraphics

/// Where everything stands when nothing moves, for every size a window can have.
/// Pure, and proven on a matrix of screens, tiles, text sizes and agents.
struct WindowLayout: Equatable {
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
    static let columns = 60, lines = 10
    /// From here on the text stands in the middle of its pane.
    static let wide: CGFloat = 2300
    /// What there has to be to spare before a richer form comes back. A poorer
    /// one comes at once, so nothing is ever cut while this waits.
    static let spare: CGFloat = 24
    static let targets: CGFloat = 24

    var kind: Class
    /// Less room around everything.
    var isTight: Bool { edge < 19 }
    var chrome: CGFloat
    var gap: CGFloat
    /// Over the row, for what agents send each other, and under it, for strands.
    var over: CGFloat
    var under: CGFloat
    /// The room around the program's text in its pane, over and under together.
    var padding: CGFloat
    /// The most the message and what stands over it may take.
    var barMost: CGFloat
    /// What the orchestrator always has.
    var leastPane: CGFloat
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
    /// Not all are in sight, so those that ask stand first.
    var asksAreFirst: Bool { scrolls || row == .strip }
    let mostColumns: Int
    let pixels: CGFloat

    /// A cell of the terminal, as wide as it is drawn: in whole pixels.
    static func cell(_ font: CGFloat, pixels: CGFloat = 2) -> CGSize {
        CGSize(width: (font * 0.60205 * pixels).rounded() / pixels, height: (font * 23 / 14).rounded())
    }
    var grid: (columns: Int, lines: Int) {
        let cell = Self.cell(fontSize, pixels: pixels)
        return (min(mostColumns, Int(text.width / cell.width + 0.001)), Int(text.height / cell.height + 0.001))
    }

    /// `bar` is the height the message would like, with what stands over it.
    /// `need` is how tall and how wide the texts of a form are in cards of a width.
    init(
        size: CGSize, agents: Int, asks: Int, scale: CGFloat, font wanted: CGFloat = 14, bar wantedBar: CGFloat,
        after last: WindowLayout? = nil,
        columns mostColumns: Int = 110, pixels: CGFloat = 2, need: (Row, CGFloat) -> CGSize
    ) {
        self.mostColumns = mostColumns
        self.pixels = pixels
        let wasNarrow = last.map { $0.kind == .narrow || $0.kind == .tiny } ?? false, wasShort = last?.isShort ?? false
        let isNarrow = size.width < 700 + (wasNarrow ? Self.spare : 0)
        isShort = size.height < 560 + (wasShort ? Self.spare : 0)
        let isWide = size.width >= Self.wide
        kind = isNarrow && isShort ? .tiny : isNarrow ? .narrow : isWide ? .wide : isShort ? .short : .regular
        edge = isNarrow || isShort ? 10 : 19
        let inset: CGFloat = isNarrow || isShort ? 10 : 23
        chrome = isShort ? 34 : 49
        gap = isShort ? 8 : 14
        let inner = size.width - 2 * edge

        // The program's font gives way only where 60 columns or ten lines need it.
        let isTight = isNarrow || isShort
        let rowLeast = agents == 0 ? 0 : max(Self.targets, 18 * scale + 6) + 8
        let across = inner - 2 * inset
        let along = size.height - chrome - rowLeast - gap - edge - Self.field(scale) - (isTight ? 20 : 44)
        func font(_ spare: CGFloat) -> CGFloat {
            var size = wanted
            while size > 11 {
                let cell = Self.cell(size, pixels: pixels)
                if cell.width * CGFloat(Self.columns) <= across - spare, cell.height * CGFloat(Self.lines) <= along - spare { break }
                size = max(11, size - 0.5)
            }
            return size
        }
        let now = font(0)
        // Down at once, up when there is room to spare.
        fontSize = last.map { now > $0.fontSize ? max($0.fontSize, font(Self.spare)) : now } ?? now

        // What the orchestrator always has: ten lines.
        padding = isNarrow || isShort ? 20 : 44
        leastPane = CGFloat(Self.lines) * Self.cell(fontSize, pixels: pixels).height + padding

        // The message never takes more than what is left, and scrolls in itself.
        // The least row comes before the rest of the message.
        let leastRow = agents == 0 ? 0 : max(Self.targets, 18 * scale + 6) + 8
        let barRoom = size.height - chrome - leastRow - gap - leastPane - edge
        barMost = max(Self.field(scale), min(barRoom, size.height * 0.4))
        let barHeight = max(Self.field(scale), min(wantedBar, barMost))
        bar = CGRect(x: edge, y: size.height - edge - barHeight, width: inner, height: barHeight)

        // The richest row that fits.
        let left = bar.minY - gap - leastPane - chrome + 0.01
        let space: CGFloat = agents > 6 ? 8 : 12
        let shared = agents == 0 ? 0 : (inner - space * CGFloat(agents - 1)) / CGFloat(agents)
        // A chip shortens a long name in its middle, so it shares the row down to
        // the least a card has before the row scrolls (B61).
        func least(_ row: Row) -> CGFloat {
            let wanted = need(row, 10_000).width
            return row == .chips ? min(wanted, Stage.narrowest * max(scale, 1)) : wanted
        }
        func width(_ row: Row) -> CGFloat {
            // No word of a card breaks inside, and a chip is as wide as its name.
            return min(row == .chips ? max(200, need(row, 10_000).width) : 330, max(least(row), shared))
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
            return least(row) * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) + spare <= inner + 0.5
                && width(row) * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) <= inner + 0.5
        }
        let whole10 = agents <= 10 ? fitting.first { $0.0 != .strip && whole($0.0) } : nil
        let found = whole10 ?? fitting.first
        row = found?.0 ?? .none
        cardWidth = row == .strip || row == .none ? 0 : width(row)
        scrolls = row != .strip && row != .none && cardWidth * CGFloat(agents) + space * CGFloat(max(agents - 1, 0)) > inner + 0.5
        // A strip says who asks by name and how many the others are.
        shown = row == .strip ? min(asks, 1) : scrolls ? Int((inner - 64 + space) / (cardWidth + space)) : row == .none ? 0 : agents
        over = found?.over ?? 0
        under = found?.under ?? 0
        let top = chrome + over
        rowFrame = CGRect(x: edge, y: top, width: inner, height: found?.height ?? 0)
        let paneTop = found.map { top + $0.height + $0.under } ?? chrome
        pane = CGRect(x: edge, y: paneTop, width: inner, height: bar.minY - gap - paneTop)
        let most = CGFloat(mostColumns) * Self.cell(fontSize, pixels: pixels).width
        let textWidth = min(most, pane.width - 2 * inset)
        // At the left as in the mockup, in the middle of a wide window, and on the
        // way between them by the width, so there is nowhere it jumps.
        let middle = (pane.width - textWidth) / 2 - inset
        let way = min(1, max(0, (size.width - 1450) / (Self.wide - 1450)))
        let beside = size.width - (pane.minX + inset + textWidth)
        let shift = min(max(0, middle), max(middle * way * way * (3 - 2 * way), beside - size.width / 3 + 1, 0))
        text = CGRect(x: pane.minX + inset + shift, y: pane.minY + padding * 0.4, width: textWidth, height: pane.height - padding)
    }
}
