import AppKit
import BuildCore
import SwiftUI

/// A run against a runtime of its own, which must not pass for the app.
enum TestRun {
    /// A window capture has a flat tone in place of the blurred desktop. With
    /// a wallpaper of its own inside the window, a test frame shows the glass.
    static let wallpaper = isOn ? ProcessInfo.processInfo.environment["BUILD_RT_UI_WALLPAPER"] : nil
    static let isOn = ProcessInfo.processInfo.environment["BUILD_RT_DESKTOP_DIR"] != nil
}

/// Whether glass is off: the user's own switch, or the system's.
struct SolidSurfaces: Equatable {
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var moreContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var chosen = Preferences.defaults.bool(forKey: "opaque")
    var terminal = Preferences.terminalDensity
    var isSolid: Bool { reduceTransparency || moreContrast || chosen }
    static let changed = Notification.Name("dev.build.desktop.surfaces")
}

private struct SolidKey: EnvironmentKey { static let defaultValue = SolidSurfaces() }

extension EnvironmentValues {
    var surfaces: SolidSurfaces {
        get { self[SolidKey.self] }
        set { self[SolidKey.self] = newValue }
    }
}

/// The blurred desktop behind the window. One view for the whole window, so
/// the system blurs once and nothing that moves is under a blur.
struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.identifier = NSUserInterfaceItemIdentifier("backdrop")
        // The clearest of the materials that still blur what is behind.
        view.material = .hudWindow
        view.blendingMode = TestRun.wallpaper == nil ? .behindWindow : .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The test wallpaper, drawn in the window.
struct TestWallpaper: View {
    let name: String

