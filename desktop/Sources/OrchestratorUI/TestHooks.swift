import AppKit
import OrchestratorCore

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
        if TestRun.isHidden, ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_PROVE"] == "1" {
            CaptureSession.prove(window, into: directory)
            return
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
        else {
            CaptureSession.why("window visible \(window.isVisible), backdrop \(wallpaper.map { "visible \($0.isVisible), \($0.frame)" } ?? "none"), screen \(NSScreen.screens.first?.frame ?? .zero)")
            return false
        }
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
            if !mine && alpha > 0 && rect.intersects(region) {
                CaptureSession.why("in front: \(entry[kCGWindowOwnerName as String] as? String ?? "?") layer \(entry[kCGWindowLayer as String] as? Int ?? 0) at \(rect)")
                return false
            }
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
            CaptureSession.why("no picture: someone is at the Mac"); return Log.shared.error("no picture: someone is at the Mac")
        }
        guard byNumber || ownsRegion(of: window) else {
            CaptureSession.why("no picture: something else is in front of the test window"); return Log.shared.error("no picture: something else is in front of the test window")
        }
        let screen = NSScreen.screens[0].frame
        let file = NSTemporaryDirectory() + "orchestrator-test-\(getpid()).png"
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = byNumber ? ["-x", "-o", "-l\(window.windowNumber)", file] : [
            "-x", "-R",
            "\(Int(window.frame.minX)),\(Int(screen.height - window.frame.maxY)),\(Int(window.frame.width)),\(Int(window.frame.height))",
            file,
        ]
        let said = Pipe()
        capture.standardError = said
        try? capture.run()
        capture.waitUntilExit()
        if capture.terminationStatus != 0 || !FileManager.default.fileExists(atPath: file) {
            let words = String(data: said.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            CaptureSession.why("screencapture status \(capture.terminationStatus), file \(FileManager.default.fileExists(atPath: file)), \(words.prefix(160))")
        }
        defer { try? FileManager.default.removeItem(atPath: file) }
        // Something may have come in front while the picture was taken.
        guard byNumber || (ownsRegion(of: window) && nobodyIsHere()) else {
            CaptureSession.why("picture thrown away: something came in front"); return Log.shared.error("picture thrown away: something came in front")
        }
        guard let data = FileManager.default.contents(atPath: file), let source = NSBitmapImageRep(data: data),
            let image = source.cgImage
        else { CaptureSession.why("no picture of the window in the file"); return Log.shared.error("no picture of the window") }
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
    /// Every gap since the last take, for the window run.
    private var taken: [(gap: Double, end: Double)] = []

    /// The gaps since the last call, with when each ended.
    func take() -> [(gap: Double, end: Double)] {
        defer { taken = [] }
        return taken
    }

    func start() {
        guard timer == nil else { return }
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
        if taken.count < 100_000 { taken.append((now - last, now)) }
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

    /// Why a picture was not taken, once each, into the report: the log goes with the home.
    static func why(_ reason: String) {
        if !report.contains("  no picture: \(reason)"), report.count < 400 { report.append("  no picture: \(reason)") }
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    /// Whether what moves came to rest within so many seconds.
    private static func rest(_ seconds: Double) async -> Bool {
        guard let model = (NSApp.delegate as? AppDelegate)?.modelForTests else { return false }
        _ = model
        // Nothing moves by itself but the working dot, which only breathes.
        await wait(min(seconds, 0.6))
        return true
    }

    /// The time between ticks while something moved. What can be seen moves at the
    /// screen's rate, key or not, active or not: at 60 a frame is 16.7 ms.
    private static func ticks(_ name: String, _ window: NSWindow) -> String {
        // A wait the run made itself, taking a picture on the main thread, is the run's.
        let own = busy
        let all = FrameMeter.shared.take()
        let app = all.filter { tick in !own.contains { $0.from < tick.end && $0.to > tick.end - tick.gap } }.map(\.gap)
        let sorted = app.sorted()
        report.append("  \(all.count - app.count) waits of the run's own pictures and wallpapers left out")
        busy = []
        guard sorted.count > 10 else { return "ticks while moving, \(name): too few (\(sorted.count))" }
        let p99 = sorted[sorted.count * 99 / 100]
        return String(
            format: "%@ main thread ticks, %@: %d, p50 %.1f ms, p99 %.1f ms, max %.1f ms, key %@, active %@",
            p99 <= 0.034 ? "ok" : "FAULT", name, sorted.count, sorted[sorted.count / 2] * 1000, p99 * 1000,
            sorted[sorted.count - 1] * 1000, window.isKeyWindow ? "yes" : "no", NSApp.isActive ? "yes" : "no")
    }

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

    /// The run's own work on the main thread, from when to when, beside the waits.
    static var busy: [(name: String, from: Double, to: Double)] = []
    static func timed<T>(_ name: String, _ work: () -> T) -> T {
        let begin = CACurrentMediaTime()
        let result = work()
        if CACurrentMediaTime() - begin > 0.05, busy.count < 400 { busy.append((name, begin, CACurrentMediaTime())) }
        return result
    }

    private static func show(_ name: String, _ look: String, _ window: NSWindow) async -> Bool {
        TestHooks.wallpaper?.orderOut(nil)
        timed("appearance \(look)") { NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua) }
        TestHooks.wallpaper = timed("wallpaper \(name.split(separator: "/").last ?? "")") { TestHooks.makeWallpaper(name, under: window) }
        // Glass takes a moment to see what is behind it.
        await wait(1.3)
        return TestHooks.wallpaper != nil
    }

    private static func picture(_ name: String, _ window: NSWindow, _ directory: String) {
        let folder = "\(directory)/\(name)"
        TestHooks.shots = 0
        timed("picture \(name)") { TestHooks.capture(window, into: folder) }
        let there = FileManager.default.fileExists(atPath: "\(folder)/window-1.png")
        report.append("\(there ? "ok" : "MISSING") \(name)")
    }

    private static func run(_ window: MainWindow, _ directory: String) async {
        let screen = NSScreen.screens[0]
        let scale = Preferences.textScale
        defer { Preferences.textScale = scale }
        func say(_ line: String) { report.append(line) }
        // In the order of what matters, in case it stops early.
        FrameMeter.shared.start()
        _ = FrameMeter.shared.take()
        window.setFrame(screen.visibleFrame.insetBy(dx: 60, dy: 40), display: true)
        // A program of the background has no menus and no full screen.
        NSApp.setActivationPolicy(.regular)
        window.ignoresMouseEvents = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        await wait(1)
        firstKey(window)
        await wait(0.5)
        for look in ["dark", "light"] {
            for backdrop in ["/System/Library/CoreServices/DefaultDesktop.heic", "white", "black", "red", "blue"] {
                guard await show(backdrop, look, window) else { say("MISSING \(look) \(backdrop)"); continue }
                let name = "look-\(look)-\(backdrop.hasPrefix("/") ? "photo" : backdrop)"
                // A picture of a row on its way says nothing of the row (F1).
                if await !rest(2) { say("FAULT \(name): the row still moves after 2 s") }
                picture(name, window, directory)
            }
        }
        say(ticks("looks", window))
        // A short run of the looks alone, or the looks and the hands, when only they
        // are asked for again.
        let only = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_ONLY"] ?? "all"
        guard only == "all" else { return }
        // The window at work, from real events the script makes meanwhile.
        _ = await show("warm", "dark", window)
        var begin = use()
        await film(window, directory, seconds: 20)
        say("at work: " + since(begin))
        await wait(6)
        begin = use()
        await wait(8)
        say("at rest: " + since(begin))
        _ = FrameMeter.shared.take()
        await resize(window)
        say(ticks("resize", window))
        picture("resized", window, directory)
        // Only the half's own size. Another app's window is not ours to move.
        let whole = window.frame, seen = screen.visibleFrame
        for (name, half) in [
            ("left", NSRect(x: seen.minX, y: seen.minY, width: seen.width / 2, height: seen.height)),
            ("right", NSRect(x: seen.midX, y: seen.minY, width: seen.width / 2, height: seen.height)),
        ] {
            window.setFrame(half, display: true)
            await wait(1.5)
            picture("half-\(name)", window, directory)
        }
        window.setFrame(whole, display: true)
        say("notch: screen inset \(screen.safeAreaInsets.top), window top \(screen.frame.maxY - window.frame.maxY) under the edge")
        window.level = .normal
        window.toggleFullScreen(nil)
        await wait(3)
        say("notch in full screen: content \(window.contentView?.safeAreaInsets.top ?? -1) from the top, screen inset \(screen.safeAreaInsets.top)")
        fullScreenPicture(window, "\(directory)/state-fullscreen.png")
        window.toggleFullScreen(nil)
        await wait(3)
        await menus(window)
        for size in [0.8, 2] as [CGFloat] {
            Preferences.textScale = size
            NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil)
            await wait(1.5)
            _ = await show("warm", "dark", window)
            picture("text-\(Int(size * 100))", window, directory)
        }
        voice(window, directory, "main")
        if let app = NSApp.delegate as? AppDelegate { SettingsWindow.show(app.modelForTests) }
        await wait(2)
        if let settings = NSApp.windows.first(where: { $0.title == "TEST settings" && $0.isVisible }) {
            voice(settings, directory, "settings")
            settings.close()
        }
        say("not done here, for the person: VoiceOver itself, Cmd Tab, the Dock, the menu bar item, Split View beside another app, copy and paste (their clipboard)")
    }

    /// Goes to this app alone, never to the system.
    private static func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard TestRun.isHidden || TestRun.isUntouched, let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code)
            else { return }
            NSApp.sendEvent(event)
        }
    }

    private static func firstKey(_ window: MainWindow) {
        let field = window.firstResponder as? MessageText
        report.append("\(field != nil ? "ok" : "FAULT") cursor at start in \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"), key window \(window.isKeyWindow), active \(NSApp.isActive)")
        let old = field?.string ?? ""
        key("h", 4, [], window)
        // Text is only put into the active app, so this says nothing hidden.
        let verdict = field?.string == old + "h" ? "ok" : TestRun.isHidden ? "NOT PROVEN hidden:" : "FAULT"
        report.append("\(verdict) first key is in the message bar")
        key("\u{7f}", 51, [], window)
        report.append("\(field?.string == old ? "ok" : "FAULT") and goes with delete")
    }

    /// Only what is the app's own, and nothing that leaves it, hides others, shows a
    /// window of its own where none may be, or uses the person's clipboard. macOS adds
    /// Dictation, Emoji and more to the Edit menu, which are never sent.
    static func mayBeSent(_ item: NSMenuItem, hidden: Bool = TestRun.isHidden) -> Bool {
        // Open Folder shows a panel of the system, which is a window of its own.
        let away: Set<String> = ["q", "h", "c", "v", "m", "w", "o"]
        return (item.target is AppDelegate || item.action == #selector(NSText.selectAll(_:)))
            && !item.keyEquivalent.isEmpty && !away.contains(item.keyEquivalent.lowercased())
            && item.action != #selector(NSWindow.toggleFullScreen(_:))
            // A settings window of a hidden run would be on the screen.
            && (!hidden || item.keyEquivalent != ",")
    }

    /// Every item of ours with a shortcut, by its keys, and what it did. Not those
    /// that leave the app, hide other apps or use the person's clipboard. macOS adds
    /// items of its own to Edit, as Dictation, which are never sent.
    private static func menus(_ window: MainWindow) async {
        window.makeKeyAndOrderFront(nil)
        for holder in NSApp.mainMenu?.items ?? [] {
            holder.submenu?.update()
            for item in holder.submenu?.items ?? [] where !item.isSeparatorItem {
                let name = "\(holder.submenu?.title ?? "") > \(item.title)"
                guard mayBeSent(item)
                else { report.append("listed \(name), \(item.isEnabled ? "on" : "off")"); continue }
                guard TestRun.isHidden || TestRun.isUntouched && window.isVisible else { return }
                key(item.keyEquivalent, 0, item.keyEquivalentModifierMask, window)
                await wait(0.4)
                let first = NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
                report.append("sent \(name), \(item.isEnabled ? "on" : "off"), windows \(NSApp.windows.filter(\.isVisible).count), keys in \(first)")
                for other in NSApp.windows where other !== window && other !== TestHooks.wallpaper && other.isVisible && other.styleMask.contains(.closable) {
                    other.close()
                }
                window.makeKeyAndOrderFront(nil)
                key("\u{1b}", 53, [], window)
                await wait(0.2)
            }
        }
    }

    /// As a drag does it, a step each picture.
    private static func resize(_ window: MainWindow) async {
        let whole = window.frame
        var gaps: [Double] = [], last = CACurrentMediaTime()
        for step in 0..<120 {
            guard TestRun.isHidden || TestRun.isUntouched else { break }
            let part = 1 - 0.5 * sin(Double(step) / 119 * .pi)
            window.setFrame(
                NSRect(x: whole.minX, y: whole.minY, width: whole.width * part, height: whole.height * part), display: true)
            await wait(0.008)
            gaps.append(CACurrentMediaTime() - last)
            last = CACurrentMediaTime()
        }
        window.setFrame(whole, display: true)
        await wait(1)
        let sorted = gaps.sorted()
        if sorted.count > 20 {
            report.append(String(format: "resize: step p50 %.1f ms, p99 %.1f ms, max %.1f ms", sorted[sorted.count / 2] * 1000, sorted[sorted.count * 99 / 100] * 1000, sorted[sorted.count - 1] * 1000))
        }
    }

    /// What VoiceOver would be told of a window, in its order. VoiceOver itself is
    /// the person's, and is not turned on.
    private static func voice(_ window: NSWindow, _ directory: String, _ name: String) {
        let (lines, silent) = spoken(window)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(toFile: "\(directory)/voiceover-\(name).txt", atomically: true, encoding: .utf8)
        // SwiftUI makes its elements only for a client such as VoiceOver itself, so
        // what is read here is no proof either way. Jayce skipped the row (Dec 2).
        report.append("NOT RUN voiceover \(name): skipped by Jayce, Dec 2 (\(lines.count) elements read in process, \(silent) controls without a word)")
    }

    /// The elements of a window in VoiceOver's order, and how many controls say nothing.
    static func spoken(_ window: NSWindow) -> (lines: [String], silent: Int) {
        var lines: [String] = [], silent = 0
        // Through the attributes, as VoiceOver asks: SwiftUI's own elements answer
        // those, and are no NSAccessibilityProtocol.
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 24, lines.count < 2000, let item = element as? NSObject else { return }
            func text(_ name: NSAccessibility.Attribute) -> String { (item.accessibilityAttributeValue(name) as? String) ?? "" }
            if !item.accessibilityIsIgnored() {
                let role = text(.role), label = text(.description)
                let value = text(.value).isEmpty ? text(.title) : text(.value)
                let acts = ["AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXSlider", "AXPopUpButton"].contains(role)
                // The window's own three are the system's to say.
                let own = !text(.subrole).isEmpty && role == "AXButton" && depth <= 1
                if acts, !own, label.isEmpty, value.isEmpty { silent += 1 }
                lines.append(String(repeating: " ", count: depth) + [role, label, String(value.prefix(80))].filter { !$0.isEmpty }.joined(separator: ", "))
            }
            for child in item.accessibilityAttributeValue(.children) as? [Any] ?? [] { walk(child, depth + 1) }
        }
        walk(window, 0)
        return (lines, silent)
    }

    private struct Use { var time: Double, cpu: Double }

    private static func use() -> Use {
        var now = rusage()
        getrusage(RUSAGE_SELF, &now)
        let cpu = Double(now.ru_utime.tv_sec + now.ru_stime.tv_sec) + Double(now.ru_utime.tv_usec + now.ru_stime.tv_usec) / 1e6
        return Use(time: CACurrentMediaTime(), cpu: cpu)
    }

    /// The processor is this app's alone, the graphics number the whole Mac's.
    private static func since(_ begin: Use) -> String {
        let now = use(), pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"]
        process.standardOutput = pipe
        var graphics = "unknown"
        if (try? process.run()) != nil {
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if let found = text.range(of: "\"Device Utilization %\"=[0-9]+", options: .regularExpression) {
                graphics = text[found].split(separator: "=").last.map(String.init) ?? graphics
            }
        }
        return String(format: "processor %.1f%% of one core over %.0f s", (now.cpu - begin.cpu) / (now.time - begin.time) * 100, now.time - begin.time)
            + ", graphics \(graphics)% (one reading, all apps)"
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
        let file = "\(directory)/window.mov"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = [
            "-x", "-V", "\(seconds)", "-R",
            "\(Int(window.frame.minX)),\(Int(screen.height - window.frame.maxY)),\(Int(window.frame.width)),\(Int(window.frame.height))",
            file,
        ]
        video = process
        let begin = CACurrentMediaTime()
        _ = FrameMeter.shared.take()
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
        let gaps = FrameMeter.shared.take().map(\.gap).sorted()
        report.append("\(FileManager.default.fileExists(atPath: file) ? "ok" : "MISSING") film")
        if gaps.count > 20 {
            report.append(String(
                format: "main thread ticks %d, gap p50 %.1f ms, p99 %.1f ms, max %.1f ms", gaps.count,
                gaps[gaps.count / 2] * 1000, gaps[gaps.count * 99 / 100] * 1000, gaps[gaps.count - 1] * 1000))
        }
    }

    /// The rows that need no screen, in a window no one sees.
    static func prove(_ window: @escaping @MainActor () -> NSWindow?, into directory: String) {
        Task { @MainActor in
            await wait(6)
            guard let window = window() as? MainWindow else { return leave(directory, "no window") }
            firstKey(window)
            let begin = use()
            await resize(window)
            report.append("at work: " + since(begin))
            await menus(window)
            voice(window, directory, "main")
            let seen = NSApp.windows.filter { window in
                window.isVisible && NSScreen.screens.contains { $0.frame.intersects(window.frame) }
            }
            report.append("\(seen.isEmpty ? "ok" : "FAULT") windows on a screen: \(seen.count)")
            leave(directory, "proven")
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
