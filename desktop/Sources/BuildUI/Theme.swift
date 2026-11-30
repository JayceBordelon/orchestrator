import AppKit
import BuildCore
import SwiftUI

/// Design tokens. Everything sits on an 8 point grid, color only means state.
enum Theme {
    static let unit: CGFloat = 8

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    /// Solid tones under every text, as seen with transparency reduced.
    static let windowNS = dynamic(0xF2F4F8, 0x191C23)
    static let terminalNS = dynamic(0xFBFCFE, 0x14171D)
    static let terminalTextNS = dynamic(0x14171D, 0xECEFF4)
    static let textNS = dynamic(0x14171D, 0xF1F3F7)
    static let mutedNS = dynamic(0x434A57, 0xC3C9D4)

    /// Glass is light, not fill. A panel or card only adds a thin light tint,
    /// and the contrast comes from a scrim that hugs each text. Measured on
    /// the compositor: any dense fill takes the color out of the wallpaper.
    static let tint = 0.05
    static let textScrim = 0.88
    /// A terminal's own pane at its clearest. Rows with text have a scrim.
    static let terminalScrim = 0.06
    static let rowScrim = 0.92

    /// What is behind a text at least.
    static var textDensity: Double { textScrim }
    static var terminalDensity: Double { 1 - (1 - terminalScrim) * (1 - rowScrim) }

    static let terminal = Color(nsColor: terminalNS)
    static let panel = Color(nsColor: windowNS)
    static let line = Color(nsColor: dynamic(0xC9CFDA, 0x3A404C))
    static let hover = Color(nsColor: dynamic(0x14171D, 0xFFFFFF)).opacity(0.05)
    static let selected = Color(nsColor: dynamic(0x3B5BDB, 0x8EA2FF)).opacity(0.14)
    static let button = Color(nsColor: dynamic(0x14171D, 0xFFFFFF)).opacity(0.07)
    static let text = Color(nsColor: textNS)
    static let muted = Color(nsColor: mutedNS)

    /// The palette of the logo.
    static let violet = Color(nsColor: NSColor(hex: 0x6C7BFF))
    static let teal = Color(nsColor: NSColor(hex: 0x3DD6C0))
    static let coral = Color(nsColor: NSColor(hex: 0xFF7366))

    static func nsColor(_ state: RowState) -> NSColor {
        switch state {
        case .needsYou: dynamic(0xA81E12, 0xFF9D93)
        case .failed: dynamic(0x7A3B00, 0xF0B377)
        case .working: dynamic(0x0A4B94, 0x9CC9FA)
        case .done: dynamic(0x13542A, 0x93D9A8)
        case .idle: mutedNS
        }
    }

    static func color(_ state: RowState) -> Color { Color(nsColor: nsColor(state)) }

    /// The 16 colors of a terminal, light and dark.
    static func ansi(dark: Bool) -> [UInt32] {
        dark
            ? [
                0x1D1F23, 0xF2777A, 0x99CC99, 0xE6C07B, 0x74B4F5, 0xC99BE0, 0x66CCCC, 0xC9CCD1,
                0x6B7079, 0xFF8F8F, 0xB0DFA8, 0xF5D79A, 0x97C8FA, 0xDBB5EE, 0x8BDDDD, 0xFFFFFF,
            ]
            : [
                0x1D1F23, 0xB3261E, 0x1E6B38, 0x8A5A00, 0x0B5CAD, 0x7A3E9D, 0x0B6E75, 0x7A7F87,
                0x5C6068, 0xC93A30, 0x2A7F46, 0x9E6A00, 0x1A6FC4, 0x8D4FB1, 0x15818A, 0x3A3D42,
            ]
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The text size of the interface, 1 is the system's own.
private struct TextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

enum TextStyle {
    case title, body, small, big, mono

    func font(_ scale: CGFloat) -> Font {
        switch self {
        case .title: .system(size: 13.5 * scale, weight: .semibold)
        case .body: .system(size: 12.5 * scale)
        case .small: .system(size: 11.5 * scale)
        case .big: .system(size: 17 * scale, weight: .semibold)
        case .mono: .system(size: 12 * scale, design: .monospaced)
        }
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
            .modifier(TextScrim())
            .probe("text")
            .accessibilityLabel(text)
    }

    /// A zero width space after each separator of a long run, so a path or an
    /// address breaks there. Text without long runs is left as it is.
    static func breakable(_ text: String) -> String {
        var run = 0
        var long = false
        for character in text {
            run = character.isWhitespace ? 0 : run + 1
            if run > 18 { long = true; break }
        }
        guard long else { return text }
        var out = ""
        out.reserveCapacity(text.count + 16)
        for character in text {
            out.append(character)
            if "/\\._-:?&=,;@+".contains(character) { out.append("\u{200B}") }
        }
        return out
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
            .background(GeometryReader { Color.clear.preference(key: Key.self, value: $0.size.height) })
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
                withAnimation(still ? nil : .easeOut(duration: 0.12)) { held = natural }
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

/// State as a word in its color. The shape beside it repeats it for people
/// who do not see the color.
struct StateLabel: View {
    let state: RowState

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

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10.5 * scale)).accessibilityHidden(true)
            Text(state.word).font(.system(size: 11.5 * scale, weight: .semibold))
        }
        .foregroundStyle(Theme.color(state))
        .fixedSize()
        .modifier(TextScrim())
        .probe("state")
    }
}

/// Where the texts of a container are, so one soft pool can be drawn under
/// all of them. A pool per text would lie over its neighbors' letters.
struct TextBounds: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

