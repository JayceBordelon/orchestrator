import AppKit

/// Where the person's own lines are on the orchestrator's screen. Its program
/// draws them on a ground of their own with a mark at their start.
enum SaidLines {
    struct Item: Equatable {
        var rows: ClosedRange<Int>
        var text: String
    }

    /// What is in a cell, nothing in the second half of a wide one, and whether
    /// it has a ground of its own.
    typealias Cell = (text: String, hasGround: Bool)

    /// `isWrapped` says that a row goes on from the one above, where the terminal broke it
    /// (B56): an older line keeps the width it had, the program does not draw it again.
    static func find(rows: Int, isWrapped: (Int) -> Bool = { _ in false }, cell: (_ row: Int, _ column: Int) -> Cell?) -> [Item] {
        var found: [Item] = []
        var row = 0
        while row < rows {
            guard let first = cell(row, 0), first.hasGround, first.text == ">" || first.text == "❯" else {
                row += 1
                continue
            }
            let start = row
            var lines: [String] = []
            while row < rows, let head = cell(row, 0), head.hasGround, row == start || head.text == " " || head.text.isEmpty || isWrapped(row) {
                if row > start, isWrapped(row), !lines.isEmpty {
                    lines[lines.count - 1] += raw(row, 0, cell)
                } else {
                    lines.append(raw(row, 2, cell))
                }
                row += 1
            }
            lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
            while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
            let text = lines.joined(separator: "\n")
            if !text.isEmpty { found.append(Item(rows: start...(row - 1), text: text)) }
        }
        return found
    }

    private static func raw(_ row: Int, _ from: Int, _ cell: (Int, Int) -> Cell?) -> String {
        var text = ""
        var column = from
        while let next = cell(row, column) {
            text += next.text
            column += 1
        }
        return text
    }
}

/// The program's own line to type in, while nothing is in it. The message bar is
/// the place to type, so this is left out. Only what is known exactly counts.
enum IdleInput {
    private static let hints: Set<String> = ["? for shortcuts"]

    /// `line` is a row without what is blank at its ends.
    static func find(rows: Int, isShort: (Int) -> Bool = { _ in true }, line: (Int) -> String) -> Set<Int> {
        func isRule(_ row: Int) -> Bool {
            let text = line(row)
            return text.count >= 20 && text.allSatisfy { $0 == "\u{2500}" }
        }
        // The last one on the screen. Above it there may be a picture of one.
        guard rows > 2, let input = (1..<(rows - 1)).last(where: { row in isShort(row) && ["\u{276F}", ">"].contains(line(row)) }),
            isRule(input - 1), isRule(input + 1)
        else { return [] }
        var found: Set<Int> = [input - 1, input, input + 1]
        for row in (input + 2)..<max(rows, input + 2) {
            if hints.contains(line(row)) { found.insert(row) }
            // Anything with a menu or a question under it is not idle.
            if isRule(row) { return [] }
        }
        return found
    }
}

/// One thing the person said, as a soft pill.
final class SaidView: NSView {
    static let side: CGFloat = 11
    static let top: CGFloat = 5

    var fontSize = Preferences.fontSize { didSet { if fontSize != oldValue { needsDisplay = true } } }
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func size(of text: String, font: CGFloat, width: CGFloat) -> NSSize {
        let view = SaidView()
        view.text = text
        view.fontSize = font
        return view.fitting(width)
    }

    private var styled: NSAttributedString {
        let font = Theme.saidFont(fontSize)
        let style = NSMutableParagraphStyle()
        let line = Theme.Terminal.line * font.pointSize / Theme.Terminal.size
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        let lift = (line - (font.ascender - font.descender)) / 2
        return NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: Theme.textNS, .paragraphStyle: style, .baselineOffset: lift])
    }

    func fitting(_ width: CGFloat) -> NSSize {
        let room = NSSize(width: width - 2 * Self.side, height: .greatestFiniteMagnitude)
        let size = styled.boundingRect(with: room, options: [.usesLineFragmentOrigin]).size
        return NSSize(width: size.width.rounded(.up) + 2 * Self.side, height: size.height.rounded(.up) + 2 * Self.top)
    }

    private var textHeight: CGFloat { fitting(bounds.width).height - 2 * Self.top }

    override func draw(_ rect: NSRect) {
        Theme.saidNS.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.said, yRadius: Theme.Radius.said).fill()
        styled.draw(
            with: bounds.insetBy(dx: Self.side, dy: (bounds.height - textHeight) / 2), options: [.usesLineFragmentOrigin])
    }
}
