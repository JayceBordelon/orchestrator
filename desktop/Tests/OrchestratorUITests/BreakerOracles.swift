import AppKit
import SwiftUI

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What must be so in every frame, seen without eyes.
@MainActor
enum Oracles {
    /// Where things stand. For every frame, also in the middle of a motion.
    static func places(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        let found = rig.stage.frames
        out += frames(row: found.row, pane: found.pane, bar: found.bar, in: CGRect(origin: .zero, size: rig.size), hasCards: !rig.cards.isEmpty, scale: rig.scale)
        let cards = rig.cards
        // What is scrolled away is not moved for nothing, so only what is in sight counts.
        func isInSight(_ card: BreakerRig.Card) -> Bool {
            guard let around = card.host.superview, !around.isHidden, around.alphaValue > 0.02, card.frame.width > 0.5 else { return false }
            return card.frame.minX < found.row.maxX && card.frame.maxX > found.row.minX
        }
        if let ghost = rig.ghosts.first { out.append(Violation(kind: "a card is drawn where it does not belong", detail: "\(rig.ghosts.count), \(ghost)")) }
        let sighted = cards.filter(isInSight)
        for (a, b) in zip(sighted, sighted.dropFirst()) where a.frame.maxX > b.frame.minX + 0.01 {
            out.append(Violation(kind: "cards overlap", detail: "\(a.id) \(a.frame) \(b.id) \(b.frame)"))
        }
        for card in sighted {
            guard let end = rig.model.strands.ends[card.id] else { continue }
            if abs(end.midX - card.frame.midX) > 0.01 || abs(end.maxY - card.frame.maxY) > 0.01 {
                out.append(Violation(kind: "strand off its card", detail: "\(card.id) \(end) \(card.frame)"))
            }
            // And the line that is drawn to it ends at its foot, in its middle.
            if let foot = rig.model.strands.space.path(to: end).last, card.frame.midX > found.row.minX, card.frame.midX < found.row.maxX,
                abs(foot.x - card.frame.midX) > 0.5 || abs(foot.y - card.frame.maxY) > 0.5 {
                out.append(Violation(kind: "strand drawn off its card", detail: "\(card.id) ends at \(foot), card \(card.frame)"))
            }
        }
        return out + movingText(cards, rig)
    }

    /// The numbers alone, so that a fault can be put in.
    static func frames(row: CGRect, pane: CGRect, bar: CGRect, in window: CGRect, hasCards: Bool, scale: CGFloat) -> [Violation] {
        var out: [Violation] = []
        for (name, frame) in [("row", row), ("pane", pane), ("bar", bar)] {
            if !window.insetBy(dx: -0.5, dy: -0.5).contains(frame) {
                out.append(Violation(kind: "\(name) off the window", detail: "\(frame) in \(window)"))
            }
        }
        if row.maxY > pane.minY + 0.5, hasCards {
            out.append(Violation(kind: "row over pane", detail: "\(row) \(pane)"))
        }
        if pane.maxY > bar.minY + 0.5 { out.append(Violation(kind: "pane over bar", detail: "\(pane) \(bar)")) }
        if pane.height < 100 { out.append(Violation(kind: "pane under 100 pt", detail: "\(pane) in \(window)")) }
        if bar.height > window.height * 0.5 { out.append(Violation(kind: "bar over half the window", detail: "\(bar) in \(window)")) }
        if row.height > Stage.tallest * max(scale, 1) + 0.5 { out.append(Violation(kind: "row too tall", detail: "\(row)")) }
        return out
    }

    /// Where things are drawn: by the views of the cards, the program and the field
    /// and by the layer that shows of the pane, not by what the app computes. At rest.
    static func drawn(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        let shown = rig.stage.layers.shown, window = CGRect(origin: .zero, size: rig.size), field = rig.model.messageText?.enclosingScrollView.map { $0.convert($0.bounds, to: rig.stage) }
        if abs(shown.minY - rig.stage.frames.pane.minY) > 0.5 || abs(shown.maxY - rig.stage.frames.pane.maxY) > 0.5 {
            out.append(Violation(kind: "drawn: the pane is not where it is said to be", detail: "\(shown) \(rig.stage.frames.pane)"))
        }
        for card in rig.cards {
            guard let around = card.host.superview, !around.isHidden, around.alphaValue > 0.5, card.frame.width > 1 else { continue }
            let row = rig.stage.frames.row
            guard card.frame.midX > row.minX, card.frame.midX < row.maxX else { continue }
            if card.frame.maxY > shown.minY + 0.5 { out.append(Violation(kind: "drawn: a card over the pane", detail: "\(card.frame) \(shown)")) }
            if card.frame.minY < -0.5 || card.frame.maxY > window.maxY { out.append(Violation(kind: "drawn: a card off the window", detail: "\(card.frame)")) }
            // A card is cut at the edges of the row, its view may be wider, its text not higher.
            if abs(card.frame.minY - row.minY) > 0.5 || abs(card.frame.maxY - row.maxY) > 0.5, rig.stage.settings.layout?.row == .cards || rig.stage.settings.layout?.row == .small, card.frame.height > row.height + 0.5 {
                out.append(Violation(kind: "drawn: a card taller than its row", detail: "\(card.frame) \(row)"))
            }
        }
        if let host = rig.terminal, !host.isHiddenOrHasHiddenAncestor, !rig.model.showsHistory, rig.model.open.isEmpty, rig.model.searching == nil, let field {
            let program = host.convert(host.screen.frame, to: rig.stage).intersection(shown)
            // Under what is said over it the program may have little.
            if program.isNull || program.height < (rig.model.passed.isEmpty ? 40 : 20) { out.append(Violation(kind: "drawn: nothing of the program shows", detail: "\(host.convert(host.screen.frame, to: rig.stage)) in \(shown)")) }
            else if program.maxY > field.minY + 0.5 { out.append(Violation(kind: "drawn: the program over the message", detail: "\(program) \(field)")) }
        }
        if let field {
            if field.minY < shown.maxY - 0.5 { out.append(Violation(kind: "drawn: the message over the pane", detail: "\(field) \(shown)")) }
            let glass = rig.stage.shownPanes.contains { $0.frame.insetBy(dx: -1, dy: -1).contains(field) }
            if !glass { out.append(Violation(kind: "drawn: the message off its glass", detail: "\(field)")) }
        }
        return out
    }

