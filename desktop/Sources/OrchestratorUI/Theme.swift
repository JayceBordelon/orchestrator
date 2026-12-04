import AppKit
import OrchestratorCore
import os
import SwiftUI

/// The text size of the interface, 1 is the system's own.
private struct TextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

/// The one way to show text. It wraps as far as it has to and is never cut:
/// what comes after it moves. Long strings break at their separators first.
struct Fit: View {
    @Environment(\.textScale) private var scale
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text
    /// Keeps ids, numbers and times on one line.
    var whole = false
    /// Its lines, where it has more than one.
    var alignment = TextAlignment.leading

    init(
        _ text: String, _ style: TextStyle = .body, color: Color = Theme.text, whole: Bool = false, alignment: TextAlignment = .leading
    ) {
        self.alignment = alignment
        self.text = text
        self.style = style
        self.color = color
        self.whole = whole
    }

    var body: some View {
        if !text.isEmpty { label }
    }

    private var label: some View {
        SwiftUI.Text(whole ? text : Self.breakable(text))
            .font(style.font(scale))
            .foregroundStyle(color)
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: whole, vertical: true)
            .probe("text")
            .accessibilityLabel(text)
    }

    private static let separators = "/\\._-:?&=,;@+"

    /// The parts of a text that stay whole: words, cut at separators.
    static func parts(_ text: String) -> [String] {
        text.split { $0.isWhitespace || separators.contains($0) }.map(String.init)
    }

    /// A zero width space after each separator of a long run, so a path or an
    /// address breaks there first. An option of a command never breaks: its
    /// dashes become ones that hold together, for the eye only.
    static func breakable(_ text: String) -> String {
        guard text.contains(where: separators.contains) else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            if word.first == "-" { return word.replacingOccurrences(of: "-", with: "\u{2011}") }
            return word.count > 8 ? breakableWord(word) : String(word)
        }.joined(separator: " ")
    }

    private static func breakableWord(_ word: Substring) -> String {
        var out = ""
        var before: Character = " "
        for character in word {
            if separators.contains(before), !separators.contains(character),
                out.dropLast().last.map({ $0.isLetter || $0.isNumber }) == true
            {
                out.append("\u{200B}")
            }
            out.append(character)
            before = character
        }
        return out
    }
}


/// Whether anyone can see the window. A fade in one that no one sees never
/// ends, and what fades out would be kept for as long.
private struct SeenKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var isSeen: Bool {
        get { self[SeenKey.self] }
        set { self[SeenKey.self] = newValue }
    }

    /// Whether a change may take its time.
    var mayEase: Bool { isSeen && !accessibilityReduceMotion }
}

/// A change of `value` takes `seconds` of the scale on the one curve, where someone
/// sees it and motion is not reduced. Otherwise its end is there at once.
private struct Eases<Value: Equatable>: ViewModifier {
    let seconds: Double
    let value: Value
    @Environment(\.mayEase) private var mayEase

    func body(content: Content) -> some View {
        content.animation(Stage.Motion.ease(seconds, reduced: !mayEase), value: value)
    }
}

extension View {
    func eased<Value: Equatable>(_ seconds: Double, value: Value) -> some View {
        modifier(Eases(seconds: seconds, value: value))
    }
}

