import AppKit
import OrchestratorCore
import SwiftUI

/// Every color, light, glass, radius, stroke, space, type and duration of the
/// app. Nothing else in the sources may name one, a test looks. The rules are
/// in `desktop/design/theme.md`.
enum Theme {
    // MARK: Space and form

    static let unit: CGFloat = 8
    /// How far something goes out that goes on.
    static let fade: CGFloat = 24
    /// Space around and between panels.
    static let gap: CGFloat = 10


    enum Radius {
        static let window: CGFloat = 22
        static let panel: CGFloat = 18
        static let card: CGFloat = 18
        static let pane: CGFloat = 13
        static let field: CGFloat = 12
        static let row: CGFloat = 10
        static let said: CGFloat = 10
        static let chip: CGFloat = 10
        static let button: CGFloat = 9
    }

    enum Stroke {
        static let rim: CGFloat = 1
        static let accent: CGFloat = 1.25
        static let light: CGFloat = 1.5
        static let strand: CGFloat = 1.5
        static let lit: CGFloat = 0.9
        static let way: CGFloat = 1.3
        /// The middle of a soft dot, which reaches four times as far.
        static let port: CGFloat = 2
        static let source: CGFloat = 3
        static let talk: CGFloat = 2.4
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
        /// How fast the lights of the world drift.
        static let drift = 0.25
        /// How hard the bar is pulled to its height, per second.
        static let bar = 7.0
        /// How long a banner stays.
        static let banner = 12.0
        /// How fast one look of a card becomes another, per second.
        static let state = 2.2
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
    static let clearNS = NSColor.clear
    static let white = Color.white
    static let black = Color.black
    static let clear = Color.clear

    /// Solid tones, as seen with transparency reduced.
    static let windowNS = dynamic(0xE9F4F2, 0x0A2A2E)
    static let terminalNS = dynamic(0xF4FAF8, 0x0A2226)
    static let terminalTextNS = dynamic(0x0B2A2C, 0xEAFAF6)
    static let textNS = dynamic(0x0B2A2C, 0xEAFAF6)
    static let mutedNS = dynamic(0x35585A, 0xB6D5D0)

    static let terminal = Color(nsColor: terminalNS)
    static let panel = Color(nsColor: windowNS)
    static let line = Color(nsColor: dynamic(0x0B2A2C, 0xFFFFFF)).opacity(0.13)
    static let hover = Color(nsColor: textNS).opacity(0.05)
    static let selected = accent.opacity(0.18)
    static let button = Color(nsColor: textNS).opacity(0.09)
    static let text = Color(nsColor: textNS)
    /// A mask that lets go at its foot.
    static let footFade = LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
    static let muted = Color(nsColor: mutedNS)

    static let tealNS = dynamic(0x05695D, 0x5FE0C8)
    /// As a word a little lighter than as light, to be read in the brightest part
    /// of the world.
    static let workingNS = dynamic(0x05695D, 0x72EAD4)
    static let idleNS = dynamic(0x35585A, 0xB8D6D0)
    static let goldNS = dynamic(0x9A6200, 0xFFCF70)
    /// As words a little lighter than as light, to be read on their glass.
    static let warmNS = dynamic(0x9C370F, 0xFFA780)
    static let warmLightNS = dynamic(0xC2551F, 0xFF9A6B)
    static let okNS = dynamic(0x15602E, 0x8FF0A4)
    // In dark a little lighter than it was, it is read on its own red light (B60).
    static let badNS = dynamic(0xA51B29, 0xFFA3AB)
    static let badLightNS = dynamic(0xC23340, 0xFF7A85)
    static let accent = Color(nsColor: tealNS)

