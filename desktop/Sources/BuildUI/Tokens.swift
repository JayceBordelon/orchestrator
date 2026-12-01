import AppKit
import BuildCore
import SwiftUI

/// Every color, light, glass, radius, stroke, space, type and duration of the
/// app. Nothing else in the sources may name one, a test looks. The rules are
/// in `desktop/design/theme.md`.
enum Theme {
    // MARK: Space and form

    static let unit: CGFloat = 8
    /// Space around and between panels.
    static let gap: CGFloat = 10
    /// The gap the strands run in.
    static func strandGap(_ width: CGFloat) -> CGFloat { min(max(width * 0.05, 26), 72) }

    /// Beside the cards, for what agents send each other.
    static func gutter(_ width: CGFloat) -> CGFloat { min(max(width * 0.055, 24), 84) }

    enum Radius {
        static let panel: CGFloat = 18
        static let card: CGFloat = 15
        static let pane: CGFloat = 13
        static let field: CGFloat = 12
        static let row: CGFloat = 10
        static let button: CGFloat = 9
    }

    enum Stroke {
        static let rim: CGFloat = 1
        static let accent: CGFloat = 1.25
        static let light: CGFloat = 1.5
        static let strand: CGFloat = 1.5
        static let pulse: CGFloat = 3
        static let port: CGFloat = 5
    }

    /// Durations in seconds. With motion reduced nothing travels.
    enum Motion {
        static let quick = 0.12
        /// A strand that grows, and one that draws back.
        static let travel = 2.0
        static let leave = 1.4
        /// A card that comes or goes. Only the picture is slow: it can be
        /// used at once.
        static let card = 1.4
        /// How hard an end is pulled to its card, per second.
        static let spring = 5.0
        /// How fast one color becomes another, per second.
        static let cross = 3.0
        static let linger = 1.0
        static let settle = 0.6
        static let turn = 9.0
    }

    // MARK: Color

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    /// Where only the shape counts.
    static let maskNS = NSColor.black
    static let white = Color.white
    static let black = Color.black
    static let clear = Color.clear

    /// Solid tones under every text, as seen with transparency reduced.
    static let windowNS = dynamic(0xF0F5F5, 0x161F21)
    static let terminalNS = dynamic(0xFAFDFC, 0x11191B)
    static let terminalTextNS = dynamic(0x10191B, 0xF6FAF9)
    static let textNS = dynamic(0x10191B, 0xF6FAF9)
    static let mutedNS = dynamic(0x27332F, 0xE0EAE7)

    static let terminal = Color(nsColor: terminalNS)
    static let panel = Color(nsColor: windowNS)
    static let line = Color(nsColor: dynamic(0xC4D0CE, 0x35444A))
    static let hover = Color(nsColor: textNS).opacity(0.05)
    static let selected = accent.opacity(0.16)
    static let button = Color(nsColor: textNS).opacity(0.07)
    static let text = Color(nsColor: textNS)
    static let muted = Color(nsColor: mutedNS)

    /// The glass and the light of the mark. The accent is the only accent.
    static let iceNS = NSColor(hex: 0xA6F2E0)
    static let tealNS = NSColor(hex: 0x35CDB4)
    static let deepNS = NSColor(hex: 0x0B5F5E)
    /// What travels.
    static let goldNS = NSColor(hex: 0xFFC65A)
    /// What waits for the person.
    static let warmNS = NSColor(hex: 0xFF7366)
    static let accent = Color(nsColor: dynamic(0x0B7F73, 0x8FE9DC))
    static let teal = Color(nsColor: tealNS)
    static let ice = Color(nsColor: iceNS)
    static let deep = Color(nsColor: deepNS)
    static let gold = Color(nsColor: goldNS)
    static let warm = Color(nsColor: warmNS)

    /// Round the mark, from its tail to its head.
    static func mark(dark: Bool) -> [Gradient.Stop] {
        let tones: [(UInt32, CGFloat)] = dark
            ? [(0x96FFF0, 0), (0x46D6C4, 0.35), (0x78E8D2, 0.62), (0xFFE2AA, 0.84), (0xFFB84E, 1)]
            : [(0x1FB8A6, 0), (0x0B7F73, 0.35), (0x0E9384, 0.62), (0xC98A1E, 0.84), (0xC26A00, 1)]
        return tones.map { Gradient.Stop(color: Color(nsColor: NSColor(hex: $0.0)), location: $0.1) }
    }