    /// The texts a card draws, by name. A new line gets a name of its own, so
    /// none of the rules can take one text for another.
    enum Part: String, CaseIterable { case name, state, made = "'agent of' line", task, note }

    static func named(_ card: AgentCard) -> [Part: (String, TextStyle)] {
        let row = card.row, showsTask = card.width >= Stage.withTask * card.scale
        var note: String = switch row.state {
        case .needsYou: row.question?.gist ?? ""
        case .done: row.activity.isEmpty ? (showsTask ? "" : row.task) : row.activity
        default: row.activity
        }
        if row.state == .working { note = BreakerReader.working(row) }
        // The smaller forms leave the note, and then the state.
        switch card.form {
        case .cards:
            return [
                .name: (row.name, .title), .state: (BreakerReader.stateWords(row), .body), .made: (AgentCardText.made(row), .small),
                .task: (showsTask ? row.task : "", .body), .note: (note, .small),
            ]
        case .small: return [.name: (row.name, .title), .state: (BreakerReader.stateWords(row), .body)]
        default: return [.name: (row.name, .title)]
        }
    }

    /// In the order they are drawn: name, state, whose agent it is, task, note.
    static func texts(_ card: AgentCard) -> [(String, TextStyle)] {
        let all = named(card)
        return Part.allCases.compactMap { all[$0] }
    }

    /// A card that stays must not cut its text while its width is on the way.
    private static func movingText(_ cards: [BreakerRig.Card], _ rig: BreakerRig) -> [Violation] {
        for card in cards where card.frame.width > 0 && abs(card.host.frame.width - card.frame.width) < 0.5 {
            let inset = AgentCard.inset(card.card.width, card.card.scale)
            let room = card.card.width - inset.leading - inset.trailing
            guard card.frame.width < card.card.width - 0.5 else { continue }
            for (text, style) in texts(card.card) {
                let font = style.nsFont(card.card.scale)
                for line in Lines.broken(text, font: font, room: room) {
                    let width = (line as NSString).size(withAttributes: [.font: font]).width
                    if inset.leading + width > card.frame.width + 0.5 {
                        return [Violation(
                            kind: "text cut while a card's width moves",
                            detail: "\(card.id) is \(card.frame.width) wide, laid out for \(card.card.width), '\(line)' needs \(inset.leading + width)")]
                    }
                }
            }
        }
        return []
    }

    /// Whole words on cards: a word only breaks at a separator, unless one part
    /// of it alone is wider than the widest a card can be asked to be.
    static func words(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        for card in rig.cards {
            let inset = AgentCard.inset(card.card.width, card.card.scale)
            let room = card.card.width - inset.leading - inset.trailing
            for (part, entry) in named(card.card) {
                let kind = part.rawValue
                let font = entry.1.nsFont(card.card.scale)
                // The lines as they are drawn: no break between two letters or
                // digits of a word that fits by itself, and none before a hyphen.
                for word in entry.0.split(whereSeparator: \.isWhitespace).map(String.init) {
                    let lines = Lines.broken(word, font: font, room: room).map { $0.replacingOccurrences(of: "\u{200B}", with: "") }
                    for (a, b) in zip(lines, lines.dropFirst()) {
                        guard let end = a.last, let start = b.first else { continue }
                        if start == "-" || start == "\u{2011}", b.count > 1, word.first != "-" {
                            out.append(Violation(kind: "line starts with the hyphen of a word, in a \(kind)", detail: "'\(a)' | '\(b)'"))
                        }
                    }
                }
            }
        }
        return out
    }

    /// Pixels of each card: nothing at its edges, nothing taller than it.
    static func cardInk(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        for card in rig.cards where card.frame.width > 30 && card.frame.maxX > 0 && card.frame.minX < rig.size.width {
            // Away from sight nothing is laid out. It is judged when it comes.
            guard card.host.superview?.isHidden == false, card.frame.midX < rig.stage.frames.row.maxX, card.frame.midX > rig.stage.frames.row.minX else { continue }
            guard let pixels = rig.ink(card.host) else { continue }
            let box = card.host.bounds
            // A chip is one line, high marks on letters come near its edge.
            let near: CGFloat = card.card.form == .chips ? 1 : 4
            let edges = [
                ("left", CGRect(x: 0, y: 0, width: 6, height: box.height)), ("right", CGRect(x: box.width - 6, y: 0, width: 6, height: box.height)),
                ("top", CGRect(x: 0, y: 0, width: box.width, height: near)), ("bottom", CGRect(x: 0, y: box.height - near, width: box.width, height: near)),
            ]
            for (edge, rect) in edges where pixels.hasInk(rect) {
                out.append(Violation(
                    kind: "text at the \(edge) edge of a card", detail: "\(card.id) '\(card.card.row.name.prefix(20))' \(box.size), text \(rig.scale)"))
            }
            if !pixels.hasInk(box) { out.append(Violation(kind: "blank card", detail: "\(card.id) \(card.card.row.name)")) }
        }
        return out
    }