    /// The field of light behind everything, night and day.
    static func world(dark: Bool) -> (
        base: SIMD4<Float>, first: SIMD4<Float>, second: SIMD4<Float>, third: SIMD4<Float>, tint: SIMD4<Float>,
        saturation: Float
    ) {
        func tone(_ hex: UInt32, _ a: Float = 1) -> SIMD4<Float> {
            SIMD4(Float(hex >> 16 & 255) / 255, Float(hex >> 8 & 255) / 255, Float(hex & 255) / 255, a)
        }
        return dark
            ? (tone(0x06161B), tone(0x146B63), tone(0x1B3F7A), tone(0x0F7F6C), tone(0x081C20, 0.28), 1.5)
            : (tone(0xE4F1EF), tone(0x9FE0D2), tone(0xA9C6F2), tone(0xB4EBD8), tone(0xFFFFFF, 0.22), 1.35)
    }

    enum Glass {
        private static func tone(_ color: NSColor, _ a: Float) -> SIMD4<Float> {
            let c = color.usingColorSpace(.sRGB) ?? color
            return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), a)
        }

        /// The tones of one look, found once. A frame of motion asks for them for
        /// every card.
        private struct Tones {
            let warm, bad, teal, ground: SIMD4<Float>

            init(dark: Bool) {
                warm = tone(fixed(Theme.warmLightNS, dark: dark), 1)
                bad = tone(fixed(Theme.badLightNS, dark: dark), 1)
                teal = tone(fixed(Theme.tealNS, dark: dark), 1)
                ground = tone(fixed(Theme.windowNS, dark: dark), 1)
            }
        }

        private static let darkTones = Tones(dark: true), lightTones = Tones(dark: false)
        private static func tones(_ dark: Bool) -> Tones { dark ? darkTones : lightTones }

        private static func with(_ tone: SIMD4<Float>, _ a: Float) -> SIMD4<Float> {
            SIMD4(tone.x, tone.y, tone.z, a)
        }