/// Marks a text that stands on open glass.
struct TextScrim: ViewModifier {
    func body(content: Content) -> some View {
        content.anchorPreference(key: TextBounds.self, value: .bounds) { [$0] }
    }
}

/// Draws the pool of every text inside, with no edge of its own.
struct TextPools: ViewModifier {
    @Environment(\.surfaces) private var surfaces

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(TextBounds.self) { anchors in
                if !surfaces.isSolid {
                    GeometryReader { proxy in
                        Path { path in
                            for anchor in anchors {
                                path.addRoundedRect(
                                    in: proxy[anchor].insetBy(dx: -16, dy: -11),
                                    cornerSize: CGSize(width: 14, height: 14))
                            }
                        }
                        .fill(Theme.panel)
                        .blur(radius: 9)
                        .opacity(Theme.textScrim)
                    }
                    .allowsHitTesting(false)
                }
            }
            // The container around this one has no business with them.
            .transformPreference(TextBounds.self) { $0 = [] }
    }
}

/// A button of glass, in place of the system's grey one.
struct GlassButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .font(.system(size: 11.5 * scale, weight: .medium))
            .foregroundStyle(enabled ? Theme.text : Theme.muted)
            .modifier(TextScrim())
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(shape.fill(Color.white.opacity(configuration.isPressed ? 0.22 : 0.08)))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(scheme == .dark ? 0.24 : 0.9), .white.opacity(0.06)],
                        startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .contentShape(shape)
    }
}

/// A card: a piece of clear glass of its own. Light makes it, not fill.
struct Card: ViewModifier {
    enum Kind: Equatable { case plain, working, needsYou, done }

    var kind = Kind.plain
    var selected = false
    @State private var hovered = false
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    static let radius: CGFloat = 15

    private var tint: Double {
        let base = kind == .done ? 0.02 : 0.05
        return base + (selected ? 0.08 : 0) + (hovered ? 0.04 : 0)
    }

    private var accent: Color? {
        if selected { return Theme.violet }
        return switch kind {
        case .needsYou: Theme.coral
        case .working: Theme.teal
        case .plain, .done: nil
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .modifier(TextPools())
            .clipShape(shape)
            .background {
                ZStack {
                    if surfaces.isSolid {
                        shape.fill(Theme.panel)
                    } else {
                        ClearGlass(radius: Self.radius)
                        shape.fill(Color.white.opacity(tint))
                    }
                    if kind == .needsYou {
                        // Warm from inside, strongest at the foot.
                        shape.fill(
                            RadialGradient(
                                colors: [Theme.coral.opacity(0.14), Theme.coral.opacity(0)],
                                center: .bottom, startRadius: 0, endRadius: 260))
                    }
                    // The inner glow from above.
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(scheme == .dark ? 0.10 : 0.22), .clear],
                            startPoint: .top, endPoint: .init(x: 0.5, y: 0.3)))
                }
                .shadow(color: .black.opacity(hovered ? 0.28 : 0.16), radius: hovered ? 12 : 7, y: hovered ? 6 : 3)
            }
            .overlay { rim(shape) }
            .offset(y: hovered && !still ? -1 : 0)
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(still ? nil : .easeOut(duration: 0.12), value: hovered)
    }

    /// Bright at the top left, faint at the bottom right, like an edge that
    /// catches the light.
    @ViewBuilder private func rim(_ shape: RoundedRectangle) -> some View {
        if surfaces.moreContrast {
            shape.strokeBorder(Theme.text, lineWidth: 1)
        } else {
            let top = scheme == .dark ? 0.55 : 1.0
            let light = accent ?? .white
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: light.opacity(kind == .done ? top * 0.6 : top), location: 0),
                        .init(color: light.opacity(0.10), location: 0.45),
                        .init(color: light.opacity(0.28), location: 1),
                    ], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: accent == nil ? 1 : 1.25)
            if kind == .working && !still { RimLight(radius: Self.radius) }
        }
    }
}

/// A light that walks slowly around the rim of a card that works. The render
/// server turns it, the app does nothing.
struct RimLight: NSViewRepresentable {
    let radius: CGFloat

    final class LightView: NSView {
        let light = CAGradientLayer()
        let edge = CAShapeLayer()
        var radius: CGFloat = 15

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            light.type = .conic
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 0.5, y: 0)
            let teal = NSColor(hex: 0x3DD6C0)
            light.colors = [
                teal.withAlphaComponent(0).cgColor, teal.withAlphaComponent(0).cgColor,
                teal.withAlphaComponent(0.9).cgColor, teal.withAlphaComponent(0).cgColor,
            ]
            light.locations = [0, 0.72, 0.86, 1]
            edge.fillColor = nil
            edge.strokeColor = NSColor.white.cgColor
            edge.lineWidth = 1.5
            let holder = CALayer()
            holder.addSublayer(light)
            holder.mask = edge
            layer?.addSublayer(holder)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayers?.first?.frame = bounds
            edge.frame = bounds
            edge.path = CGPath(
                roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerWidth: radius, cornerHeight: radius,
                transform: nil)
            let side = hypot(bounds.width, bounds.height)
            light.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            light.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
            guard light.animation(forKey: "turn") == nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = 9
            turn.repeatCount = .infinity
            turn.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 24, preferred: 20)
            light.add(turn, forKey: "turn")
        }
    }

    func makeNSView(context: Context) -> LightView {
        let view = LightView()
        view.radius = radius
        return view
    }

    func updateNSView(_ view: LightView, context: Context) {}
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
