import AppKit
import BuildCore
import SwiftUI

/// A run against a runtime of its own, which must not pass for the app.
enum TestRun {
    static let solid = isOn && ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SOLID"] == "1"
    static let isOn = bundledTestDirectory != nil || ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_DESKTOP_DIR"] != nil
}

extension TestRun {
    /// Seconds nobody has touched the Mac.
    static var idle: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static let patience = 600.0

    /// The screen belongs to the person at the Mac. A test run shows nothing
    /// on it, unless it was asked to and nobody has been there for a while.
    static let mayBeSeen = isOn && !isLocked
        && (inSession || ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_VISIBLE"] == "1" && idle >= patience)

    /// One run of all pictures, which the person at the Mac started.
    static let inSession = isOn && ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SESSION"] == "1"
    /// From here on any key or mouse move ends it.
    nonisolated(unsafe) static var untouchedSince = CACurrentMediaTime() + 3600

    static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session == nil || session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Whether the person kept off the Mac as agreed.
    static var isUntouched: Bool {
        if inSession { return idle >= CACurrentMediaTime() - untouchedSince }
        return idle >= 2
    }

    static let isHidden = isOn && !mayBeSeen

    /// Ends a visible run at the first touch.
    @MainActor
    static func leaveWhenTouched() {
        guard mayBeSeen else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            guard !isUntouched || isLocked else { return }
            MainActor.assumeIsolated {
                for window in NSApp.windows { window.orderOut(nil) }
                let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] ?? NSTemporaryDirectory()
                CaptureSession.leave(directory, isLocked ? "the screen was locked" : "someone touched the Mac")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// A window that can be outside every display, where it still draws and no one
/// sees it. A test run can not bring it anywhere else.
final class MainWindow: NSWindow {
    static let farAway = NSPoint(x: -40_000, y: -40_000)

    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect {
        TestRun.isHidden ? frame : super.constrainFrameRect(frame, to: screen)
    }

    override func setFrame(_ frame: NSRect, display: Bool) {
        super.setFrame(
            TestRun.isHidden ? NSRect(origin: Self.farAway, size: frame.size) : frame, display: display)
    }

    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(TestRun.isHidden ? Self.farAway : point)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if TestRun.isHidden { park() } else { super.makeKeyAndOrderFront(sender) }
    }

    override func orderFront(_ sender: Any?) {
        if TestRun.isHidden { park() } else { super.orderFront(sender) }
    }

    override func orderFrontRegardless() {
        if TestRun.isHidden { park() } else { super.orderFrontRegardless() }
    }

    override func miniaturize(_ sender: Any?) { if !TestRun.isHidden { super.miniaturize(sender) } }
    override func toggleFullScreen(_ sender: Any?) { if !TestRun.isHidden { super.toggleFullScreen(sender) } }

    /// Outside every display and not ordered in, in no list of windows.
    func park() {
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        isExcludedFromWindowsMenu = true
        ignoresMouseEvents = true
        setFrameOrigin(Self.farAway)
        // Not even ordered in: what no one sees is not drawn anyway.
        orderOut(nil)
    }
}

/// Whether glass is off: the user's own switch, or the system's.
struct SolidSurfaces: Equatable {
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var moreContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var chosen = Preferences.defaults.bool(forKey: "opaque")
    var terminal = Preferences.terminalDensity
    var isSolid: Bool { reduceTransparency || moreContrast || chosen || TestRun.solid }
    static let changed = Notification.Name("dev.build.desktop.surfaces")
}

private struct SolidKey: EnvironmentKey { static let defaultValue = SolidSurfaces() }

extension EnvironmentValues {
    var surfaces: SolidSurfaces {
        get { self[SolidKey.self] }
        set { self[SolidKey.self] = newValue }
    }
}

/// Clear glass over what is behind the window. Measured on the compositor,
/// the clear style of the system's glass keeps 65 to 84 percent of the
/// color of a wallpaper. Older systems get the material that keeps most.
/// Clear glass for AppKit hosts that keep it in place for as long as they live.
@MainActor
enum GlassView {
    static func make(radius: CGFloat) -> NSView {
        if let glass = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let view = glass.init(frame: .zero)
            if view.responds(to: Selector(("setStyle:"))) { view.setValue(1, forKey: "style") }
            if view.responds(to: Selector(("setCornerRadius:"))) { view.setValue(radius, forKey: "cornerRadius") }
            return view
        }
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }
}

struct ClearGlass: NSViewRepresentable {
    var radius: CGFloat = 0

    /// AppKit leaves a dozen objects behind for each glass view that was ever
    /// made, so the ones that are not in use are kept and used again.
    @MainActor
    enum Spare {
        static var views: [NSView] = []
        static var made = 0
        static let most = 64
    }

