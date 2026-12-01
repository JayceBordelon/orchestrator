import AppKit
import BuildCore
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

    init(_ text: String, _ style: TextStyle = .body, color: Color = Theme.text, whole: Bool = false) {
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
            .multilineTextAlignment(.leading)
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

/// Text that becomes another one softly. The new one is there at once for
/// VoiceOver and for layout, only its picture fades.
struct Crossing: View {
    @Environment(\.mayEase) private var mayEase
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text

    var body: some View {
        Fit(text, style, color: color)
            .contentTransition(.opacity)
            .animation(mayEase ? .easeInOut(duration: Theme.Motion.settle) : nil, value: text)
    }
}

/// Holds the tallest height for a while before it shrinks, so text that
/// changes often does not make the rows under it jump.
struct HeldHeight: ViewModifier {
    var hold: TimeInterval = 4
    @State private var held: CGFloat = 0
    @State private var natural: CGFloat = 0
    @State private var shrink: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Key: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { Theme.clear.preference(key: Key.self, value: $0.size.height) })
            .frame(minHeight: held, alignment: .top)
            .onPreferenceChange(Key.self) { height in
                MainActor.assumeIsolated { take(height) }
            }
    }

    private func take(_ height: CGFloat) {
        natural = height
        if height >= held {
            shrink?.cancel()
            shrink = nil
            held = height
        } else if shrink == nil {
            shrink = Task {
                try? await Task.sleep(for: .seconds(hold))
                guard !Task.isCancelled else { return }
                shrink = nil
                withAnimation(still ? nil : .easeOut(duration: Theme.Motion.quick)) { held = natural }
            }
        }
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
        .animation(mayEase ? .easeInOut(duration: Theme.Motion.settle) : nil, value: state)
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
            .background(shape.fill(Theme.white.opacity(configuration.isPressed ? 0.22 : 0.08)))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Theme.white.opacity(scheme == .dark ? 0.24 : 0.9), Theme.white.opacity(0.06)],
                        startPoint: .top, endPoint: .bottom), lineWidth: Theme.Stroke.rim))
            .contentShape(shape)
    }
}

/// A block on a sheet or in a page, a little lighter than what it lies on.
struct Card: ViewModifier {
    var needsYou = false
    @Environment(\.surfaces) private var surfaces

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
        content
            .clipShape(shape)
            .background(shape.fill(surfaces.isSolid ? Theme.panel : Theme.inset))
            .overlay(shape.strokeBorder(
                surfaces.moreContrast ? Theme.text : needsYou ? Theme.color(.needsYou) : Theme.line,
                lineWidth: Theme.Stroke.rim))
    }
}

/// Text in lines of the design's height, broken where the words allow it and as
/// far on each line as they go. Only a word that is wider than the room breaks.
struct Lines: View {
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text
    /// The width there is for it.
    let room: CGFloat
    @Environment(\.textScale) private var scale

    private var size: CGFloat { style == .small ? 14 : 15 }

    static func broken(_ text: String, font: NSFont, room: CGFloat) -> [String] {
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
            var parts = width(word) <= room ? [word] : pieces(word, font: font, room: room)
            line = parts.removeLast()
            lines += parts
        }
        return line.isEmpty ? lines : lines + [line]
    }

    /// A word that is wider than a line, broken at its separators if it has any.
    private static func pieces(_ word: String, font: NSFont, room: CGFloat) -> [String] {
        let whole = Fit.breakable(word)
        let setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: whole, attributes: [.font: font]))
        let length = (whole as NSString).length
        var found: [String] = [], at = 0
        while at < length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(max(room, 1))))
            found.append((whole as NSString).substring(with: NSRange(location: at, length: count)))
            at += count
        }
        return found.isEmpty ? [word] : found
    }

    var body: some View {
        let lines = Self.broken(text, font: style.nsFont(scale), room: room)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { line in
                Text(line.element).font(style.font(scale)).foregroundStyle(color)
                    .fixedSize()
                    .frame(height: size * 1.5 * scale)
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
