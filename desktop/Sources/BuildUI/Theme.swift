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

/// Text that becomes another one softly. The new one is there at once for
/// VoiceOver and for layout, only its picture fades.
struct Crossing: View {
    @Environment(\.accessibilityReduceMotion) private var still
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text

    var body: some View {
        Fit(text, style, color: color)
            .id(text)
            .transition(.opacity)
            .animation(still ? nil : .easeInOut(duration: Theme.Motion.settle), value: text)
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
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(TextStyle.glyph.font(scale)).accessibilityHidden(true)
            Text(state.word).font(TextStyle.word.font(scale))
        }
        .foregroundStyle(Theme.color(state))
        .contentTransition(.opacity)
        .animation(still ? nil : .easeInOut(duration: Theme.Motion.settle), value: state)
        .fixedSize()
        .probe("state")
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

/// A card: a piece of clear glass of its own. Light makes it, not fill.
struct Card: ViewModifier {
    enum Kind: Equatable { case plain, working, needsYou, done }

    var kind = Kind.plain
    var selected = false
    @State private var hovered = false
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    static let radius = Theme.Radius.card

    private var tint: Double {
        let base = kind == .done ? 0.015 : 0.035
        return base + (selected ? 0.025 : 0) + (hovered ? 0.015 : 0)
    }

    private var accent: Color? {
        if selected { return Theme.accent }
        return switch kind {
        case .needsYou: Theme.warm
        case .working: Theme.teal
        case .plain, .done: nil
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if surfaces.isSolid {
                        shape.fill(Theme.panel)
                    } else {
                        ClearGlass(radius: Self.radius)
                        shape.fill(Theme.white.opacity(tint))
                    }
                    if kind == .needsYou {
                        // Warm from inside, strongest at the foot.
                        shape.fill(
                            RadialGradient(
                                colors: [Theme.warm.opacity(0.14), Theme.warm.opacity(0)],
                                center: .bottom, startRadius: 0, endRadius: 260))
                    }
                    // The inner glow from above.
                    shape.fill(
                        LinearGradient(
                            colors: [Theme.white.opacity(scheme == .dark ? 0.05 : 0.20), Theme.clear],
                            startPoint: .top, endPoint: .init(x: 0.5, y: 0.3)))
                }
                .shadow(color: Theme.shadow(hovered), radius: hovered ? 12 : 7, y: hovered ? 6 : 3)
            }
            .overlay { rim(shape) }
            .offset(y: hovered && !still ? -1 : 0)
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(still ? nil : .easeOut(duration: Theme.Motion.quick), value: hovered)
    }

    /// Bright at the top left, faint at the bottom right, like an edge that
    /// catches the light.
    @ViewBuilder private func rim(_ shape: RoundedRectangle) -> some View {
        if surfaces.moreContrast {
            shape.strokeBorder(Theme.text, lineWidth: Theme.Stroke.rim)
        } else {
            let top = scheme == .dark ? 0.55 : 1.0
            let light = accent ?? Theme.white
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: light.opacity(kind == .done ? top * 0.6 : top), location: 0),
                        .init(color: light.opacity(0.10), location: 0.45),
                        .init(color: light.opacity(0.28), location: 1),
                    ], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: accent == nil ? Theme.Stroke.rim : Theme.Stroke.accent)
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
        var radius = Theme.Radius.card

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            light.type = .conic
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 0.5, y: 0)
            let teal = Theme.tealNS
            light.colors = [
                teal.withAlphaComponent(0).cgColor, teal.withAlphaComponent(0).cgColor,
                teal.withAlphaComponent(0.9).cgColor, teal.withAlphaComponent(0).cgColor,
            ]
            light.locations = [0, 0.72, 0.86, 1]
            edge.fillColor = nil
            edge.strokeColor = Theme.maskNS.cgColor
            edge.lineWidth = Theme.Stroke.light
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
            turn.duration = Theme.Motion.turn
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