    var body: some View {
        if name.hasPrefix("/"), let image = NSImage(contentsOfFile: name) {
            GeometryReader { proxy in
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            }
        } else {
            let colors: [Color] = switch name {
            case "white": [.white, .white]
            case "black": [.black, .black]
            case "warm": [Color(nsColor: NSColor(hex: 0xFF9A6B)), Color(nsColor: NSColor(hex: 0x6B3FA0))]
            default: [Color(nsColor: NSColor(hex: 0x0B2A3F)), Color(nsColor: NSColor(hex: 0x2B6E8F))]
            }
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// The material of a panel inside the window. Newer systems have a glass
/// view of their own. Its class is looked up, because this SDK is older.
struct PanelMaterial: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSView {
        if let glass = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let view = glass.init(frame: .zero)
            if view.responds(to: Selector(("setCornerRadius:"))) {
                view.setValue(radius, forKey: "cornerRadius")
                return view
            }
        }
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The light behind the panels, from the colors of the logo. It only changes
/// when the state does, so it costs nothing while nothing happens.
struct Glow: View {
    enum Mood: Equatable { case calm, working, needsYou }

    let mood: Mood
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    static func mood(_ rows: [AgentRow]) -> Mood {
        if rows.contains(where: { $0.state == .needsYou }) { return .needsYou }
        return rows.contains(where: { $0.state == .working }) ? .working : .calm
    }

    private var pair: (Color, Color) {
        switch mood {
        case .calm: (Theme.violet, Theme.teal)
        case .working: (Theme.violet, Color(nsColor: NSColor(hex: 0x4AA8FF)))
        case .needsYou: (Theme.coral, Theme.violet)
        }
    }

    var body: some View {
        Aurora(
            colors: (NSColor(pair.0), NSColor(pair.1)), strength: scheme == .dark ? 0.55 : 0.42,
            moves: mood == .working && !still)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Two pools of light as layers. The render server moves them, so the app
/// does nothing while they drift.
struct Aurora: NSViewRepresentable {
    let colors: (NSColor, NSColor)
    let strength: CGFloat
    let moves: Bool

    final class LightView: NSView {
        let first = CAGradientLayer(), second = CAGradientLayer()
        var moving = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for pool in [first, second] {
                pool.type = .radial
                pool.startPoint = CGPoint(x: 0.5, y: 0.5)
                pool.endPoint = CGPoint(x: 1, y: 1)
                layer?.addSublayer(pool)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let side = max(bounds.width, bounds.height)
            first.frame = CGRect(x: bounds.maxX - side * 0.72, y: bounds.maxY - side * 0.5, width: side, height: side)
            second.frame = CGRect(x: -side * 0.38, y: -side * 0.5, width: side, height: side)
            CATransaction.commit()
        }

        func drift(_ on: Bool) {
            guard on != moving else { return }
            moving = on
            for (pool, x, y) in [(first, -160.0, -90.0), (second, 190.0, 110.0)] {
                pool.removeAnimation(forKey: "drift")
                guard on else { continue }
                let move = CABasicAnimation(keyPath: "transform")
                move.fromValue = CATransform3DIdentity
                move.toValue = CATransform3DMakeTranslation(x, y, 0)
                move.duration = 18
                move.autoreverses = true
                move.repeatCount = .infinity
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                // A drift this slow needs no more than 15 frames a second.
                move.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
                pool.add(move, forKey: "drift")
            }
        }
    }

    func makeNSView(context: Context) -> LightView { LightView() }

    func updateNSView(_ view: LightView, context: Context) {
        for (pool, color) in [(view.first, colors.0), (view.second, colors.1)] {
            pool.colors = [
                color.withAlphaComponent(strength).cgColor, color.withAlphaComponent(strength * 0.35).cgColor,
                color.withAlphaComponent(0).cgColor,
            ]
            pool.locations = [0, 0.45, 1]
        }
        view.drift(moves)
    }
}

/// A translucent panel: material, its own dense tint, an inner highlight at
/// the top and a hairline of light around it.
struct Panel<Content: View>: View {
    var opacity = Theme.panelOpacity
    var tint = Theme.panel
    var radius: CGFloat = 18
    @ViewBuilder let content: Content
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let light = scheme == .dark ? 0.34 : 0.95
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if !surfaces.isSolid { PanelMaterial(radius: radius) }
                    shape.fill(tint.opacity(surfaces.isSolid ? 1 : opacity))
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(scheme == .dark ? 0.07 : 0.4), .clear],
                            startPoint: .top, endPoint: .init(x: 0.5, y: 0.22)))
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: 14, y: 6)
            }
            .overlay {
                if surfaces.moreContrast {
                    shape.strokeBorder(Theme.text, lineWidth: 1)
                } else {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(light), .white.opacity(light * 0.25), .white.opacity(light * 0.4)],
                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
            }
    }
}

/// The logo as a shape.
struct MarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY)
        let glyph = Mark.glyph(in: rect, weight: Mark.stroke)
        return Path(glyph.copy(using: &flip) ?? glyph)
    }
}

struct MarkView: View {
    var height: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MarkShape()
            .fill(
                LinearGradient(
                    colors: scheme == .dark
                        ? [.white, Color(nsColor: NSColor(hex: 0x8FE9DC))]
                        : [Color(nsColor: NSColor(hex: 0x4A5BE8)), Color(nsColor: NSColor(hex: 0x0E9384))],
                    startPoint: .topTrailing, endPoint: .bottomLeading))
            .frame(width: height * 0.8, height: height)
            .accessibilityHidden(true)
    }
}

// MARK: Probes for the layout test

struct ProbeFrame: Equatable {
    var name: String
    var frame: CGRect
    var group: Int
}

struct ProbeKey: PreferenceKey {
    static var defaultValue: [ProbeFrame] { [] }
    static func reduce(value: inout [ProbeFrame], nextValue: () -> [ProbeFrame]) {
        value.append(contentsOf: nextValue())
    }
}

enum Probes {
    nonisolated(unsafe) static var on = false
}

extension View {
    /// Reports where this is drawn, in test runs only.
    @ViewBuilder func probe(_ name: String, group: Int = 0) -> some View {
        if Probes.on {
            background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ProbeKey.self,
                        value: [ProbeFrame(name: name, frame: proxy.frame(in: .global), group: group)])
                })
        } else {
            self
        }
    }
}