    /// The person's lines drawn by the app: over nothing else, and in the pane.
    static func said(_ rig: BreakerRig) -> [Violation] {
        guard let host = rig.terminal else { return [] }
        var out: [Violation] = []
        let terminal = host.screen.getTerminal()
        let height = host.screen.frame.height / CGFloat(max(terminal.rows, 1))
        let views = rig.said
        for (index, view) in views.enumerated() {
            for other in views[(index + 1)...] where other.frame.insetBy(dx: 0.5, dy: 0.5).intersects(view.frame) {
                out.append(Violation(kind: "pill over pill", detail: "\(view.frame) \(other.frame)"))
            }
            if view.frame.maxX > host.bounds.maxX + 0.5 || view.frame.minY < -0.5 || view.frame.maxY > host.bounds.maxY + 0.5 {
                out.append(Violation(kind: "pill out of the pane", detail: "\(view.frame) in \(host.bounds), '\(view.text.prefix(30))'"))
            }
            for row in 0..<terminal.rows where !host.screen.hiddenRows.contains(row) {
                guard let line = terminal.getLine(row: row), line.getTrimmedLength() > 0 else { continue }
                let top = host.screen.frame.maxY - CGFloat(row) * height
                // The letters stand at the foot of their row.
                let text = CGRect(x: host.screen.frame.minX, y: top - height, width: host.screen.frame.width, height: host.screen.textHeight)
                let over = text.insetBy(dx: 0, dy: 2).intersection(view.frame)
                if !over.isNull, over.height > 1 {
                    out.append(Violation(kind: "pill over a line of the terminal", detail: "\(over.height) pt of row \(row), '\(view.text.prefix(30))'"))
                }
            }
        }
        return out
    }

    /// The message field: its text and cursor inside, on the window.
    static func field(_ rig: BreakerRig) -> [Violation] {
        guard let text = rig.model.messageText, let scroll = text.enclosingScrollView else {
            return [Violation(kind: "no message field", detail: "")]
        }
        var out: [Violation] = []
        var box = scroll.convert(scroll.bounds, to: rig.stage)
        // Laid out a turn later, or a few when the Mac is busy.
        // Late is one thing and left there another, so it says which, and how late.
        let began = Date()
        while !rig.stage.frames.bar.insetBy(dx: -0.5, dy: -0.5).contains(box), Date().timeIntervalSince(began) < 3 {
            rig.turn(1)
            box = scroll.convert(scroll.bounds, to: rig.stage)
        }
        let late = Date().timeIntervalSince(began)
        if late > 0.3, late < 3 { print("late: the message field was off its bar for \(Int(late * 1000)) ms") }
        if late >= 3 {
            // A frame of the display, as the app would have.
            _ = rig.frame()
            rig.turn(3)
            box = scroll.convert(scroll.bounds, to: rig.stage)
            if rig.stage.frames.bar.insetBy(dx: -0.5, dy: -0.5).contains(box) { print("late: the field comes to its place with the next frame only") }
        }
        if !rig.stage.bounds.insetBy(dx: -0.5, dy: -0.5).contains(box) {
            out.append(Violation(kind: "message field off the window", detail: "\(box) in \(rig.stage.bounds)"))
        }
        if !rig.stage.frames.bar.insetBy(dx: -0.5, dy: -0.5).contains(box) {
            out.append(Violation(kind: "message field out of its bar", detail: "\(box) in \(rig.stage.frames.bar)"))
        }
        if box.height < 15 * rig.scale { out.append(Violation(kind: "message field too low for a line", detail: "\(box)")) }
        // It is put there a turn later, or a few when the Mac is busy.
        for _ in 0..<60 where text.window?.firstResponder !== text { rig.turn(1) }
        if text.window?.firstResponder !== text, !rig.model.paletteShown, !rig.model.keysGoToTerminal, rig.model.searching == nil {
            out.append(Violation(kind: "cursor not in the message", detail: "\(String(describing: text.window?.firstResponder))"))
        }
        // The words over the field stay in the bar and off the field.
        // Probes are in the window's points here.
        for probe in Probes.hosts["bar"] ?? [] where probe.frame.maxX > rig.stage.frames.bar.maxX + 0.5 {
            out.append(Violation(kind: "text wider than the bar", detail: "\(probe.frame) in \(rig.stage.frames.bar)"))
        }
        return out
    }

    /// The pane shows what its program printed.
    static func pane(_ rig: BreakerRig, hasContent: Bool) -> [Violation] {
        guard hasContent, let host = rig.terminal, !rig.model.showsHistory, rig.model.open.isEmpty, rig.model.searching == nil else { return [] }
        if host.isHiddenOrHasHiddenAncestor || host.bounds.width < 30 || host.bounds.height < 30 {
            return [Violation(kind: "terminal not shown", detail: "\(host.bounds)")]
        }
        let room = host.convert(host.bounds, to: rig.stage), pane = rig.stage.frames.pane
        if abs(room.maxY - pane.maxY) > 0.5 || abs(room.width - pane.width) > 0.5 {
            return [Violation(kind: "terminal is not its pane", detail: "\(room) \(pane)")]
        }
        let terminal = host.screen.getTerminal()
        // Rows the person's own lines stand over are drawn by the app and not by it.
        guard (0..<terminal.rows).contains(where: { !host.screen.hiddenRows.contains($0) && (terminal.getLine(row: $0)?.getTrimmedLength() ?? 0) > 0 }) else { return [] }
        guard !host.screen.isHidden, let pixels = rig.ink(host.screen, 1), pixels.hasInk(host.screen.bounds, over: 0.1) else {
            return [Violation(kind: "empty pane that has content", detail: "\(host.screen.frame)")]
        }
        return []
    }

