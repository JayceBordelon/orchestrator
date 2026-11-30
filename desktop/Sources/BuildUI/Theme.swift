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

    static let windowNS = dynamic(0xF6F6F7, 0x1A1B1E)
    static let terminalNS = dynamic(0xFFFFFF, 0x141518)
    static let terminalTextNS = dynamic(0x1D1F23, 0xE3E5E8)

    static let window = Color(nsColor: windowNS)
    static let terminal = Color(nsColor: terminalNS)
    static let line = Color(nsColor: dynamic(0xE0E1E4, 0x2C2E33))
    static let hover = Color(nsColor: dynamic(0xECEDEF, 0x222428))
    static let selected = Color(nsColor: dynamic(0xE3E8F0, 0x2A2F38))
    static let text = Color(nsColor: dynamic(0x1D1F23, 0xE9EAEC))
    static let muted = Color(nsColor: dynamic(0x5C6068, 0x9DA1A9))
    static let card = Color(nsColor: dynamic(0xFFFFFF, 0x212328))

    static let button = Color(nsColor: dynamic(0xECEDEF, 0x31343B))

    static func color(_ state: RowState) -> Color {
        switch state {
        case .needsYou: Color(nsColor: dynamic(0xC22A1C, 0xFF7366))
        case .failed: Color(nsColor: dynamic(0x9A4B00, 0xE9A15C))
        case .working: Color(nsColor: dynamic(0x0B5CAD, 0x74B4F5))
        case .done: Color(nsColor: dynamic(0x1E6B38, 0x74C98C))
        case .idle: muted
        }
    }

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

extension Font {
    static let rowTitle = Font.system(size: 13, weight: .semibold)
    static let rowText = Font.system(size: 12)
    static let rowSmall = Font.system(size: 11)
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

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10)).accessibilityHidden(true)
            Text(state.word).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Theme.color(state))
        .fixedSize()
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