        private static func fixed(_ color: NSColor, dark: Bool) -> NSColor {
            var found = color
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                found = color.usingColorSpace(.sRGB) ?? color
            }
            return found
        }

        /// Behind everything, with transparency reduced.
        static func ground(dark: Bool) -> SIMD4<Float> { tones(dark).ground }

        /// A card or the orchestrator's pane.
        static func pane(dark: Bool, solid: Bool) -> PaneLook {
            var look = PaneLook()
            if !dark {
                look.sheen = [0.42, 0.22]
                look.body = [1, 1, 1, 0.34]
                look.border = [1, 1, 1, 0.75]
                look.highlight = 0.9
                look.shadow = 0.16
            }
            if solid { look.body = tones(dark).ground }
            return look
        }

        /// A page of small text, with cards that are lighter than it. So there is less
        /// of the world behind it, or its inks are lost where the world is brightest.
        static func page(dark: Bool, solid: Bool) -> PaneLook {
            var look = pane(dark: dark, solid: solid)
            if dark, !solid { look.body.w += 0.34 }
            return look
        }

        /// How far each layer of a state shows, so they can fade on their own.
        static func card(dark: Bool, solid: Bool, ask: Double, failed: Double, done: Double, selected: Double) -> PaneLook {
            var look = pane(dark: dark, solid: solid)
            let found = tones(dark)
            let warm = found.warm, bad = found.bad, teal = found.teal
            func toward(_ from: SIMD4<Float>, _ to: SIMD4<Float>, _ t: Double) -> SIMD4<Float> { from + (to - from) * Float(t) }
            // Its own light is behind its words, so there is a little less of the
            // world behind that.
            if dark, !solid { look.body.w += 0.16 * Float(ask) + 0.20 * Float(failed) }
            look.border = toward(look.border, with(warm, 0.78), ask)
            look.border = toward(look.border, with(bad, 0.65), failed)
            look.border = toward(look.border, with(teal, 0.55), selected * (1 - ask) * (1 - failed))
            look.inner = ask >= failed ? with(warm, 0.22 * Float(ask)) : with(bad, 0.12 * Float(failed))
            look.halo = with(warm, 0.16 * Float(ask))
            look.haloSize = 17
            look.veil = dark ? SIMD4<Float>(0.012, 0.055, 0.071, 0.30 * Float(done)) : SIMD4<Float>(0.95, 0.98, 0.98, 0.45 * Float(done))
            return look
        }

        /// The message bar, with the cursor in it or while something waits.
        static func bar(dark: Bool, solid: Bool, focus: Double, waits: Double) -> PaneLook {
            var look = PaneLook()
            look.sheen = dark ? [0.095, 0.095] : [0.55, 0.45]
            look.body = [0, 0, 0, dark ? 0.1 : 0]
            look.border = dark ? [1, 1, 1, 0.2] : [1, 1, 1, 0.8]
            look.highlight = dark ? 0.20 : 0.9
            look.shadow = 0.18
            let warm = tones(dark).warm, teal = tones(dark).teal
            let lit = Float(max(focus, waits))
            let to = with(waits > 0.5 ? warm : teal, 0.6)
            look.border += (to - look.border) * lit
            look.halo = with(waits > 0.5 ? warm : teal, 0.14 * lit)
            look.haloSize = 13.5
            if solid { look.body = tones(dark).ground }
            return look
        }

        static func send(dark: Bool, enabled: Bool) -> PanePart {
            var look = PaneLook()
            let teal = tones(dark).teal
            look.sheen = [0, 0]
            look.body = with(teal, 0.2)
            look.border = with(teal, 0.45)
            look.highlight = 0
            look.shadow = 0
            return PanePart(frame: .zero, radius: 10, look: look, opacity: enabled ? 1 : 0.35)
        }
    }

    /// How much of its text a card keeps that is done.
    static func doneInk(_ dark: Bool) -> Double { dark ? 0.80 : 0.88 }

    static let headLight = Color(nsColor: NSColor(hex: 0xFFE066))

    static func mark(dark: Bool) -> [Gradient.Stop] {
        let tones: [(UInt32, CGFloat)] = dark
            ? [(0x96FFF0, 0), (0x46D6C4, 0.35), (0x78E8D2, 0.62), (0xFFE2AA, 0.84), (0xFFB84E, 1)]
            : [(0x1FB8A6, 0), (0x0B7F73, 0.35), (0x0E9384, 0.62), (0xC98A1E, 0.84), (0xC26A00, 1)]
        return tones.map { Gradient.Stop(color: Color(nsColor: NSColor(hex: $0.0)), location: $0.1) }
    }

    /// The same state has the same color, light and word everywhere.
    static func nsColor(_ state: RowState) -> NSColor {
        switch state {
        case .needsYou: warmNS
        case .failed: badNS
        case .working: workingNS
        case .done: okNS
        case .idle, .ended: idleNS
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
        static let masterShare = 0.75
        /// Seconds to come and to go.
        static let ease = 1.5
        static let reach: Float = 9
    }

    /// How much of a strand shows.
    enum Strand {
        static let rest = 0.13
        static let done = 0.06
        static let waiting = 0.36
        static let breath = 0.07
        static let held = 0.50
        static let glow = 0.22
        static let faint = 0.35
        /// The way of a message between two agents.
        static let way = 0.16
        /// A light is lines in lines, each with its width and strength.
        static let stream: [(width: CGFloat, strength: Double)] = [(9, 0.07), (4.5, 0.16), (1.8, 0.75)]
        static let person: [(width: CGFloat, strength: Double)] = [(12, 0.05), (5, 0.15), (1.9, 0.85)]
    }

    // MARK: Cards on sheets

    static let inset = white.opacity(0.08)
    /// Under warm words that stay, which are lost on a lighter card.
    static let heldGround = Color(nsColor: dynamic(0xFFFFFF, 0x06161B)).opacity(0.5)
    static func shadow(_ lifted: Bool) -> Color { black.opacity(lifted ? 0.28 : 0.16) }

    // MARK: Terminal

    enum Terminal {
        static let size: CGFloat = 14
        static let line: CGFloat = 23
        static let near: CGFloat = 6
    }

    /// What the person said, in the terminal.
    static let saidNS = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(hex: isDark ? 0xFFCF70 : 0xE0A020).withAlphaComponent(isDark ? 0.09 : 0.18)
    }
    static func saidFont(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size) }

    /// The 16 colors of a terminal, light and dark.
    static func ansi(dark: Bool) -> [UInt32] {
        dark
            ? [
                0x0A2226, 0xFF7A85, 0x8FF0A4, 0xFFCF70, 0x8FC7FF, 0xD9B8FF, 0x5FE0C8, 0xD6EBE6,
                0xA9C9C3, 0xFF9AA2, 0xB4F7C2, 0xFFDE96, 0xB4DAFF, 0xE8D2FF, 0xA6F2E0, 0xEAFAF6,
            ]
            : [
                0x0B2A2C, 0xB0202E, 0x1F7A3D, 0x8A5600, 0x0B5CAD, 0x7A3E9D, 0x0B7068, 0x5E7A7C,
                0x35585A, 0xB8303A, 0x1F7A3D, 0x8F5C00, 0x1A62B4, 0x8D4FB1, 0x0B7068, 0x24464A,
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

    /// Text on a card is never smaller than this.
    static let least: CGFloat = 11

    /// In a size that was found for its place.
    func font(_ scale: CGFloat, size: CGFloat) -> Font {
        size == nsFont(scale).pointSize ? font(scale) : .system(size: size, weight: self == .title ? .bold : .regular)
    }

    /// The same for text that is measured.
    func nsFont(_ scale: CGFloat) -> NSFont {
        switch self {
        case .title: .systemFont(ofSize: 15 * scale, weight: .bold)
        case .small, .label: .systemFont(ofSize: 14 * scale)
        default: .systemFont(ofSize: 15 * scale)
        }
    }

    func font(_ scale: CGFloat) -> Font {
        switch self {
        case .title: .system(size: 15 * scale, weight: .bold)
        case .body: .system(size: 15 * scale)
        case .small: .system(size: 14 * scale)
        case .big: .system(size: 17 * scale, weight: .semibold)
        case .field: .system(size: 15 * scale)
        case .label: .system(size: 14 * scale)
        case .word: .system(size: 15 * scale)
        case .glyph: .system(size: 10.5 * scale)
        case .hint: .system(size: 9 * scale, weight: .bold)
        case .mono: .system(size: 14 * scale, design: .monospaced)
        }
    }
}

/// The measures of the conversation and its crew.
enum Crew {
    /// The reading column.
    static let column: CGFloat = 720
    static let sidebar: CGFloat = 300
    static let sidebarLeast: CGFloat = 280
    static let sidebarMost: CGFloat = 320
    /// Under this the sidebar is a row of chips.
    static let narrow: CGFloat = 900
    /// The title bar, with room for the window's buttons.
    static let bar: CGFloat = 46
    static let lights: CGFloat = 78
    static let entryLines = 6
    /// The least window: the column, a few lines of it and the entry box.
    static func least(_ scale: CGFloat) -> CGSize { CGSize(width: 520, height: (380 + 80 * max(scale - 1, 0)).rounded(.up)) }
    /// The middle of the first window button, from the top left.
    static let buttons = CGPoint(x: 20, y: bar / 2)

    static func body(_ scale: CGFloat) -> Font { .system(size: 15 * scale) }
    static func small(_ scale: CGFloat) -> Font { .system(size: 13 * scale) }
    static func tiny(_ scale: CGFloat) -> Font { .system(size: 11 * scale, weight: .medium) }
    /// The other sizes of the conversation's type, all in this one place.
    static func font(_ size: CGFloat, _ scale: CGFloat, _ weight: Font.Weight = .regular, mono: Bool = false) -> Font {
        .system(size: size * scale, weight: weight, design: mono ? .monospaced : .default)
    }

    enum Radius {
        static let row: CGFloat = 10
        static let card: CGFloat = 14
        static let pill: CGFloat = 16
        static let entry: CGFloat = 18
        static let alone: CGFloat = 22
    }

    /// A hairline, and the ring of a state that rests.
    static let hair: CGFloat = 1
    static let ring: CGFloat = 1.5
    /// The size of a state dot, and of the spinner in its place.
    static let dot: CGFloat = 8
    /// The dashed edge that says a drop is taken.
    static let dropEdge = StrokeStyle(lineWidth: 2, dash: [7, 5])
    /// Text fades over this height under the title bar instead of being cut.
    static let topFade: CGFloat = 18
    /// The opaque and the clear end of a mask.
    static let maskSolid = Color.black
    static let maskClear = Color.clear

    enum Motion {
        /// The sidebar in and out.
        static let panel = 0.18
        /// The turning glyph, one way.
        static let spin = 0.9
        /// A row that comes to need you lights, and fades.
        static let rise = 0.25
        static let fade = 0.9
        /// The working dot, once in and out.
        static let breath = 1.1
    }

    /// The ground of the window and of the sidebar beside it.
    static let ground = Color(nsColor: Theme.dynamic(0xF3F8F7, 0x0B2226))
    static let side = Color(nsColor: Theme.dynamic(0xE8F1EF, 0x0E2A2F))
    static let pill = Color(nsColor: Theme.dynamic(0xDCEBE8, 0x16393E))
    static let card = Color(nsColor: Theme.dynamic(0xFFFFFF, 0x102D32))
    /// Text on the accent, dark where the accent is light.
    static let onAccent = Color(nsColor: Theme.dynamic(0xFFFFFF, 0x062024))
}

/// The editor stage: the project's files in the middle of the window, and the rail
/// with the agents and the conversation beside it. The page of the editor gets these
/// same values (`EditorLook`), so nothing there has a value of its own.
enum Stage {
    /// The file tree, and how far it can be dragged.
    static let tree: CGFloat = 232
    static let treeLeast: CGFloat = 176
    static let treeMost: CGFloat = 400
    /// The rail with the agents and the conversation.
    static let rail: CGFloat = 344
    static let railLeast: CGFloat = 304
    static let railMost: CGFloat = 520
    /// The panes beside the editor in an agent's window: Preview, Tests and Progress.
    static let panes: CGFloat = 480
    static let panesMost: CGFloat = 960
    /// The row of the panes' names.
    static let paneTabs: CGFloat = 36
    /// An agent's window as it opens, and how far the next one stands from it.
    static let agentWindow = CGSize(width: 1240, height: 820)
    static let cascade: CGFloat = 28
    /// The room an agent's window leaves between itself and the conversation's window.
    static let beside: CGFloat = 12
    /// The least the editor keeps between them.
    static let editorLeast: CGFloat = 320
    /// The share of the window the editor keeps before the sides keep their widths.
    static let editorShare: CGFloat = 0.45
    /// How far the row of tabs fades at an edge where it goes on.
    static let tabFade: CGFloat = 12
    /// Under this the tree goes first, then the rail lies over the editor.
    static let narrow: CGFloat = 900
    static let tabs: CGFloat = 36
    /// The line under the tabs that says whose copy of a file is shown.
    static let lanes: CGFloat = 28
    /// A copy that a checkout does not have is this faint.
    static let absent = 0.45
    static let row: CGFloat = 24
    static let indent: CGFloat = 12
    static let tabMost: CGFloat = 200
    /// The agents in the rail take this share of its height at most.
    static let agentsShare: CGFloat = 0.38
    static let agentRow: CGFloat = 44
    static func least(_ scale: CGFloat) -> CGSize { CGSize(width: 640, height: Crew.least(scale).height) }
    /// After so many changes of agents the editor's page is renewed, once he has not
    /// touched it for `renewRest` seconds. Tests set it lower.
    /// How many of the agents' files wait in line for the front. More than these are
    /// not shown one after another.
    static let lineMost = 3
    nonisolated(unsafe) static var renewAfter = 2000
    nonisolated(unsafe) static var renewRest = 60.0

    /// One curve for everything that moves, and a short scale of durations in seconds.
    enum Motion {
        static let curve: [Double] = [0.2, 0.7, 0.2, 1]
        /// Fades and hovers.
        static let quick = 0.12
        /// Panels, and the flag of an agent gliding to its next line.
        static let panel = 0.22
        /// The most a hunk takes to type in.
        static let hunk = 0.4
        /// The wash on changed lines stays so long, then fades so long.
        static let hold = 5.6
        static let wash = 2.4
        /// He stopped typing for this long, so his text is written.
        static let autosave = 1.0
        /// Following stays with one file at least this long, so that several agents
        /// writing at once do not make the editor jump between their files.
        static let stay = 2.5
        /// An agent's file in front waits at most this long for its agent's next write
        /// before the editor goes back to his own file.
        static let patience = 20.0
        /// A tab that an agent's write opened stays this long after the last write to it.
        static let linger = 3.0
        /// After his key, click or wheel in the editor, following does not take it to
        /// another file for this long: he is at work in the one in front.
        static let hands = 5.0
        /// After his wheel or click in the editor, following leaves the view alone this long.
        static let rest = 1.0

        /// Layout tests judge where things are at once, so nothing may be on its way.
        nonisolated(unsafe) static var still = false
        /// Tests hold every motion at this share of its time, so the frame in the middle
        /// can be drawn and measured. Nil lets it run.
        nonisolated(unsafe) static var held: Double?

        /// With motion reduced, or where nobody sees it, the end comes at once.
        static func ease(_ seconds: Double, reduced: Bool = false) -> Animation? {
            if still || reduced { return nil }
            return Animation(Glide(duration: seconds))
        }

        /// How far along the curve is at a share of its time: cubic-bezier(curve), as
        /// CSS has it, so the app and the page move alike.
        static func progress(_ time: Double) -> Double {
            let t = min(max(time, 0), 1)
            if t == 0 || t == 1 { return t }
            func at(_ a: Double, _ b: Double, _ s: Double) -> Double { 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s }
            var low = 0.0, high = 1.0, s = t
            for _ in 0..<30 {
                s = (low + high) / 2
                if at(curve[0], curve[2], s) < t { low = s } else { high = s }
            }
            return at(curve[1], curve[3], s)
        }

        /// The same curve for what Core Animation moves (a window, the editor's page).
        static var timing: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: Float(curve[0]), Float(curve[1]), Float(curve[2]), Float(curve[3]))
        }

        /// What a held fade does when tests let it go.
        nonisolated(unsafe) static var heldEnds: [() -> Void] = []

        /// Tests let held motion run to its end.
        @MainActor static func letGo() {
            held = nil
            let ends = heldEnds
            heldEnds = []
            for end in ends { end() }
        }

        /// A window or a view of AppKit fades to `alpha` on the curve. With motion
        /// reduced it is there at once.
        @MainActor static func fade<Fading: Fades>(_ thing: Fading, to alpha: CGFloat, _ seconds: Double, reduced: Bool, then done: (@MainActor () -> Void)? = nil) {
            if still || reduced {
                thing.alphaValue = alpha
                done?()
                return
            }
            if let held {
                let from = thing.alphaValue
                thing.alphaValue = from + (alpha - from) * CGFloat(progress(held))
                heldEnds.append {
                    thing.alphaValue = alpha
                    done?()
                }
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = seconds
                context.timingFunction = timing
                thing.animator().alphaValue = alpha
            } completionHandler: {
                MainActor.assumeIsolated { done?() }
            }
        }

        /// The one animation of the app: the curve over a duration of the scale.
        struct Glide: CustomAnimation {
            let duration: Double

            func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
                if let held = Motion.held { return value.scaled(by: Motion.progress(held)) }
                if time >= duration { return nil }
                return value.scaled(by: Motion.progress(time / duration))
            }
        }
    }

    enum Radius {
        static let row: CGFloat = 6
        static let tab: CGFloat = 8
        static let tag: CGFloat = 4
    }

    /// The ground of the editor, and of the chrome around it. The code is the brightest.
    static let groundNS = Theme.dynamic(0xF3F8F7, 0x0B2226)
    static let chromeNS = Theme.dynamic(0xE8F1EF, 0x0E2A2F)
    static let ground = Color(nsColor: groundNS)
    static let chrome = Color(nsColor: chromeNS)
    /// The mark of the tab that is shown.
    static let tabMark: CGFloat = 2
    static let faint = Theme.text.opacity(0.55)

    /// The type of code.
    static let codeFamily = "ui-monospace, 'SF Mono', Menlo, monospace"
    static let codeSize: CGFloat = 13
    static let codeLine: CGFloat = 20
    static func tiny(_ scale: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: 11 * scale, weight: weight) }
    static func label(_ scale: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: 13 * scale, weight: weight) }
    static func icon(_ scale: CGFloat) -> Font { .system(size: 11 * scale, weight: .medium) }

    /// The inks of code and of what an agent leaves in it, light and dark.
    struct Ink {
        var ground, chrome, text, muted, accent, gold, warm, bad, ok: UInt32
        var keyword, string, function, comment, number, type, tag: UInt32
    }

    static func ink(dark: Bool) -> Ink {
        dark
            ? Ink(ground: 0x0B2226, chrome: 0x0E2A2F, text: 0xEAFAF6, muted: 0xB6D5D0, accent: 0x5FE0C8, gold: 0xFFCF70, warm: 0xFFA780,
                bad: 0xFF7A85, ok: 0x8FF0A4, keyword: 0xD9B8FF, string: 0xB4F7C2, function: 0x8FC7FF, comment: 0x7FA39D,
                number: 0xFFDE96, type: 0xA6F2E0, tag: 0xFF9AA2)
            : Ink(ground: 0xF3F8F7, chrome: 0xE8F1EF, text: 0x0B2A2C, muted: 0x35585A, accent: 0x05695D, gold: 0x9A6200, warm: 0x9C370F,
                bad: 0xB0202E, ok: 0x15602E, keyword: 0x7A3E9D, string: 0x1F7A3D, function: 0x0B5CAD, comment: 0x5E7A7C,
                number: 0x8A5600, type: 0x0B7068, tag: 0xB8303A)
    }

    /// An ink as the page writes it: #RRGGBB, with its share after it where it is not whole.
    static func hex(_ rgb: UInt32, _ share: UInt32 = Share.whole) -> String {
        share >= Share.whole ? String(format: "#%06X", rgb & 0xFFFFFF) : String(format: "#%06X%02X", rgb & 0xFFFFFF, share & 0xFF)
    }

    /// How much of an ink shows where it lies over the ground, in parts of 255.
    enum Share {
        static let whole: UInt32 = 0xFF
        static let wash: UInt32 = 0x2E
        static let gone: UInt32 = 0x24
        static let selection: UInt32 = 0x40
        static let quiet: UInt32 = 0x1A
        static let hover: UInt32 = 0x0D
        static let line: UInt32 = 0x21
        static let faint: UInt32 = 0x8C
        static let match: UInt32 = 0x55
    }
}

