import AppKit
import BuildCore

/// For test runs only. With `ORCHESTRATOR_RT_UI_SHOTS` set, SIGUSR1 writes a picture
/// of the app's own window there, and the numbers of the run beside it.
@MainActor
enum TestHooks {
    private static var signalSource: DispatchSourceSignal?
    fileprivate static var shots = 0

    static func install(_ delegate: AppDelegate, window: @escaping @MainActor () -> NSWindow?) {
        guard let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] else { return }
        Probes.on = true
        if TestRun.mayBeSeen, let name = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_WALLPAPER"] {
            wallpaper = makeWallpaper(name, under: window())
        }
        if TestRun.inSession {
            CaptureSession.start(window, into: directory)
            return
        }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { capture(window(), into: directory) }
        }
        source.resume()
        signalSource = source
        signal(SIGUSR2, SIG_IGN)
        let gate = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        gate.setEventHandler {
            MainActor.assumeIsolated { runGate(window(), into: directory) }
        }
        gate.resume()
        gateSource = gate
        FrameMeter.shared.start()
    }

    fileprivate static var wallpaper: NSWindow?
    private static var gateSource: DispatchSourceSignal?

    /// Changes one thing after the other in the running window and back. After
    /// each the window has to look as it did before, and nothing in between
    /// may be blank. The pictures are named after what was changed.
    private static func runGate(_ window: NSWindow?, into directory: String) {
        guard let window else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            func snap(_ name: String) async {
                await wait(900)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-o", "-l\(window.windowNumber)", "\(directory)/\(name).png"]
                await withCheckedContinuation { done in
                    process.terminationHandler = { _ in done.resume() }
                    do { try process.run() } catch { done.resume() }
                }
            }
            let frame = window.frame
            let apply = { NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil) }
            await snap("00-before")
            let look = NSApp.appearance
            let other = look?.name == .aqua ? NSAppearance.Name.darkAqua : .aqua
            NSApp.appearance = NSAppearance(named: other)
            await snap("01-theme-changed")
            NSApp.appearance = look
            await snap("01-theme-back")
            let scale = Preferences.textScale
            Preferences.textScale = 1.6; apply()
            await snap("02-text-largest")
            Preferences.textScale = scale; apply()
            await snap("02-text-back")
            let font = Preferences.fontSize
            Preferences.fontSize = font + 5; apply()
            await snap("03-font-larger")
            Preferences.fontSize = font; apply()
            await snap("03-font-back")
            let density = Preferences.terminalDensity
            Preferences.terminalDensity = 1; apply()
            await snap("04-opaque")
            Preferences.terminalDensity = density; apply()
            await snap("04-opaque-back")
            Preferences.defaults.set(true, forKey: "opaque"); apply()
            await snap("05-solid")
            Preferences.defaults.set(false, forKey: "opaque"); apply()
            await snap("05-solid-back")
            // A drag both ways, with pictures while it moves.
            for step in 0..<24 {
                let t = step < 12 ? CGFloat(step) : CGFloat(24 - step)
                window.setFrame(
                    NSRect(x: frame.minX, y: frame.minY, width: frame.width - t * 34, height: frame.height - t * 22),
                    display: true)
                await wait(30)
                if step % 5 == 3 { await snap("06-resizing-\(step)") }
            }
            window.setFrame(frame, display: true)
            await wait(600)
            await snap("06-resize-back")
            window.orderOut(nil)
            await wait(1200)
            window.orderBack(nil)
            await snap("07-hidden-back")
            if nobodyIsHere() {
                window.miniaturize(nil)
                await wait(1800)
                window.deminiaturize(nil)
                window.orderBack(nil)
                await wait(1500)
                await snap("08-minimised-back")
                window.toggleFullScreen(nil)
                await wait(3000)
                await snap("09-fullscreen")
                window.toggleFullScreen(nil)
                await wait(3000)
                await snap("09-fullscreen-back")
            } else {
                Log.shared.info("gate: minimise and full screen skipped, someone is at the Mac")
            }
            Log.shared.info("gate: done")
        }
    }

    /// A colored window right behind the app's own, to judge the glass on.
    fileprivate static func makeWallpaper(_ name: String, under window: NSWindow?) -> NSWindow? {
        guard let window else { return nil }
        let back = NSWindow(
            contentRect: NSScreen.screens.first?.frame ?? window.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        back.ignoresMouseEvents = true
        back.isReleasedWhenClosed = false
        let colors: [NSColor]
        switch name {
        case "warm": colors = [NSColor(hex: 0xFF9A6B), NSColor(hex: 0x6B3FA0), NSColor(hex: 0x1B2B5E)]
        case "red": colors = [NSColor(hex: 0xE8452C), NSColor(hex: 0xE8452C)]
        case "green": colors = [NSColor(hex: 0x2FA84F), NSColor(hex: 0x2FA84F)]
        case "blue": colors = [NSColor(hex: 0x2C6BE8), NSColor(hex: 0x2C6BE8)]
        case "yellow": colors = [NSColor(hex: 0xF2B22E), NSColor(hex: 0xF2B22E)]
        case "split": colors = [NSColor(hex: 0x2C6BE8), NSColor(hex: 0xF2B22E)]
        case "white": colors = [.white, .white]
        case "black": colors = [.black, .black]
        default: colors = [NSColor(hex: 0x0B2A3F), NSColor(hex: 0x2B6E8F), NSColor(hex: 0x2B1B4B)]
        }
        let view = NSView(frame: back.frame)
        view.wantsLayer = true
        if name.hasPrefix("/"), let image = NSImage(contentsOfFile: name) {
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
            view.layer = layer
        } else {
            let layer = CAGradientLayer()
            layer.colors = colors.map(\.cgColor)
            if name == "split" { layer.locations = [0.499, 0.501] }
            layer.startPoint = CGPoint(x: 0, y: 1)
            layer.endPoint = CGPoint(x: 1, y: 0)
            view.layer = layer
        }
        back.contentView = view
        back.title = "TEST"
        // In front for the seconds the picture takes, and never the focus. Not
        // at all while someone is at the Mac.
        guard nobodyIsHere() else {
            Log.shared.error("no test window in front: someone is at the Mac")
            return nil
        }
        back.level = .floating
        window.level = .floating
        back.orderFrontRegardless()
        window.orderFrontRegardless()
        if !TestRun.inSession { DispatchQueue.main.asyncAfter(deadline: .now() + 40) { NSApp.terminate(nil) } }
        return back
    }

    /// No input of any kind for a minute. The screen is not ours to use while
    /// the person it belongs to is at it.
    fileprivate static func nobodyIsHere() -> Bool {
        TestRun.mayBeSeen && !TestRun.isLocked
            && (TestRun.inSession ? TestRun.isUntouched : TestRun.idle >= TestRun.patience - 120)
    }

    /// Whether every window in front of this region is one of this process.
    /// The screen belongs to someone else, so a picture of anything but the
    /// test window may never be taken.
    fileprivate static func ownsRegion(of window: NSWindow) -> Bool {
        guard window.isVisible, let wallpaper, wallpaper.isVisible,
            NSScreen.screens.first.map({ wallpaper.frame.contains($0.frame) }) == true,
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let screen = NSScreen.screens[0].frame
        let region = CGRect(
            x: window.frame.minX, y: screen.height - window.frame.maxY, width: window.frame.width,
            height: window.frame.height)
        // Front to back, up to the test window itself.
        for entry in list {
            if entry[kCGWindowNumber as String] as? Int == window.windowNumber { return true }
            guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            let mine = entry[kCGWindowOwnerPID as String] as? Int32 == getpid()
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1
            if !mine && alpha > 0 && rect.intersects(region) { return false }
        }
        return false
    }

    fileprivate static func capture(_ window: NSWindow?, into directory: String) {
        guard let window else { return }
        // The compositor's own picture of the region, which is the only one
        // that has the desktop behind the glass.
        // Without a backdrop only this window is taken, by its number, so what
        // else is on the screen can not be in it.
        let byNumber = wallpaper == nil
        guard byNumber || nobodyIsHere() else {
            return Log.shared.error("no picture: someone is at the Mac")
        }
        guard byNumber || ownsRegion(of: window) else {
            return Log.shared.error("no picture: something else is in front of the test window")
        }
        let screen = NSScreen.screens[0].frame
        let file = NSTemporaryDirectory() + "build-test-\(getpid()).png"
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = byNumber ? ["-x", "-o", "-l\(window.windowNumber)", file] : [
            "-x", "-R",
            "\(Int(window.frame.minX)),\(Int(screen.height - window.frame.maxY)),\(Int(window.frame.width)),\(Int(window.frame.height))",
            file,
        ]
        try? capture.run()
        capture.waitUntilExit()
        defer { try? FileManager.default.removeItem(atPath: file) }
        // Something may have come in front while the picture was taken.
        guard byNumber || (ownsRegion(of: window) && nobodyIsHere()) else {
            return Log.shared.error("picture thrown away: something came in front")
        }
        guard let data = FileManager.default.contents(atPath: file), let source = NSBitmapImageRep(data: data),
            let image = source.cgImage
        else { return Log.shared.error("no picture of the window") }
        shots += 1
        var lines = ""
        for host in TerminalHost.live {
            for (row, rect) in host.rowRects() {
                lines += "\(host.paneID) \(row) \(rect.minX) \(rect.minY) \(rect.width) \(rect.height)\n"
            }
        }
        for probe in Probes.last where probe.name == "row" || probe.name == "panel" {
            lines += "\(probe.name) \(probe.group) \(probe.frame.minX) \(probe.frame.minY) \(probe.frame.width) \(probe.frame.height)\n"
        }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? "\(window.frame.width) \(window.frame.height)\n\(lines)".write(
            toFile: "\(directory)/window-\(shots).rows", atomically: true, encoding: .utf8)
        let bitmap = NSBitmapImageRep(cgImage: image)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "\(directory)/window-\(shots).png"))
    }
}