    func makeNSView(context: Context) -> NSView {
        if let glass = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let view: NSView
            if let spare = Spare.views.popLast() {
                view = spare
            } else {
                Spare.made += 1
                view = glass.init(frame: .zero)
                if view.responds(to: Selector(("setStyle:"))) { view.setValue(1, forKey: "style") }
            }
            if view.responds(to: Selector(("setCornerRadius:"))),
                view.value(forKey: "cornerRadius") as? CGFloat != radius
            {
                view.setValue(radius, forKey: "cornerRadius")
            }
            return view
        }
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        if radius > 0 {
            let mask = NSImage(
                size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false
            ) { rect in
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            view.maskImage = mask
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        guard NSClassFromString("NSGlassEffectView").map({ view.isKind(of: $0) }) == true else { return }
        // After SwiftUI took it out of its place.
        DispatchQueue.main.async {
            view.removeFromSuperview()
            guard Spare.views.count < Spare.most, !Spare.views.contains(view) else { return }
            view.isHidden = false
            view.alphaValue = 1
            Spare.views.append(view)
        }
    }
}

/// The blurred desktop behind the whole window.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme

    /// Each look gets the one that kept the most color when measured.
    var body: some View {
        if scheme == .dark { Blur() } else { ClearGlass() }
    }

    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

/// The even treatment of the whole window, see `Theme.dimDark`, and its own
/// color over it.
struct EvenDim: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let living = dark ? Theme.livingDark : Theme.livingLight
        ZStack {
            dark ? Theme.black.opacity(Theme.dimDark) : Theme.white.opacity(Theme.liftLight)
            LinearGradient(
                colors: living.map { Color(nsColor: NSColor(hex: $0.0)).opacity($0.1) },
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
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
        case .calm: (Theme.deep, Theme.teal)
        case .working: (Theme.teal, Theme.deep)
        case .needsYou: (Theme.warm, Theme.deep)
        }
    }

    var body: some View {
        Aurora(
            colors: (NSColor(pair.0), NSColor(pair.1)), strength: scheme == .dark ? 0.24 : 0.14,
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

/// A panel: a thin light tint with an edge that catches light. Its glass is
/// the window's, so nothing is blurred twice.
struct Panel<Content: View>: View {
    var solid = false
    var radius: CGFloat = 18
    @ViewBuilder let content: Content
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let light = scheme == .dark ? 0.5 : 1.0
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if surfaces.isSolid {
                        shape.fill(Theme.panel)
                    } else {
                        if solid {
                            ClearGlass(radius: radius)
                            shape.fill(Theme.panel.opacity(0.82))
                        }
                        shape.fill(Theme.white.opacity(Theme.tint))
                    }
                    shape.fill(
                        LinearGradient(
                            colors: [Theme.white.opacity(scheme == .dark ? 0 : 0.3), Theme.clear],
                            startPoint: .top, endPoint: .init(x: 0.5, y: 0.16)))
                }
                .shadow(color: Theme.black.opacity(0.18), radius: 16, y: 7)
            }
            .overlay {
                if surfaces.moreContrast {
                    shape.strokeBorder(Theme.text, lineWidth: Theme.Stroke.rim)
                } else {
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Theme.white.opacity(light), location: 0),
                                .init(color: Theme.white.opacity(0.08), location: 0.5),
                                .init(color: Theme.white.opacity(light * 0.45), location: 1),
                            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: Theme.Stroke.rim)
                }
            }
    }
}

/// The logo as a shape, drawn for the size it has.
struct MarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY)
        let glyph = Mark.glyph(in: rect, size: min(rect.width, rect.height))
        return Path(glyph.copy(using: &flip) ?? glyph)
    }
}

/// The logo without its tile: gold at the head, teal round to the tail.
struct MarkView: View {
    var height: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MarkShape()
            .fill(
                AngularGradient(
                    stops: Theme.mark(dark: scheme == .dark), center: .center,
                    startAngle: .degrees(-72), endAngle: .degrees(288)))
            .frame(width: height, height: height)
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
    nonisolated(unsafe) static var last: [ProbeFrame] = []
    /// By the host they are in, in its own coordinates.
    nonisolated(unsafe) static var hosts: [String: [ProbeFrame]] = [:]
}

extension View {
    /// Reports where this is drawn, in test runs only.
    @ViewBuilder func probe(_ name: String, group: Int = 0) -> some View {
        if Probes.on {
            background(
                GeometryReader { proxy in
                    Theme.clear.preference(
                        key: ProbeKey.self,
                        value: [ProbeFrame(name: name, frame: proxy.frame(in: .global), group: group)])
                })
        } else {
            self
        }
    }
}