/// What AppKit can fade: a window or a view.
@MainActor
protocol Fades: AnyObject {
    var alphaValue: CGFloat { get set }
    func animator() -> Self
}

extension NSView: Fades {}
extension NSWindow: Fades {}

/// The inks and type of the file tree's icons: soft, and a little brighter in dark.
extension FileTint {
    var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .apricot: (0xE07B39, 0xF0965A)
        case .cobalt: (0x3B7DD8, 0x6FA5F0)
        case .sky: (0x2A97C2, 0x5CC0E6)
        case .butter: (0xC29A1E, 0xE8C55A)
        case .amber: (0xD08419, 0xEBAA4D)
        case .sage: (0x479757, 0x6FC283)
        case .seafoam: (0x34A08A, 0x62C9B2)
        case .lagoon: (0x2C8888, 0x5BBDBD)
        case .lilac: (0x8A63D2, 0xAD8DEB)
        case .rose: (0xCC5289, 0xEC86B4)
        case .brick: (0xCF5246, 0xEE8479)
        case .coral: (0xDD6644, 0xF08C70)
        case .cocoa: (0xA36C45, 0xC9946C)
        case .slate: (0x5A7696, 0x8FA8C4)
        case .stone: (0x7A8587, 0x9AA6A8)
        }
    }
}

