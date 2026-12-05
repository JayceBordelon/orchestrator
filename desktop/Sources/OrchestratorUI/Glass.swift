import AppKit
import OrchestratorCore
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
class MainWindow: NSWindow {
    /// Larger text needs a larger window, so it grows where it is too small.
    /// The least it can be, which is more on a project.
    var least: (CGFloat) -> CGSize = Crew.least

    func fitText(_ scale: CGFloat) {
        minSize = least(scale)
        let wide = max(frame.width, minSize.width), tall = max(frame.height, minSize.height)
        guard wide > frame.width || tall > frame.height, !styleMask.contains(.fullScreen) else { return }
        // Its top stays where it is.
        setFrame(NSRect(x: frame.minX, y: frame.maxY - tall, width: wide, height: tall), display: true)
    }

    /// Where a window goes whose screen is another now: moved and made smaller as
    /// little as it takes, or in the middle where it was not on it at all.
    static func frame(_ frame: NSRect, on screen: NSRect, least: NSSize) -> NSRect {
        let size = NSSize(
            width: max(min(frame.width, screen.width), least.width),
            height: max(min(frame.height, screen.height), least.height))
        guard frame.intersects(screen) else {
            return NSRect(x: screen.midX - size.width / 2, y: max(screen.midY - size.height / 2, screen.maxY - max(size.height, screen.height)), width: size.width, height: size.height)
        }
        // Its top is never above the screen, so it can be taken hold of.
        let x = max(min(frame.minX, screen.maxX - size.width), screen.minX)
        let y = min(max(frame.maxY - size.height, screen.minY), screen.maxY - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    static let farAway = NSPoint(x: -40_000, y: -40_000)

    /// A new window comes in: it fades up on the curve as it comes to the front, so
    /// the stage and its rail are never seen to pop in. At once with motion reduced.
    func comeIn(reduced: Bool) {
        fadeIn(reduced: reduced)
        makeKeyAndOrderFront(nil)
    }

    func fadeIn(reduced: Bool) {
        alphaValue = reduced ? 1 : 0
        Stage.Motion.fade(self, to: 1, Stage.Motion.panel, reduced: reduced)
    }

    private var lookWatch: NSKeyValueObservation?

    /// Light and dark cross over in the whole window, the editor's page with it.
    func watchLook() {
        lookWatch = observe(\.effectiveAppearance, options: [.old, .new]) { window, change in
            guard change.oldValue?.name != change.newValue?.name else { return }
            MainActor.assumeIsolated {
                window.crossLook(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, seen: window.occlusionState.contains(.visible))
            }
        }
    }

    /// What was drawn in the look before fades into what is drawn in the new one, in
    /// the time of a panel on the curve. Core Animation does it, SwiftUI draws nothing
    /// more. Not where nobody sees it, and not with motion reduced.
    func crossLook(reduced: Bool, seen: Bool) {
        guard seen, !reduced, !Stage.Motion.still, let layer = contentView?.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Stage.Motion.panel
        fade.timingFunction = Stage.Motion.timing
        // Core Animation keeps every transition under this one key.
        layer.add(fade, forKey: kCATransition)
    }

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

    /// The window's own buttons stand in the middle of the title bar. AppKit puts
    /// them back on its own layout, so this follows each.
    func placeButtons() {
        guard !styleMask.contains(.fullScreen) else { return }
        let first = Crew.buttons
        for (index, kind) in [ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = standardWindowButton(kind), let bar = button.superview else { continue }
            let x = first.x + CGFloat(index) * 20 - button.frame.width / 2
            let y = bar.bounds.height - first.y - button.frame.height / 2
            let origin = NSPoint(x: x, y: max(0, y))
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        placeButtons()
    }

    /// Outside every display, in no list of windows, and not ordered in, except in a run
    /// that proves from outside what the window shows (a stage trace).
    func park() {
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        isExcludedFromWindowsMenu = true
        ignoresMouseEvents = true
        setFrameOrigin(Self.farAway)
        if Self.drawsParked {
            orderInNowhere()
        } else {
            // Not even ordered in: what no one sees is not drawn anyway.
            orderOut(nil)
        }
    }

    /// A window ordered out makes its editor page hidden to itself: WebKit stops its
    /// frames, and glides and their timings come from a page that does not draw (UX-41,
    /// UX-46). A traced run orders it in where no display is, so it draws as for a person.
    static var drawsParked: Bool { TestRun.isHidden && StageTrace.folder != nil }

    /// Ordered in far outside every display, never where one is.
    func orderInNowhere() {
        guard TestRun.isHidden else { return }
        setFrameOrigin(Self.farAway)
        super.orderFrontRegardless()
        if frame.minX > -10_000 || screen != nil { orderOut(nil) }
    }
}

/// Whether glass is off: the user's own switch, or the system's.
struct SolidSurfaces: Equatable {
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var moreContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var isSolid: Bool { reduceTransparency || moreContrast || TestRun.solid }
    static let changed = Notification.Name("dev.orchestrator.desktop.surfaces")
}

private struct SolidKey: EnvironmentKey { static let defaultValue = SolidSurfaces() }

extension EnvironmentValues {
    var surfaces: SolidSurfaces {
        get { self[SolidKey.self] }
        set { self[SolidKey.self] = newValue }
    }
}

/// What lies over everything, like the palette. Text is read on it, so it is
/// solid.
struct Panel<Content: View>: View {
    var radius = Theme.Radius.panel
    @ViewBuilder let content: Content
    @Environment(\.surfaces) private var surfaces

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .clipShape(shape)
            .background(shape.fill(Theme.panel))
            .overlay(shape.strokeBorder(surfaces.moreContrast ? Theme.text : Theme.line, lineWidth: Theme.Stroke.rim))
    }
}

/// The logo without its tile: gold at the head, teal round to the tail, with the
/// light it gives off.
struct MarkView: View {
    var height: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    private struct Fine: Shape {
        func path(in rect: CGRect) -> Path {
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY)
            let mark = Mark.fine(in: rect)
            return Path(mark.copy(using: &flip) ?? mark)
        }
    }

    private var head: CGPoint {
        let at = Mark.head(in: CGRect(x: 0, y: 0, width: height, height: height))
        return CGPoint(x: at.x, y: height - at.y)
    }

    var body: some View {
        let light = scheme == .dark ? 1.0 : 0.35
        Fine()
            .fill(
                AngularGradient(
                    stops: Theme.mark(dark: scheme == .dark), center: .center,
                    startAngle: .degrees(-72), endAngle: .degrees(288)))
            .shadow(color: Theme.accent.opacity(0.45 * light), radius: height * 0.09)
            .overlay {
                RadialGradient(
                    colors: [Theme.headLight.opacity(0.75 * light), Theme.headLight.opacity(0.22 * light), Theme.headLight.opacity(0)],
                    center: .center, startRadius: 0, endRadius: height * 0.16)
                .frame(width: height * 0.32, height: height * 0.32)
                .position(head)
            }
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
