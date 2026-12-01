import AppKit

/// Where the person's own lines are on the orchestrator's screen. Its program
/// draws them on a ground of their own with a mark at their start.
enum SaidLines {
    struct Item: Equatable {
        var rows: ClosedRange<Int>
        var text: String
    }

    /// `cell` is the character and whether it has a ground of its own.
    static func find(rows: Int, cell: (_ row: Int, _ column: Int) -> (character: Character, hasGround: Bool)?) -> [Item] {
        var found: [Item] = []
        var row = 0
        while row < rows {
            guard let first = cell(row, 0), first.hasGround, first.character == ">" || first.character == "❯" else {
                row += 1
                continue
            }
            let start = row
            var lines: [String] = []
            while row < rows, let head = cell(row, 0), head.hasGround, row == start || head.character == " " || head.character == "\0" {
                lines.append(line(row, cell))
                row += 1
            }
            while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
            let text = lines.joined(separator: "\n")
            if !text.isEmpty { found.append(Item(rows: start...(row - 1), text: text)) }
        }
        return found
    }

    private static func line(_ row: Int, _ cell: (Int, Int) -> (character: Character, hasGround: Bool)?) -> String {
        var text = ""
        var column = 2
        while let next = cell(row, column) {
            text.append(next.character == "\0" ? " " : next.character)
            column += 1
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

/// One thing the person said, as a soft pill.
final class SaidView: NSView {
    static let side: CGFloat = 11
    static let top: CGFloat = 5

    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var styled: NSAttributedString {
        let font = Theme.saidFont(Preferences.fontSize)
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

    override func draw(_ rect: NSRect) {
        Theme.saidNS.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.said, yRadius: Theme.Radius.said).fill()
        styled.draw(
            with: bounds.insetBy(dx: Self.side, dy: Self.top), options: [.usesLineFragmentOrigin])
    }
}
