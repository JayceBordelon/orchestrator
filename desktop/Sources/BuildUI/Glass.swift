import AppKit
import BuildCore
import SwiftUI

/// A run against a runtime of its own, which must not pass for the app.
enum TestRun {
    static let isOn = ProcessInfo.processInfo.environment["BUILD_RT_DESKTOP_DIR"] != nil
}

/// Whether glass is off: the user's own switch, or the system's.
struct SolidSurfaces: Equatable {
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var moreContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var chosen = Preferences.defaults.bool(forKey: "opaque")
    var isSolid: Bool { reduceTransparency || moreContrast || chosen }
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
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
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
        let strength = scheme == .dark ? 0.42 : 0.3
        ZStack {
            RadialGradient(
                colors: [pair.0.opacity(strength), .clear], center: .topTrailing, startRadius: 0,
                endRadius: 900)
            RadialGradient(
                colors: [pair.1.opacity(strength * 0.8), .clear], center: .bottomLeading,
                startRadius: 0, endRadius: 800)
        }
        .animation(still ? nil : .easeInOut(duration: 0.8), value: mood)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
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
        let light = scheme == .dark ? 0.26 : 0.9
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if !surfaces.isSolid { PanelMaterial(radius: radius) }
                    shape.fill(tint.opacity(surfaces.isSolid ? 1 : opacity))
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(scheme == .dark ? 0.05 : 0.35), .clear],
                            startPoint: .top, endPoint: .init(x: 0.5, y: 0.18)))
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