extension Tree {
    static let folderFront = Theme.dynamic(0xE9AC5E, 0xDDA764)
    static let folderBack = Theme.dynamic(0xCF8C3E, 0xB0803F)
    /// The sheet that shows inside an open folder.
    static let folderPaper = Theme.dynamic(0xFFFBF4, 0xF3E6D2)
    static func glyph(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
    static func letters(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
}

/// The Preview pane of an agent's window: the running app, a quiet header over it.
enum Live {
    static let header: CGFloat = 38
    /// The widest a card over the page (a problem, a state) is.
    static let cardMost: CGFloat = 560
    /// The corners of a page narrower than the pane, as a device shows it.
    static let frameRadius: CGFloat = 10
    /// The line that says the page is loading.
    static let progress: CGFloat = 2
    /// The log under the page, at most this share of the pane.
    static let logShare: CGFloat = 0.42
    static let logLine: CGFloat = 17

    /// The widths a person can look at the app in. Full fills the pane.
    enum Device: String, CaseIterable, Identifiable {
        case full, laptop, tablet, phone
        var id: String { rawValue }
        var width: CGFloat? {
            switch self {
            case .full: nil
            case .laptop: 1280
            case .tablet: 834
            case .phone: 390
            }
        }
        var symbol: String {
            switch self {
            case .full: "rectangle.expand.vertical"
            case .laptop: "laptopcomputer"
            case .tablet: "ipad"
            case .phone: "iphone"
            }
        }
        var words: String {
            switch self {
            case .full: "Fill the pane"
            case .laptop: "Laptop, 1280 points wide"
            case .tablet: "Tablet, 834 points wide"
            case .phone: "Phone, 390 points wide"
            }
        }
    }

    /// The mark on what changed in the page: after a write, page changes within `arm`
    /// seconds are outlined, held for `hold` and faded over `fade`.
    enum Mark {
        static let arm = 2.5
        /// Page changes this long before the write was heard count too: hot reload can be quicker.
        static let before = 0.6
        static let hold = 1.1
        static let fade = 0.9
        static let most = 8
        static let stroke: CGFloat = 1.5
        static let radius: CGFloat = 6
        /// The ink of the mark as the page writes it: the stage's accent, its glow and its wash.
        static func ink(dark: Bool) -> (line: String, glow: String, wash: String) {
            let accent = Stage.ink(dark: dark).accent
            return (Stage.hex(accent), Stage.hex(accent, Stage.Share.selection), Stage.hex(accent, Stage.Share.hover))
        }
    }

    static func code(_ scale: CGFloat) -> Font { .system(size: 11.5 * scale, design: .monospaced) }
    static func title(_ scale: CGFloat) -> Font { .system(size: 15 * scale, weight: .semibold) }
}