/// Side by side when it fits, else one under the other. Nothing is cut.
struct Flow<Leading: View, Trailing: View>: View {
    var spacing: CGFloat = Theme.unit
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: spacing) {
                leading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                trailing.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: spacing / 2) {
                leading
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// State as a word in its color. People who do not see colors get a shape too.
struct StateLabel: View {
    let state: RowState
    /// Instead of the state's own word.
    var word: String?
    /// On a card, the width there is.
    var room: CGFloat?

    var symbol: String {
        switch state {
        case .needsYou: "exclamationmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .working: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        case .idle: "circle"
        case .ended: "circle.slash"
        }
    }

    @Environment(\.textScale) private var scale
    @Environment(\.mayEase) private var mayEase
    @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShape

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if needsShape { Image(systemName: symbol).font(TextStyle.glyph.font(scale)).accessibilityHidden(true) }
            if let room {
                Lines(text: word ?? state.word, color: Theme.color(state), room: room)
            } else {
                Text(state.word).font(TextStyle.word.font(scale)).probe("state")
            }
        }
        .foregroundStyle(Theme.color(state))
        .contentTransition(.opacity)
        .animation(Stage.Motion.ease(Stage.Motion.quick, reduced: !mayEase), value: state)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A button of glass, in place of the system's grey one.
struct GlassButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
        configuration.label
            .font(TextStyle.label.font(scale))
            .foregroundStyle(enabled ? Theme.text : Theme.muted)
            .padding(.horizontal, 11).padding(.vertical, 5)
            // On a pale ground in light, white alone would leave no button to see.
            .background(shape.fill(Theme.white.opacity(scheme == .dark ? (configuration.isPressed ? 0.22 : 0.08) : (configuration.isPressed ? 0.35 : 0.7))))
            .overlay {
                if scheme == .dark {
                    shape.strokeBorder(
                        LinearGradient(colors: [Theme.white.opacity(0.24), Theme.white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                        lineWidth: Theme.Stroke.rim)
                } else {
                    shape.strokeBorder(Theme.line, lineWidth: Theme.Stroke.rim)
                }
            }
            .contentShape(shape)
    }
}

/// A block on a sheet or in a page, a little lighter than what it lies on.
struct Card: ViewModifier {
    var needsYou = false
    /// Over the text of a terminal, which must not be read through it.
    var overText = false
    var isHeld = false
    @Environment(\.surfaces) private var surfaces

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
        content
            .clipShape(shape)
            .background(shape.fill(surfaces.isSolid || overText ? Theme.panel : isHeld ? Theme.heldGround : Theme.inset))
            .overlay(shape.strokeBorder(
                surfaces.moreContrast ? Theme.text : needsYou ? Theme.color(.needsYou) : Theme.line,
                lineWidth: Theme.Stroke.rim))
    }
}

/// Text in lines of the design's height, broken where the words allow it and as
/// far on each line as they go. A word breaks behind its separators, then the
/// text gets smaller, and only what is too wide even then loses its middle.
struct Lines: View {
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text
    /// The width there is for it.
    let room: CGFloat
    /// The lines there are for it. The last one says if there is more.
    var most = Int.max
    /// For a name, the height there is for it in place of a number of lines.
    var tall: CGFloat?
    @Environment(\.textScale) private var scale

    /// A name never has more lines.
    static let nameLines = 3

    static func lineHeight(_ style: TextStyle) -> CGFloat { (style == .small ? 14 : 15) * 1.5 }

    /// What is wider than a line even alone breaks at any character.
    static func broken(_ text: String, font: NSFont, room: CGFloat) -> [String] {
        rough(text, font: font, room: room).flatMap { split($0, font, room) }
    }