    /// The same state has the same color, light and word everywhere.
    static func nsColor(_ state: RowState) -> NSColor {
        switch state {
        case .needsYou: dynamic(0x760D05, 0xFFDAD4)
        case .failed: dynamic(0x522600, 0xFBDFC0)
        case .working: dynamic(0x064A45, 0xB6F5E7)
        case .done: dynamic(0x2B4434, 0xD3EAD7)
        case .idle: mutedNS
        }
    }

    static func color(_ state: RowState) -> Color { Color(nsColor: nsColor(state)) }

    /// What a pulse means, by its color. On light glass light can not add, so
    /// it is ink there.
    static func signal(_ kind: Pulse.Kind, dark: Bool) -> NSColor {
        switch kind {
        case .spawn, .prompt, .answer, .close: NSColor(hex: dark ? 0xFFCF70 : 0x9A6200)
        case .message, .read: NSColor(hex: dark ? 0x5FE0C8 : 0x0B7F73)
        case .question: NSColor(hex: dark ? 0xFF9A6B : 0xB4431A)
        case .report: NSColor(hex: dark ? 0x8FF0A4 : 0x1F7A3D)
        case .failure: NSColor(hex: dark ? 0xFF7A85 : 0xB0202E)
        }
    }

    static func strand(dark: Bool) -> NSColor { NSColor(hex: dark ? 0x5FE0C8 : 0x0B7F73) }

    /// The light that circles what works: its tail, its body and its head.
    static func orbit(dark: Bool) -> (NSColor, NSColor, NSColor) {
        dark
            ? (NSColor(hex: 0x5FE0C8), NSColor(hex: 0xC8FFF0), NSColor(hex: 0xFFDE96))
            : (NSColor(hex: 0x0B7F73), NSColor(hex: 0x0E9384), NSColor(hex: 0x9A6200))
    }

    enum Orbit {
        /// Points in a second.
        static let card = 150.0
        static let master = 170.0
        static let tail = 460.0
        /// Seconds to come and to go.
        static let ease = 1.5
        static let reach: Float = 18
    }

    /// How much of a strand shows.
    enum Strand {
        static let rest = 0.13
        static let done = 0.05
        static let waiting = 0.45
        static let held = 0.50
        static let glow = 0.40
        static let faint = 0.35
        /// The way of a message between two agents.
        static let way = 0.42
        /// Where light passes, outside its line.
        static let halo: CGFloat = 5
    }

    /// The light a state gives off, in rims, ports and strands.
    static func light(_ state: RowState) -> NSColor? {
        switch state {
        case .needsYou: warmNS
        case .failed: NSColor(hex: 0xFF7A85)
        case .working: tealNS
        case .done, .idle: nil
        }
    }

    // MARK: Glass

    /// Contrast is even across a surface. In the dark look black lowers the
    /// brightness of the blurred desktop and leaves its hue and saturation as
    /// they are. In the light look white raises it. Nothing has a shape of
    /// its own behind a text.
    static let dimDark = 0.54
    static let liftLight = 0.23
    /// What a terminal adds, for the colors of its programs.
    static let terminalDim = 0.32
    /// The light tint of panels and cards.
    static let tint = 0.04

    /// A color of its own, so the glass is never grey: two deep hues over the
    /// whole window, which tint a white, a grey and a black desktop alike.
    static let livingDark: [(UInt32, Double)] = [(0x0A5F58, 0.38), (0x083C56, 0.38)]
    static let livingLight: [(UInt32, Double)] = [(0x8FE6D4, 0.40), (0xA8DCEA, 0.40)]

    /// Where the brightest backdrop ends up after the material, measured on
    /// the compositor over white (dark look) and black (light look).
    static let materialOverWhite = 0.72
    static let materialOverBlack = 0.52

    /// The tint of something that sits on a card.
    static let inset = white.opacity(0.08)

    static func shadow(_ lifted: Bool) -> Color { black.opacity(lifted ? 0.28 : 0.16) }

    // MARK: Terminal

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

enum TextStyle {
    case title, body, small, big, mono, field, label, word, glyph, hint

    func font(_ scale: CGFloat) -> Font {
        switch self {
        case .title: .system(size: 13.5 * scale, weight: .semibold)
        case .body: .system(size: 12.5 * scale)
        case .small: .system(size: 11.5 * scale)
        case .big: .system(size: 17 * scale, weight: .semibold)
        case .field: .system(size: 16 * scale)
        case .label: .system(size: 11.5 * scale, weight: .medium)
        case .word: .system(size: 11.5 * scale, weight: .semibold)
        case .glyph: .system(size: 10.5 * scale)
        case .hint: .system(size: 9 * scale, weight: .bold)
        case .mono: .system(size: 12 * scale, design: .monospaced)
        }
    }
}