/// How long the main thread is away, measured by a timer that should fire
/// every 8 ms. A late tick is a frame the interface could not draw.
@MainActor
final class FrameMeter {
    static let shared = FrameMeter()
    private var last = CACurrentMediaTime()
    private var gaps: [Double] = []
    private var timer: Timer?
    private var echoes: [Double] = []

    func start() {
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func echo(_ seconds: Double) { echoes.append(seconds) }

    private func tick() {
        let now = CACurrentMediaTime()
        gaps.append(now - last)
        last = now
        guard gaps.count >= 1200 else { return }
        let sorted = gaps.sorted()
        let missed = gaps.filter { $0 > 1.0 / 60 + 0.002 }.count
        var line = String(
            format: "frames: p50 %.1f ms, p99 %.1f ms, max %.1f ms, over 18.7 ms %d of %d",
            sorted[600] * 1000, sorted[1188] * 1000, sorted[1199] * 1000, missed, gaps.count)
        if !echoes.isEmpty {
            let e = echoes.sorted()
            line += String(
                format: ", echo p50 %.1f ms, p95 %.1f ms, max %.1f ms of %d", e[e.count / 2] * 1000,
                e[e.count * 95 / 100] * 1000, e[e.count - 1] * 1000, e.count)
        }
        Log.shared.info(line)
        gaps.removeAll(keepingCapacity: true)
        echoes.removeAll()
    }
}

/// All pictures that need the screen, one after the other, in one run that the
/// person started. Before each the screen has to be unlocked, the backdrop has
/// to cover it and the window has to be in front. Any touch ends the run.
@MainActor
enum CaptureSession {
    private static var report: [String] = []
    private static var video: Process?