    /// Broken between words and behind separators only.
    private static func rough(_ text: String, font: NSFont, room: CGFloat) -> [String] {
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        var lines: [String] = []
        var line = ""
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            let longer = line.isEmpty ? word : line + " " + word
            if width(longer) <= room {
                line = longer
                continue
            }
            if !line.isEmpty { lines.append(line) }
            line = ""
            for part in width(word) <= room ? [word] : parts(word) {
                let longer = line + part
                if line.isEmpty || width(longer) <= room {
                    line = longer
                } else {
                    lines.append(line)
                    line = part
                }
            }
        }
        return line.isEmpty ? lines : lines + [line]
    }

    /// A word in parts that end with its separators.
    private static func parts(_ word: String) -> [String] {
        var found: [String] = [], now = ""
        for character in word {
            now.append(character)
            if "/\\._-:?&=,;@+#".contains(character), now.contains(where: { $0.isLetter || $0.isNumber }) {
                found.append(now)
                now = ""
            }
        }
        return now.isEmpty ? found : found + [now]
    }

    /// The lines as they are drawn, and the size of the text in them.
    private struct Asked: Hashable {
        var text: String, style: TextStyle, scale: CGFloat, room: CGFloat, most: Int, tall: CGFloat?
        /// The face and the size that this is now, whatever made it so.
        var face: String, size: CGFloat
    }

    /// What was laid out already. Most texts of a card stay as they are while one
    /// changes, and a long name takes a while to fit.
    private static let known = OSAllocatedUnfairLock<[Asked: (lines: [String], size: CGFloat)]>(uncheckedState: [:])

    static func layout(
        _ text: String, style: TextStyle, scale: CGFloat, room: CGFloat, most: Int = .max, tall: CGFloat? = nil
    ) -> (lines: [String], size: CGFloat) {
        let font = style.nsFont(scale)
        let asked = Asked(
            text: text, style: style, scale: scale, room: room, most: most, tall: tall, face: font.fontName, size: font.pointSize)
        if let found = known.withLock({ $0[asked] }) { return found }
        let found = laidOut(text, style: style, scale: scale, room: room, most: most, tall: tall)
        known.withLock {
            // Widths change all the time while a window is resized.
            if $0.count >= 4000 { $0.removeAll(keepingCapacity: true) }
            $0[asked] = found
        }
        return found
    }

    static func laidOut(
        _ text: String, style: TextStyle, scale: CGFloat, room: CGFloat, most: Int, tall: CGFloat?
    ) -> (lines: [String], size: CGFloat) {
        let whole = style.nsFont(scale)
        func lines(_ size: CGFloat) -> ([String], NSFont, Bool) {
            let font = NSFont(descriptor: whole.fontDescriptor, size: size) ?? whole
            let lines = rough(text, font: font, room: room)
            return (lines, font, lines.allSatisfy { ($0 as NSString).size(withAttributes: [.font: font]).width <= room + 0.5 })
        }
        var size = whole.pointSize
        var found = lines(size)
        while !found.2, size > TextStyle.least {
            size = max(TextStyle.least, size - 0.5)
            found = lines(size)
        }
        func fitted(_ lines: [String]) -> [String] { lines.flatMap { split($0, found.1, room) } }
        var shown = found.2 ? found.0 : fitted(found.0)
        let overflows = tall.map { CGFloat(shown.count) * lineHeight(style) * scale > $0 + 0.5 } ?? (shown.count > max(most, 1))
        if overflows {
            // As much as has room and can be read by itself. The rest is in full
            // under the pointer and when it is opened.
            // A name of too many lines gets smaller, and only one that is still too
            // long loses its middle.
            if style == .title {
                let height = tall ?? CGFloat(most) * lineHeight(style) * scale
                var small = size
                while true {
                    // One line is one line, however small.
                    let fits = tall == nil && most == 1 ? shown.count <= 1 : shown.count <= Self.nameLines && CGFloat(shown.count) * small * 1.5 <= height + 0.5
                    if fits { return (shown, small) }
                    if small <= TextStyle.least { break }
                    small = max(TextStyle.least, small - 0.5)
                    found = lines(small)
                    shown = fitted(found.0)
                }
                return (shortName(text, found.1, room, tall == nil && most == 1 ? 1 : Self.nameLines), small)
            }
            // A whole clause in smaller text before half of one.
            var small = size
            while true {
                if let found = opening(text, font: lines(small).1, room: room, most: most) {
                    return (broken(found, font: lines(small).1, room: room), small)
                }
                if small <= TextStyle.least { break }
                small = max(TextStyle.least, small - 0.5)
            }
            // A word wider than the card is in it, which does not cost the clause.
            let smallest = lines(small).1
            if let found = opening(text, font: smallest, room: room, most: most, splits: true) {
                return (broken(found, font: smallest, room: room), small)
            }
            shown = filled(text, Array(shown.prefix(max(most, 1))), font: found.1, room: room)
        }
        return (shown, size)
    }

    /// The last line, when it ends inside a word wider than the card, goes on with
    /// that word to its end and is cut there only (B44). A path is no clause: it
    /// fills the last line, spaces and all, also when it would start the next (B65).
    static func filled(_ text: String, _ lines: [String], font: NSFont, room: CGFloat) -> [String] {
        guard var last = lines.last else { return lines }
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let kept = lines.reduce(0) { $0 + $1.filter { !$0.isWhitespace }.count }
        let words = text.split(whereSeparator: \.isWhitespace)
        var start = 0, through: Int?
        for (index, word) in words.enumerated() {
            let end = start + word.count
            defer { start = end }
            guard end > kept else { continue }
            if through == nil {
                guard start <= kept else { return lines }
                // A path goes on over its spaces up to its last part.
                if word.contains("/") {
                    through = words.indices.dropFirst(index).prefix { words[$0].contains("/") || words[($0 + 1)...].first?.contains("/") == true }.last
                } else if width(String(word)) > room {
                    through = index
                } else {
                    return lines
                }
            }
            guard let through, index <= through else { break }
            if start >= kept, !last.isEmpty {
                guard width(last + " " + String(word.prefix(1))) <= room else { break }
                last.append(" ")
            }
            for character in word.dropFirst(max(kept - start, 0)) {
                guard width(last + String(character)) <= room else { return Array(lines.dropLast()) + [last] }
                last.append(character)
            }
        }
        return Array(lines.dropLast()) + [last]
    }

    /// A name of more lines than there are, without its middle.
    private static func shortName(_ name: String, _ font: NSFont, _ room: CGFloat, _ most: Int) -> [String] {
        let mark = "…"  // names only
        func lines(_ keep: Int) -> [String]? {
            let short = String(name.prefix((keep + 1) / 2)) + mark + String(name.suffix(keep / 2))
            let fitted = broken(short, font: font, room: room).flatMap { split($0, font, room) }
            return fitted.count <= max(most, 1) ? fitted : nil
        }
        // By halves, a long name is laid out a few times and not once for each letter.
        var (fits, not) = (2, name.count)
        while not - fits > 1 {
            let middle = (fits + not) / 2
            if lines(middle) != nil { fits = middle } else { not = middle }
        }
        return lines(fits) ?? [mark]
    }

    /// The height of one line. One of a name that got smaller for its height is
    /// lower.
    static func drawnHeight(_ found: (lines: [String], size: CGFloat), _ style: TextStyle, _ scale: CGFloat, _ tall: CGFloat?) -> CGFloat {
        let whole = lineHeight(style) * scale
        guard let tall, CGFloat(found.lines.count) * whole > tall + 0.5 else { return whole }
        return found.size * 1.5
    }

    /// In pieces of whole characters that fit.
    private static func split(_ line: String, _ font: NSFont, _ room: CGFloat) -> [String] {
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width <= room }
        guard !fits(line) else { return [line] }
        var found: [String] = [], now = ""
        for character in line {
            if !now.isEmpty, !fits(now + String(character)) {
                found.append(now)
                now = ""
            }
            now.append(character)
        }
        return now.isEmpty ? found : found + [now]
    }

    /// The whole sentences that fit, else the whole clauses of the first.
    private static func opening(_ text: String, font: NSFont, room: CGFloat, most: Int, splits: Bool = false) -> String? {
        func fits(_ text: String) -> Bool {
            let lines = splits ? broken(text, font: font, room: room) : rough(text, font: font, room: room)
            return lines.count <= max(most, 1)
                && lines.allSatisfy { ($0 as NSString).size(withAttributes: [.font: font]).width <= room + 0.5 }
        }
        func longest(_ openings: [String]) -> String? { Array(openings.prefix { fits($0) }).last }
        let sentences = OrchestratorCore.Text.sentencePrefixes(text)
        if let found = longest(sentences) { return found }
        return longest(OrchestratorCore.Text.clausePrefixes(sentences.first ?? text))
    }

    var body: some View {
        let found = Self.layout(text, style: style, scale: scale, room: room, most: most, tall: tall)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(found.lines.enumerated()), id: \.offset) { line in
                Text(line.element).font(style.font(scale, size: found.size)).foregroundStyle(color)
                    .fixedSize()
                    .frame(height: Self.drawnHeight(found, style, scale, tall))
                    .transition(.opacity)
            }
        }
        .probe("text")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The line height of the design, with the same room over and under each line.