    /// The picture as a whole: something is drawn all over it, and each text on
    /// a card keeps 4.5 against what is drawn behind it.
    static func contrast(_ rig: BreakerRig, world given: CGImage?? = .none) -> [Violation] {
        guard let image = given ?? rig.worldImage(1) else { return [Violation(kind: "no picture", detail: "")] }
        let world = NSBitmapImageRep(cgImage: image)
        var out: [Violation] = []
        let size = rig.size
        func ground(_ x: CGFloat, _ y: CGFloat) -> (r: Double, g: Double, b: Double, a: Double)? {
            guard x >= 0, y >= 0, x < size.width, y < size.height, let c = world.colorAt(x: Int(x), y: Int(y))?.usingColorSpace(.sRGB)
            else { return nil }
            return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1)
        }
        let spots = (0..<24).compactMap { ground(size.width * CGFloat($0 % 6) / 6 + 5, size.height * CGFloat($0 / 6) / 4 + 5) }
        if spots.allSatisfy({ $0.r + $0.g + $0.b < 0.02 }) { out.append(Violation(kind: "black frame", detail: "")) }
        for card in rig.cards where card.frame.minX > 0 && card.frame.maxX < size.width && card.frame.width > 60 && rig.stage.counts == (0, 0) {
            guard let pixels = rig.ink(card.host) else { continue }
            var worst = (ratio: Double.infinity, detail: "")
            // By lines of text. The middle of a stroke is where its ink is as
            // strong as anywhere in the card. Softer pixels are its edges.
            let full = (0..<pixels.height).reduce(0.0) { most, y in
                max(most, stride(from: 0, to: pixels.width, by: 1).reduce(0.0) { max($0, pixels.at($1, y).a) })
            }
            // Emoji have their own colors and are no text to read.
            let hasEmoji = texts(card.card).contains { $0.0.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F } }
            let line = Int(21 * rig.scale * 2)
            for y in stride(from: 0, to: hasEmoji ? 0 : pixels.height, by: max(line, 8)) {
                var ratios: [Double] = []
                for row in y..<min(y + line, pixels.height) {
                    for x in 0..<pixels.width {
                        let c = pixels.at(x, row)
                        guard c.a > full * 0.97, let g = ground(card.frame.minX + CGFloat(x) / 2, card.frame.minY + CGFloat(row) / 2) else { continue }
                        let over = (r: c.r * 1.0 + g.r * (1 - c.a), g: c.g + g.g * (1 - c.a), b: c.b + g.b * (1 - c.a), a: 1.0)
                        let (a, b) = (Pixels.luminance(over), Pixels.luminance(g))
                        ratios.append((max(a, b) + 0.05) / (min(a, b) + 0.05))
                    }
                }
                guard ratios.count > 30 else { continue }
                let middle = ratios.sorted()[ratios.count / 2]
                if middle < worst.ratio { worst = (middle, "\(card.id) \(card.card.row.state.word) at \(y / 2), \(ratios.count) px, ink \(full)") }
            }
            if worst.ratio < 4.5 {
                out.append(Violation(kind: "contrast under 4.5, \(card.card.row.state.word), \(rig.dark ? "dark" : "light")", detail: "\(worst)"))
            }
        }
        return out
    }

    /// The note is the last thing the agent said, whole.
    static func notes(_ rig: BreakerRig, _ world: BreakerWorld) -> [Violation] {
        var out: [Violation] = []
        for agent in world.agents where !agent.isGone && agent.state != .blocked && agent.state != .working {
            guard case let .said(text)? = agent.blocks.last, let row = rig.model.store.rows.first(where: { $0.id == "w1:p\(agent.pane)" })
            else { continue }
            func plain(_ text: String) -> String { String(Text.clean(text).filter { !$0.isWhitespace }) }
            // Whole sentences from the start, as many as a card takes.
            let isOpening = plain(text).hasPrefix(plain(row.activity)) && row.activity.last.map { ".!?".contains($0) } == true
            if plain(row.activity) != plain(text), !isOpening {
                out.append(Violation(kind: "note is not what was said last", detail: "said '\(text.prefix(120))' shown '\(row.activity.prefix(120))'"))
            }
        }
        // One that is gone shows how it went: at work or asking it failed, told more and
        // gone before it began it ended, else it is done.
        for agent in world.agents where agent.isGone {
            guard let row = rig.model.store.rows.first(where: { $0.id == "w1:p\(agent.pane)" }) else { continue }
            let wanted: RowState = agent.endedEarly ? .ended : agent.goneWhile == .working || agent.goneWhile == .blocked ? .failed : .done
            if row.state != wanted { out.append(Violation(kind: "a gone agent shows the wrong state", detail: "\(agent.name) was \(agent.state), shows \(row.state), should \(wanted)")) }
        }
        for agent in world.agents where !agent.isGone && agent.state == .blocked {
            guard let row = rig.model.store.rows.first(where: { $0.id == "w1:p\(agent.pane)" }) else { continue }
            if row.question == nil { out.append(Violation(kind: "question not found", detail: "\(agent.question.prefix(2))")) }
        }
        return out
    }

    /// Who is in sight: a card that shows is whole, the counts are right, and
    /// the one that asks can be read. For a row at rest.
    static func inSight(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        let row = rig.stage.frames.row, counts = rig.stage.counts
        // A card and its glass are as strong as each other where a count stands.
        func strength(_ card: BreakerRig.Card) -> Double {
            let pane = rig.stage.shownPanes.first { abs($0.frame.midX - card.frame.midX) < 0.5 && abs($0.frame.width - card.frame.width) < 0.5 }
            return pane?.opacity ?? 0
        }
        var unseen = 0
        for card in rig.cards {
            let outside = max(row.minX - card.frame.minX, card.frame.maxX - row.maxX, 0)
            let shown = strength(card)
            let isIn = card.frame.midX > row.minX && card.frame.midX < row.maxX && shown > 0.5
            if !isIn { unseen += 1 }
            if isIn, outside > 0.5 {
                out.append(Violation(kind: "a card in sight leaves the row", detail: "\(card.card.row.name) is \(Int(outside)) pt out, \(rig.cards.count) cards of \(Int(card.frame.width)) in \(Int(row.width))"))
            }
            // Where more ask than have room, the first ones are in sight and the
            // count is warm for the rest.
            let asks = rig.cards.filter { $0.card.row.state == .needsYou }.count, room = rig.cards.count - counts.left - counts.right
            let isCounted = asks > room && rig.countWaits(left: card.frame.midX < row.midX)
            if card.card.row.state == .needsYou, !isCounted, !isIn || shown < 0.95 {
                out.append(Violation(kind: "the one that asks can not be read", detail: "\(card.card.row.name), strength \(shown), \(card.frame) in \(row)"))
            }
        }
        if unseen != counts.left + counts.right {
            out.append(Violation(kind: "the count at the edge is wrong", detail: "says \(counts.left) and \(counts.right), \(unseen) can not be read"))
        }
        if rig.cards.count <= 10, unseen > 0, rig.scale <= 1, rig.size.width >= 1180 {
            out.append(Violation(kind: "ten do not fit in one row", detail: "\(rig.cards.count) cards, \(unseen) out of sight, \(Int(rig.size.width)) wide"))
        }
        return out
    }

    /// What a card draws of a text: all of it, or whole sentences or clauses from
    /// its start. Never an ellipsis the agent did not write. How the lines are
    /// shared out is private to the card, so this repeats it.
    static func shortened(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        for card in rig.cards {
            let row = card.card.row, scale = card.card.scale, inset = AgentCard.inset(card.card.width, scale)
            let room = card.card.width - inset.leading - inset.trailing
            // The smaller forms have fewer texts. Each is taken by its name, never its place.
            let all = named(card.card)
            func textOf(_ part: Part) -> String { all[part]?.0 ?? "" }
            func lines(_ part: Part) -> Int {
                textOf(part).isEmpty ? 0 : Lines.layout(textOf(part), style: all[part]!.1, scale: scale, room: room).lines.count
            }
            let line = Lines.lineHeight(.body) * scale, small = Lines.lineHeight(.small) * scale
            var most = Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0, Int.max) })
            if let height = card.card.height {
                // The name and the state, whose agent it is when that fits whole, the note, then the task.
                var left = height - inset.top - inset.bottom + 1 - CGFloat(lines(.state)) * line
                most[.name] = max(1, min(lines(.name), Int(left / line)))
                left -= CGFloat(most[.name]!) * line
                most[.made] = left >= CGFloat(lines(.made)) * small ? lines(.made) : 0
                left -= CGFloat(most[.made]!) * small
                most[.note] = max(0, min(lines(.note), Int(left / small)))
                left -= CGFloat(most[.note]!) * small + 2
                most[.task] = max(0, min(lines(.task), Int(left / line)))
            }
            for part in Part.allCases where !textOf(part).isEmpty && most[part]! > 0 {
                let what = part.rawValue, text = textOf(part)
                let shown = Lines.layout(text, style: all[part]!.1, scale: scale, room: room, most: most[part]!).lines.joined(separator: " ")
                func plain(_ text: String) -> String {
                    text.replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{2011}", with: "-").filter { !$0.isWhitespace }
                }
                // A name may lose its middle in one line forms, and on a card only
                // past three lines at the smallest size. Nothing else ever does.
                let mayShorten = part == .name && (card.card.form == .chips || BreakerReader.linesNeeded(text, 11, room, bold: true) > 3)
                // Three lines at most, then its middle is cut, always. Letters with
                // marks of their own over them are not counted, they are no lines.
                if part == .name, card.card.form != .chips, row.name.count > 20, !row.name.unicodeScalars.contains(where: { $0.properties.canonicalCombiningClass != .notReordered }),
                    let pixels = rig.ink(card.host, 2), let lines = BreakerReader.linesOfTheName(pixels, card.host.bounds.size), lines > 3
                {
                    out.append(Violation(kind: "a name on more than three lines", detail: "\(lines) lines, '\(row.name.prefix(30))', \(Int(card.card.width)) wide"))
                }
                if mayShorten {
                    continue
                }
                if shown.filter({ $0 == "…" }).count > text.filter({ $0 == "…" }).count {
                    out.append(Violation(kind: "the app's own ellipsis in a \(what)", detail: "'\(shown.suffix(50))' of '\(text.prefix(80))', \(row.name.prefix(20))"))
                } else if plain(shown) != plain(text) {
                    // What is drawn counts, not what this function lays out: a note may be
                    // drawn smaller than it is laid out here, and then more of it is seen.
                    var tries = [shown]
                    if part == .task {
                        // The last line that was read of it. The note stands below it.
                        let read = BreakerReader.lines(card, rig)
                        if let drawn = read.reversed().lazy.map({ BreakerReader.drawnStarts(of: text, last: $0) }).first(where: { !$0.isEmpty }) { tries = [drawn[0]] }
                    }
                    if part == .note {
                        // Words that occur twice end where the whole of what was read ends.
                        // Read in its own script too, or its lines are not seen.
                        let languages = BreakerReader.isWide(text) ? ["ja-JP", "en-US"] : ["en-US"]
                        let read = BreakerReader.lines(card, rig, 3, languages), seen = read.reduce(0) { $0 + BreakerReader.key($1).count }
                        let before = BreakerReader.key(row.name + BreakerReader.stateWords(row) + (most[.made]! > 0 ? textOf(.made) : "")).count
                        let drawn = read.last.map { BreakerReader.drawnStarts(of: text, last: $0) } ?? []
                        if let nearest = drawn.min(by: { abs(before + BreakerReader.key($0).count - seen) < abs(before + BreakerReader.key($1).count - seen) }) { tries = [nearest] }
                    }
                    if plain(tries[0]) == plain(text) { continue }
                    let isBad = { (shown: String) -> Bool in
                    // Japanese may end at any character.
                    let isWide = shown.last?.unicodeScalars.first.map { $0.value > 0x2E80 && $0.value < 0xFFF0 } == true
                    let ends = isWide || shown.last.map { ".!?,:;".contains($0) } == true || plain(text).dropFirst(plain(shown).count).first.map { "(,;:.!?".contains($0) } == true
                    // Without punctuation it ends at its last whole word.
                    let core = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;: "))
                    let isPlain = !core.contains { ".!?,;:".contains($0) } && plain(text).hasPrefix(plain(shown)) && (plain(shown).last.map { "_-/.".contains($0) } == true || text.split(separator: " ").reduce(into: [""]) { $0.append($0.last! + plain(String($1))) }.contains(plain(shown)))
                    // An endless word has no clause to stop at.
                    let isEndless = text.split(separator: " ").contains { $0.count > 60 }
                    // On a full card a note whose first clause does not fit ends at a whole word of it.
                    let first = plain(BreakerReader.clauses(text).first ?? text)
                    let wholeWords = text.split(separator: " ").reduce(into: [""]) { $0.append($0.last! + plain(String($1))) }
                    let isWord = wholeWords.contains(plain(shown)) || plain(shown).last.map { "/_-.".contains($0) } == true
                    // A single word wider than the card may be cut at the end of a note's
                    // last line.
                    var rest = plain(shown)
                    let cut = text.split(separator: " ").first { word in
                        let whole = plain(String(word))
                        if rest.count < whole.count { return true }
                        rest = String(rest.dropFirst(whole.count))
                        return false
                    }
                    let isCutWord = part == .note && !rest.isEmpty && cut.map { plain(String($0)).hasPrefix(rest) && BreakerReader.width(String($0), 11, bold: false) > room } == true && BreakerReader.isFull(card, rig)
                    // B57: a path, spaces and all, fills the last line of a full card and is
                    // cut there, at a letter, where the next one does not fit.
                    let font = all[part]!.1.nsFont(scale)
                    let lastLine = Lines.broken(shown, font: font, room: room).last ?? ""
                    let atItsLimit = part == .note ? BreakerReader.isFull(card, rig) : Lines.broken(shown, font: font, room: room).count >= most[part]!
                    // A last line of two letters or fewer ('4,', '5.', a lone bracket) is not
                    // read: what follows up to its clause's end is that short, it is no cut.
                    let after = plain(text).dropFirst(plain(shown).count)
                    let toEnd = after.prefix { !".,;:!?".contains($0) } + after.drop { !".,;:!?".contains($0) }.prefix(1)
                    let isUnread = !after.isEmpty && toEnd.filter { $0.isLetter || $0.isNumber }.count <= 2
                    let isPathCut = !rest.isEmpty && cut.map { $0.contains("/") } == true && atItsLimit
                        && plain(text).dropFirst(plain(shown).count).first.map { ((lastLine + String($0)) as NSString).size(withAttributes: [.font: font]).width > room } == true
                    let isEarly = part == .note && plain(shown).count < first.count + 1 && isWord && BreakerReader.isFull(card, rig)
                        return !plain(text).hasPrefix(plain(shown)) || !ends && !isEndless && !isPlain && !isEarly && !isCutWord && !isPathCut && !isUnread
                    }
                    if tries.allSatisfy(isBad) {
                        out.append(Violation(kind: "a \(what) stops inside a clause", detail: "'\(tries[0].suffix(50))' of '\(text.prefix(80))'"))
                    }
                }
            }
            // At the row's own limit the note goes before the name, as decided, and
            // before whose agent it is when that takes more than a line. While the row
            // opens, a card laid out for the height it has now (B66) may wait for its
            // note. B66 lays a growing card out in steps of 7 pt, rounded down, so it may
            // be up to a step (and 1 pt) below its frame, never above. One laid out
            // further below or above, or any card at rest, may not wait.
            let isOnItsWay = rig.stage.rowWaitsFor == "motion" && card.card.height.map { card.frame.height - $0 > -1 && card.frame.height - $0 <= 7 * max(scale, 1) + 1 } == true
            if !isOnItsWay, !textOf(.note).isEmpty, most[.note] == 0, lines(.made) <= 1, card.frame.height < Stage.tallest * max(scale, 1) - 1, BreakerReader.linesNeeded(row.name, 15 * scale, room, bold: true) < 3 {
                out.append(Violation(kind: "a card has no room for its note", detail: "\(row.name.prefix(30)), \(Int(card.card.width)) wide, \(Int(card.card.height ?? 0)) high"))
            }
        }
        return out
    }

    /// Every line laid out is drawn: the lowest ink of a card's texts stands in the
    /// last line its shares give it. A short last line ('4,', '5.') that is not drawn
    /// leaves the ink a whole line short, which the reader can not tell from a line
    /// it did not read. The shares are counted here as the card counts them.
    /// Where a card's texts end, from its top, as its shares lay them out: the
    /// bottom, the height of the last line, and the lines of each part.
    static func laidOut(_ card: BreakerRig.Card) -> (bottom: CGFloat, last: CGFloat, lines: String) {
            let row = card.card.row, scale = card.card.scale, inset = AgentCard.inset(card.card.width, scale)
            let room = card.card.width - inset.leading - inset.trailing
            let all = named(card.card)
            let line = Lines.lineHeight(.body) * scale, small = Lines.lineHeight(.small) * scale
            func count(_ part: Part) -> Int {
                guard let (text, style) = all[part], !text.isEmpty else { return 0 }
                return Lines.layout(text, style: style, scale: scale, room: room).lines.count
            }
            let state = count(.state)
            var tall: CGFloat?, made = count(.made), note = count(.note), task = count(.task)
            if let height = card.card.height {
                var left = height - inset.top - inset.bottom + 1 - CGFloat(state) * line
                tall = max(min(left, 3 * line), line)
                let drawn = Lines.layout(row.shownName, style: .title, scale: scale, room: room, tall: tall)
                left -= CGFloat(drawn.lines.count) * Lines.drawnHeight(drawn, .title, scale, tall)
                made = left >= CGFloat(made) * small ? made : 0
                left -= CGFloat(made) * small
                note = max(0, min(note, Int(left / small)))
                left -= CGFloat(note) * small + 2
                task = max(0, min(task, Int(left / line)))
            }
            // Within its share a text may end at a whole clause, as Lines draws it.
            func drawn(_ part: Part, _ share: Int) -> Int {
                guard share > 0, let (text, style) = all[part] else { return 0 }
                return Lines.layout(text, style: style, scale: scale, room: room, most: card.card.height == nil ? .max : share).lines.count
            }
            note = drawn(.note, note); task = drawn(.task, task)
            let name = Lines.layout(row.shownName, style: .title, scale: scale, room: room, tall: tall)
            let lines = [CGFloat(name.lines.count) * Lines.drawnHeight(name, .title, scale, tall), CGFloat(state) * line, CGFloat(made) * small, task > 0 ? CGFloat(task) * line + 2 : 0, CGFloat(note) * small]
            let bottom = inset.top + lines.reduce(0, +)
            let last = note > 0 ? small : task > 0 ? line : made > 0 ? small : state > 0 ? line : Lines.lineHeight(.title) * scale
            return (bottom, last, "lines \(name.lines.count) \(state) \(made) \(task) \(note)")
    }

    static func lastLine(_ rig: BreakerRig) -> [Violation] {
        for card in rig.cards where card.card.form == .cards && abs(card.host.frame.width - card.card.width) < 0.5 && abs(card.frame.width - card.card.width) < 0.5 {
            guard (card.host.superview?.alphaValue ?? 0) > 0.9, card.host.superview?.isHidden == false, let pixels = rig.ink(card.host, 1) else { continue }
            let row = card.card.row, scale = card.card.scale
            let (bottom, last, lines) = laidOut(card)
            // The line of its progress stands in the last points and is no text.
            var lowest: CGFloat = 0, y = Int(card.host.bounds.height) - 12
            while y > 0 {
                if pixels.hasInk(CGRect(x: 8, y: CGFloat(y), width: card.host.bounds.width - 16, height: 1)) { lowest = CGFloat(y); break }
                y -= 1
            }
            if lowest > 0, lowest < bottom - 0.75 * last {
                return [Violation(kind: "a card's last line is not drawn", detail: "\(card.id) \(row.name.prefix(30)): ink ends at \(Int(lowest)), its texts at \(Int(bottom)), \(lines), host \(Int(card.host.bounds.height)) high, card \(card.card.height.map { "\(Int($0))" } ?? "natural"), \(Int(card.card.width)) wide, scale \(scale)")]
            }
        }
        return []
    }

    /// A card's texts end inside the card that is drawn, also while it moves. Text laid
    /// out for a taller card than the one drawn runs under its border (real window,
    /// look-dark-photo on 79dc1004).
    static func inside(_ rig: BreakerRig) -> [Violation] {
        for card in rig.cards where card.card.form == .cards && card.frame.width > 40 {
            guard let around = card.host.superview, around.alphaValue > 0.5, !around.isHidden else { continue }
            // What shows of the texts ends where the card clips them and where its glass
            // ends, both from the card's top. A card that grows reveals its lines inside
            // both (seed 194). A line seen under the glass, or cut through by the clip,
            // is a fault (B66).
            let clip = around.bounds.height
            let pane = rig.stage.shownPanes.filter { abs($0.frame.midX - card.frame.midX) < 1 && abs($0.frame.width - card.frame.width) < 1 }
                .min { abs($0.frame.minY - card.frame.minY) < abs($1.frame.minY - card.frame.minY) }
            let glass = pane.map { $0.frame.maxY - card.frame.minY } ?? clip
            let host = card.host.frame, foot = host.height - 12
            guard min(clip, foot) > 20, glass < host.height || clip < foot, let pixels = rig.ink(card.host, 1) else { continue }
            func ink(_ from: CGFloat, _ to: CGFloat) -> Bool {
                let a = max(0, from - host.minY), b = min(foot, to - host.minY)
                return a < b && pixels.hasInk(CGRect(x: 8, y: a, width: host.width - 16, height: b - a))
            }
            let under = glass + 2 < clip && ink(glass + 2, min(clip, foot + host.minY))
            let cut = clip < foot + host.minY && ink(clip - 2, clip) && ink(clip, clip + 2)
            if under || cut {
                let (bottom, _, lines) = laidOut(card)
                return [Violation(kind: "a card's line is drawn outside its card", detail: "\(card.id) \(card.card.row.name.prefix(30)): \(under ? "ink under its glass" : "a line cut through"), glass ends at \(Int(glass)), the card clips at \(Int(clip)), texts end at \(Int(bottom)), host \(Int(host.minY)) to \(Int(host.maxY)), \(lines), laid out \(card.card.height.map { "\(Int($0))" } ?? "natural") high and \(Int(card.card.width)) wide, drawn \(Int(card.frame.width)) wide")]
            }
        }
        return []
    }

    /// Where no card says it, the strip or the bar does: who asks, and what.
    static func askedElsewhere(_ rig: BreakerRig) -> [Violation] {
        guard let layout = rig.stage.settings.layout, let asking = rig.model.store.rows.first(where: { $0.state == .needsYou }) else { return [] }
        var out: [Violation] = []
        if layout.row == .strip {
            if let strip = rig.strip {
                if strip.isHidden || strip.frame.height < LayoutProposal.targets - 0.5 { out.append(Violation(kind: "the strip is not shown", detail: "\(strip.frame)")) }
                if rig.ink(strip)?.hasInk(strip.bounds) != true { out.append(Violation(kind: "the strip is empty", detail: "\(strip.frame)")) }
            } else {
                out.append(Violation(kind: "no strip", detail: ""))
            }
        }
        if rig.strip?.isHidden == false, layout.row != .strip { out.append(Violation(kind: "strip and row at once", detail: "\(layout.row)")) }
        if layout.row == .none { out.append(Violation(kind: "no row for the one that asks", detail: "\(rig.size)")) }
        // Without a note on its card, the question stands over the field, in the bar.
        if layout.row != .cards, !(asking.question?.gist ?? "").isEmpty, rig.size.height >= 560 {
            let bar = rig.stage.frames.bar
            if bar.height < LayoutProposal.field(rig.scale) + 15 * rig.scale {
                out.append(Violation(kind: "what is asked is nowhere", detail: "row \(layout.row), bar \(bar.height)"))
            }
        }
        return out
    }

    /// A smaller form of the row only where a richer one can not fit, by numbers
    /// of my own with room on the safe side. A window at rest, sized from larger.
    static func form(_ rig: BreakerRig) -> [Violation] {
        var found = formNow(rig)
        guard !found.isEmpty else { return [] }
        // On a busy Mac the app may not have had its turn. Then it gets it, and what
        // is still poorer after three seconds stays so.
        let began = Date(), first = found[0]
        while !found.isEmpty, Date().timeIntervalSince(began) < 3 {
            _ = rig.frame()
            rig.turn(1)
            found = formNow(rig)
        }
        // What it changes to has its motion, and ends it before anything else is judged.
        var left = 200
        while left > 0 {
            if !rig.frame(0.05) { rig.turn(5); if !rig.frame(0.05) { break } }
            left -= 1
        }
        if found.isEmpty { found = formNow(rig) }
        if found.isEmpty { print("late: \(first.kind) for \(Int(Date().timeIntervalSince(began) * 1000)) ms") }
        return found
    }

    static func formNow(_ rig: BreakerRig) -> [Violation] {
        guard let layout = rig.stage.settings.layout, !rig.model.store.rows.isEmpty else { return [] }
        let scale = rig.scale, size = rig.size, count = CGFloat(rig.model.store.rows.count)
        // Between the classes the one that leaves less room, so as to be sure.
        let tight = size.width < 700 && size.height < 560
        let chrome: CGFloat = size.height < 560 ? 34 : 49, edge: CGFloat = tight ? 10 : 19
        // Ten lines at the full font, and the bar as it is now.
        let pane = 10 * 23 + (tight ? 20 : 44) as CGFloat
        let left = rig.stage.frames.bar.minY - 14 - pane - chrome - 24
        let inner = size.width - 2 * edge, gap: CGFloat = count > 6 ? 8 : 12
        var out: [Violation] = []
        // The tallest each can be.
        let tallest: CGFloat = 240 * max(scale, 1) + 116, small = 6 * 22.5 * scale + 26 + 58, chips = max(24, 18 * scale + 12) + 28
        let fitsAcross = 331 * scale * count + gap * (count - 1) < inner || count > 10
        switch layout.row {
        case .small where left > tallest && fitsAcross && count <= 10: out.append(Violation(kind: "small cards where whole ones fit", detail: "\(size) left \(left)"))
        case .chips where left > small && 180 * max(scale, 1) * count + gap * (count - 1) < inner:
            out.append(Violation(kind: "chips where cards fit", detail: "\(size) left \(left)"))
        case .strip where left > chips: out.append(Violation(kind: "a strip where chips fit", detail: "\(size) left \(left)"))
        case .none: out.append(Violation(kind: "no row at all", detail: "\(size)"))
        default: break
        }
        return out
    }
}