    static func start(_ window: @escaping @MainActor () -> NSWindow?, into directory: String) {
        Task { @MainActor in
            guard TestRun.mayBeSeen, let window = window() as? MainWindow else { return leave(directory, "not allowed") }
            await countdown(window)
            TestRun.untouchedSince = CACurrentMediaTime()
            await run(window, directory)
            leave(directory, "done")
        }
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    /// Five seconds to take the hands off, in the window itself.
    private static func countdown(_ window: NSWindow) async {
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 150), styleMask: [.titled], backing: .buffered,
            defer: false)
        panel.title = "TEST"
        panel.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 20, y: 25, width: 480, height: 100)
        label.alignment = .center
        label.maximumNumberOfLines = 3
        panel.contentView?.addSubview(label)
        panel.center()
        panel.orderFrontRegardless()
        for second in stride(from: 5, through: 1, by: -1) {
            label.stringValue = "Pictures start in \(second) seconds.\nPlease do not touch the Mac. Any key or mouse move stops it."
            await wait(1)
        }
        panel.orderOut(nil)
    }

    private static func show(_ name: String, _ look: String, _ window: NSWindow) async -> Bool {
        TestHooks.wallpaper?.orderOut(nil)
        NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
        TestHooks.wallpaper = TestHooks.makeWallpaper(name, under: window)
        // Glass takes a moment to see what is behind it.
        await wait(1.3)
        return TestHooks.wallpaper != nil
    }

    private static func picture(_ name: String, _ window: NSWindow, _ directory: String) {
        let folder = "\(directory)/\(name)"
        TestHooks.shots = 0
        TestHooks.capture(window, into: folder)
        let there = FileManager.default.fileExists(atPath: "\(folder)/window-1.png")
        report.append("\(there ? "ok" : "MISSING") \(name)")
    }

    private static func run(_ window: MainWindow, _ directory: String) async {
        window.setFrame(NSScreen.screens[0].visibleFrame.insetBy(dx: 60, dy: 40), display: true)
        let backdrops = ["red", "green", "blue", "yellow", "white", "black", "/System/Library/CoreServices/DefaultDesktop.heic"]
        for look in ["dark", "light"] {
            for backdrop in backdrops {
                guard await show(backdrop, look, window) else { report.append("MISSING \(look) \(backdrop)"); continue }
                picture("contrast-\(look)-\(backdrop.hasPrefix("/") ? "photo" : backdrop)", window, directory)
            }
        }
        // Light on strands, from real events the script makes meanwhile.
        _ = await show("warm", "dark", window)
        await film(window, directory, seconds: 24)
        // Nothing moves any more, so nothing may be drawn.
        await wait(6)
        let before = StrandView.drawn
        await wait(10)
        report.append("strand frames in 10 idle seconds: \(StrandView.drawn - before)")
        // Minimise and full screen, each has to come back as it was.
        picture("state-before", window, directory)
        window.level = .normal
        window.miniaturize(nil)
        await wait(2)
        window.deminiaturize(nil)
        window.level = .floating
        window.orderFrontRegardless()
        await wait(2)
        picture("state-minimised-back", window, directory)
        window.level = .normal
        window.toggleFullScreen(nil)
        await wait(3)
        fullScreenPicture(window, "\(directory)/state-fullscreen.png")
        window.toggleFullScreen(nil)
        await wait(3)
        window.level = .floating
        window.orderFrontRegardless()
        await wait(1)
        picture("state-fullscreen-back", window, directory)
    }

    /// Only this window, by its number.
    private static func fullScreenPicture(_ window: NSWindow, _ file: String) {
        guard !TestRun.isLocked, TestRun.isUntouched else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", file]
        try? process.run()
        process.waitUntilExit()
        report.append("\(FileManager.default.fileExists(atPath: file) ? "ok" : "MISSING") state-fullscreen")
    }

    private static func film(_ window: NSWindow, _ directory: String, seconds: Int) async {
        guard TestHooks.nobodyIsHere(), TestHooks.ownsRegion(of: window) else {
            report.append("MISSING film")
            return
        }
        let screen = NSScreen.screens[0].frame
        let file = "\(directory)/strands.mov"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = [
            "-x", "-V", "\(seconds)", "-R",
            "\(Int(window.frame.minX)),\(Int(screen.height - window.frame.maxY)),\(Int(window.frame.width)),\(Int(window.frame.height))",
            file,
        ]
        video = process
        let drawn = StrandView.drawn
        let begin = CACurrentMediaTime()
        StrandView.gaps = []
        do { try process.run() } catch {
            report.append("MISSING film")
            return
        }
        FileManager.default.createFile(atPath: "\(directory)/FILMING", contents: nil)
        while process.isRunning, CACurrentMediaTime() - begin < Double(seconds) + 8 {
            // Thrown away when anything comes in front or someone touches the Mac.
            guard TestHooks.nobodyIsHere(), TestHooks.ownsRegion(of: window) else {
                process.terminate()
                process.waitUntilExit()
                try? FileManager.default.removeItem(atPath: file)
                report.append("THROWN AWAY film")
                return
            }
            await wait(0.1)
        }
        if process.isRunning { process.terminate() }
        let gaps = StrandView.gaps.sorted()
        report.append("\(FileManager.default.fileExists(atPath: file) ? "ok" : "MISSING") film")
        if gaps.count > 20 {
            report.append(String(
                format: "strand frames %d, gap p50 %.1f ms, p99 %.1f ms, max %.1f ms", StrandView.drawn - drawn,
                gaps[gaps.count / 2] * 1000, gaps[gaps.count * 99 / 100] * 1000, gaps[gaps.count - 1] * 1000))
        }
    }

    /// Takes everything off the screen, whatever happened.
    static func leave(_ directory: String, _ why: String) {
        video?.terminate()
        for window in NSApp.windows { window.orderOut(nil) }
        report.append("ended: \(why)")
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? (report.joined(separator: "\n") + "\n").write(
            toFile: "\(directory)/report.txt", atomically: true, encoding: .utf8)
        Log.shared.flush()
        exit(0)
    }
}