struct Leading: ViewModifier {
    let size: CGFloat
    let line: CGFloat
    @Environment(\.textScale) private var scale

    func body(content: Content) -> some View {
        let font = NSFont.systemFont(ofSize: size * scale)
        let own = (font.ascender - font.descender + font.leading).rounded(.up)
        let more = max(0, line * scale - own)
        content.lineSpacing(more).padding(.vertical, more / 2)
    }
}

/// Closes what lies over the orchestrator.
struct CloseButton: View {
    let says: String
    let act: () -> Void

    init(_ says: String, _ act: @escaping () -> Void) {
        self.says = says
        self.act = act
    }

    var body: some View {
        Button(action: act) {
            Image(systemName: "xmark").font(TextStyle.glyph.font(1)).foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(says).accessibilityLabel(says)
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// What stands in an empty field. AppKit's own placeholder has its own pale grey,
/// whatever color it is given.
struct Prompt: ViewModifier {
    let text: String
    let isEmpty: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) {
                if isEmpty {
                    // One word where the whole of it has no room, and never a part of one.
                    ViewThatFits(in: .horizontal) {
                        Text(text).fixedSize()
                        Text(text.split(separator: " ").first.map(String.init) ?? text).fixedSize()
                    }
                    .foregroundStyle(Theme.muted)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel(text)
    }
}

/// What scrolls goes out softly at its foot, so no line is cut through.
struct FootFade: ViewModifier {
    static let height: CGFloat = 9
    var over = Self.height
    /// At its top too, where it can be scrolled the other way.
    var top: CGFloat = 0

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                if top > 0 { Theme.footFade.scaleEffect(y: -1).frame(height: top) }
                Rectangle()
                Theme.footFade.frame(height: over)
            }
        }
    }
}
