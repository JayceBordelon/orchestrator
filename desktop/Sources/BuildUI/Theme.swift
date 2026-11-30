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

    /// How dense a panel is over the blurred desktop. The panel lets the
    /// wallpaper through. What keeps the contrast is the scrim or the card
    /// right behind each text.
    static let panelOpacity = 0.58
    static let scrimOpacity = 0.70
    /// Over a panel, so the terminal comes to about 80 percent.
    static let terminalScrim = 0.54

    /// What is behind a text: the panel and the scrim on top of it.
    static var textDensity: Double { 1 - (1 - panelOpacity) * (1 - scrimOpacity) }
    static var terminalDensity: Double { 1 - (1 - panelOpacity) * (1 - terminalScrim) }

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

/// The one way to show text that may not fit. It wraps to `lines` and always
/// carries the whole text as a tooltip, so nothing is ever cut without a trace.
struct Fit: View {
    @Environment(\.textScale) private var scale
    let text: String
    var style: TextStyle = .body
    var color: Color = Theme.text
    var lines = 2
    var tip: String?

    init(_ text: String, _ style: TextStyle = .body, color: Color = Theme.text, lines: Int = 2, tip: String? = nil) {
        self.text = text
        self.style = style
        self.color = color
        self.lines = lines
        self.tip = tip
    }

    var body: some View {
        if !text.isEmpty { label }
    }

    private var label: some View {
        SwiftUI.Text(text)
            .font(style.font(scale))
            .foregroundStyle(color)
            .lineLimit(lines)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .help(tip ?? text)
            .probe("text")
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
        .probe("state")
    }
}

/// A scrim right behind a text on open glass.
struct Scrim: ViewModifier {
    @Environment(\.surfaces) private var surfaces
    var radius: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.panel.opacity(surfaces.isSolid ? 1 : Theme.scrimOpacity)))
    }
}

/// The third layer: a card on a panel. It is the scrim of its own text.
struct Card: ViewModifier {
    var selected = false
    var accent: Color?
    @State private var hovered = false
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let light = scheme == .dark ? 0.20 : 0.95
        content
            .background {
                ZStack {
                    shape.fill(Theme.panel.opacity(surfaces.isSolid ? 1 : Theme.scrimOpacity))
                    if let accent { shape.fill(accent.opacity(0.08)) }
                    if selected { shape.fill(Theme.selected) } else if hovered { shape.fill(Theme.hover) }
                    // A faint glow inside, from the top.
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(scheme == .dark ? 0.045 : 0.4), .clear],
                            startPoint: .top, endPoint: .center))
                }
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.08), radius: 6, y: 3)
            }
            .overlay {
                if surfaces.moreContrast {
                    shape.strokeBorder(Theme.text, lineWidth: 1)
                } else if let accent {
                    shape.strokeBorder(accent.opacity(0.7), lineWidth: 1)
                } else {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(light), .white.opacity(light * 0.2)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
