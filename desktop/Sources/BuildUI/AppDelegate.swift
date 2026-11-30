import AppKit
import BuildCore
import Combine
import SwiftUI
@preconcurrency import UserNotifications

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate,
    UNUserNotificationCenterDelegate, NSMenuItemValidation
{
    private let store: SessionStore
    private let pool: TerminalPool
    private let model: AppModel
    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var bag: Set<AnyCancellable> = []
    private var asleep = false

    public override init() {
        let location = RuntimeLocation.resolve(
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser.path)
        store = SessionStore(
            location: location, launcher: ServerLauncher(binary: ServerLauncher.bundledBinary()),
            homebrew: Homebrew.forThisRun(environment: ProcessInfo.processInfo.environment))
        // A test run can show the same cells through the other renderer.
        pool = TerminalPool(
            location: location,
            metal: !(TestRun.isOn && ProcessInfo.processInfo.environment["BUILD_RT_UI_CPU"] == "1"))
        model = AppModel(store: store, pool: pool)
        super.init()
    }

    // MARK: Life

    public func applicationDidFinishLaunching(_ notification: Notification) {
        CrashReports.install()
        Log.shared.info("started, runtime at \(store.location.directory.path)")
        NSApp.mainMenu = MenuBuilder.mainMenu(target: self)
        if let look = ProcessInfo.processInfo.environment["BUILD_RT_UI_LOOK"], TestRun.isOn {
            NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
        }
        if TestRun.isOn, ProcessInfo.processInfo.environment["BUILD_RT_UI_SHOTS"] != nil { Probes.on = true }
        openWindow()
        if !TestRun.isHidden { setUpStatusItem() }
        TestRun.leaveWhenTouched()
        model.strands.onPulse = { [weak self] in self?.showPulse($0) }
        setUpNotifications()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        store.onNewQuestion = { [weak self] in self?.notify($0) }
        store.$rows.combineLatest(store.$phase)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.refreshCounts() }
            .store(in: &bag)
        store.$master.compactMap { $0?.paneID }.removeDuplicates()
            .sink { [weak self] _ in self?.model.focusMaster() }
            .store(in: &bag)
        store.start()
        if bundledTestDirectory != nil {
            // A test window closes by itself.
            DispatchQueue.main.asyncAfter(deadline: .now() + 55) { NSApp.terminate(nil) }
        }
        TestHooks.install(self) { [weak self] in self?.window }
    }

    /// Only the window closes. Master and its agents are the server's.
    public func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    public func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openWindow() }
        return true
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    public func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        // Logging out or shutting down must not be held up by a question.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.attributeDescriptor(forKeyword: kAEQuitReason) != nil { return .terminateNow }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "quitWithoutAsking"), store.phase == .live, !TestRun.isOn else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = "Quit build?"
        alert.informativeText = Self.quitText(
            working: store.count(.working), waiting: store.count(.needsYou), all: store.rows.count)
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do not ask again"
        let answer = alert.runModal()
        if answer == .alertFirstButtonReturn, alert.suppressionButton?.state == .on {
            defaults.set(true, forKey: "quitWithoutAsking")
        }
        return answer == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    static func quitText(working: Int, waiting: Int, all: Int) -> String {
        guard all > 0 else { return "Master keeps running. Open build again to come back to it." }
        let agents = all == 1 ? "1 agent keeps" : "\(all) agents keep"
        var text = "Master and \(agents) running"
        if working > 0 || waiting > 0 {
            let parts = [working > 0 ? "\(working) working" : nil, waiting > 0 ? "\(waiting) waiting on you" : nil]
            text += " (" + parts.compactMap { $0 }.joined(separator: ", ") + ")"
        }
        return text + ". Open build again to come back to them."
    }

    public func applicationWillTerminate(_ notification: Notification) {
        if case .upgrading = store.phase { store.skipUpgrade() }
        store.stop()
        pool.closeAll()
        Log.shared.info("quit")
        Log.shared.flush()
    }

    @objc private func didWake() {
        Log.shared.info("woke")
        store.wake()
    }

    private func openWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            if !TestRun.isHidden { NSApp.activate() }
            return
        }
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 880),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = TestRun.isOn ? "TEST, not the app" : Identity.productName
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        // An empty toolbar gives the controls their inset of a unified bar.
        window.toolbar = NSToolbar(identifier: "main")
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 900, height: 480)
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.isReleasedWhenClosed = false
        window.isRestorable = true
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.delegate = self
        window.center()
        if !TestRun.isOn { window.setFrameAutosaveName("main") }
        self.window = window
        if TestRun.isHidden {
            window.park()
        } else if Self.quiet {
            // Nobody may answer a test agent by accident.
            window.ignoresMouseEvents = true
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    /// For test runs on a Mac someone is typing on: never takes the focus.
    /// A test run that shows nothing at all.
    public static let hidden = TestRun.isHidden
    public static let quiet = ProcessInfo.processInfo.environment["BUILD_RT_DESKTOP_QUIET"] == "1"

    public func windowDidBecomeKey(_ notification: Notification) {
    }

    public func windowDidResignKey(_ notification: Notification) {
    }

    /// A window on a display that is gone comes back to one that is there.
    public func windowDidChangeScreen(_ notification: Notification) {
        guard let window, window.screen == nil, let screen = NSScreen.main else { return }
        window.setFrame(window.frame.intersection(screen.visibleFrame), display: true)
    }

    // MARK: Menu bar item, badge, notifications

    /// The menu bar item lights for a moment, and VoiceOver hears what matters.
    private func showPulse(_ pulse: Pulse) {
        guard Preferences.strands else { return }
        if !pulse.isFaint {
            statusItem?.button?.contentTintColor = Theme.signal(pulse.kind, dark: true)
            glyphRest?.cancel()
            let rest = DispatchWorkItem { [weak self] in self?.statusItem?.button?.contentTintColor = nil }
            glyphRest = rest
            DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.linger, execute: rest)
        }
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        func name(_ end: Pulse.End) -> String {
            guard case let .agent(id) = end else { return "master" }
            return store.rows.first { $0.id == id }?.name ?? "an agent"
        }
        let (from, to) = (name(pulse.from), name(pulse.to))
        let words: String? = switch pulse.kind {
        case .question: "\(from) needs you"
        case .report: "\(from) finished"
        case .failure: "\(from) failed"
        case .message: "\(from) wrote to \(to)"
        case .spawn: "\(to) was started"
        case .prompt, .answer, .read, .close: nil
        }
        guard let words else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private var glyphRest: DispatchWorkItem?

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.glyph()
        item.button?.imagePosition = .imageLeading
        item.menu = NSMenu()
        item.menu?.delegate = self
        statusItem = item
    }

    /// The mark as a template, which the system colors.
    static func glyph() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(Mark.glyph(in: rect.insetBy(dx: 1.5, dy: 1.5), weight: 124))
            context.setFillColor(Theme.maskNS.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "build"
        return image
    }

    private func refreshCounts() {
        let waiting = store.count(.needsYou)
        let working = store.count(.working)
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
        let counts = waiting > 0 ? " \(waiting)" : working > 0 ? " \(working)" : ""
        statusItem?.button?.title = (TestRun.isOn ? " TEST" : "") + counts
        statusItem?.button?.setAccessibilityLabel(
            "build, \(waiting) need you, \(working) working")
    }

    private var canNotify: Bool { Bundle.main.bundleIdentifier != nil && !Self.quiet }

    private func setUpNotifications() {
        // Without a bundle the notification center raises an exception.
        guard canNotify, !TestRun.isHidden else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Log.shared.info("notifications: \(granted) \(error.map { "\($0)" } ?? "")")
        }
    }

    /// The name and nothing else. What an agent asks may be private.
    private func notify(_ question: NewQuestion) {
        guard canNotify, !(NSApp.isActive && window?.isKeyWindow == true) else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(question.name) needs you"
        content.sound = .default
        content.userInfo = ["pane": question.paneID]
        // One per agent. A newer question replaces the older banner.
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: question.paneID, content: content, trigger: nil))
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        let pane = response.notification.request.content.userInfo["pane"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.openWindow()
                if let pane { self.model.askAbout(pane) }
            }
            done()
        }
    }

    // MARK: Commands

    @objc func showMain(_ sender: Any?) { openWindow() }
    @objc func showPalette(_ sender: Any?) {
        openWindow()
        model.paletteShown.toggle()
        if !model.paletteShown { model.focusMaster() }
    }
    @objc func showHistory(_ sender: Any?) { model.showsHistory.toggle() }
    @objc func nextWaiting(_ sender: Any?) {
        openWindow()
        model.selectNextWaiting()
    }
    @objc func selectNumber(_ sender: NSMenuItem) { model.selectNumber(sender.tag) }
    @objc func hideDetail(_ sender: Any?) {
        if model.showsHistory {
            model.showsHistory = false
        } else if let last = model.open.last {
            model.dismiss(last)
        }
    }
    @objc func togglePin(_ sender: Any?) {
        if let last = model.open.last { model.togglePin(last) }
    }
    @objc func emergencyStop(_ sender: Any?) {
        guard model.masterIsOut, let row = model.openRows.last else { return }
        Task { await store.interrupt(row) }
    }
    @objc func emergencyType(_ sender: Any?) {
        let last = model.open.last
        model.setEmergency(model.emergency == last ? nil : last)
    }
    @objc func larger(_ sender: Any?) { model.changeFont(by: 1) }
    @objc func smaller(_ sender: Any?) { model.changeFont(by: -1) }
    @objc func actualSize(_ sender: Any?) { model.changeFont(by: 0) }
    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }
    @objc func showLogs(_ sender: Any?) { NSWorkspace.shared.open(Log.shared.directory) }
    @objc func openAgent(_ sender: NSMenuItem) {
        openWindow()
        if let pane = sender.representedObject as? String { model.askAbout(pane) }
    }

    /// Cmd F searches the scrollback of the terminal that has the focus.
    @objc func find(_ sender: Any?) {
        let host = (window?.firstResponder as? NSView)?.superview as? TerminalHost
        let pane = host?.paneID ?? store.master?.paneID
        guard let pane else { return }
        Task {
            guard let text = try? await store.api.scrollback(pane: pane, lines: 20_000) else {
                model.notice = "The scrollback could not be read."
                return
            }
            let name = store.rows.first { $0.id == pane }?.name ?? "master"
            ScrollbackWindow.show(text: text, title: "Scrollback of \(name)")
        }
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(nextWaiting(_:)): !store.waiting.isEmpty
        case #selector(hideDetail(_:)): !model.open.isEmpty || model.showsHistory
        case #selector(togglePin(_:)): !model.open.isEmpty
        // Only while master can not be talked to.
        case #selector(emergencyStop(_:)): model.masterIsOut && model.openRows.last?.state == .working
        case #selector(emergencyType(_:)): model.masterIsOut && !model.open.isEmpty
        default: true
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func line(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        switch store.phase {
        case .live:
            if store.rows.isEmpty { line("No agents") }
            for state in RowState.allCases where store.count(state) > 0 {
                line("\(store.count(state)) \(state.word)")
            }
        case .starting, .upgrading: line("Starting")
        case .reconnecting: line("Reconnecting")
        case .offline: line("The server is not running")
        case .versionMismatch: line("Version mismatch")
        }
        for row in store.waiting.prefix(8) {
            let item = NSMenuItem(
                title: "Answer \(row.name) at master", action: #selector(openAgent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open build", action: #selector(showMain(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(
            title: store.rows.isEmpty
                ? "Quit, master keeps running" : "Quit, \(store.rows.count) agents keep running",
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quit)
    }
}

enum MenuBuilder {
    @MainActor static func mainMenu(target: AppDelegate) -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            holder.submenu = sub
            main.addItem(holder)
            if title == "Window" { NSApp?.windowsMenu = sub }
        }
        func item(
            _ title: String, _ action: Selector?, _ key: String = "",
            _ flags: NSEvent.ModifierFlags = .command, own: Bool = true, tag: Int = 0
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = own ? target : nil
            item.tag = tag
            return item
        }
        menu("build", [
            item("About build", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), own: false),
            .separator(),
            item("Settings", #selector(AppDelegate.showSettings(_:)), ","),
            .separator(),
            item("Hide build", #selector(NSApplication.hide(_:)), "h", own: false),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], own: false),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), own: false),
            .separator(),
            item("Quit build", #selector(NSApplication.terminate(_:)), "q", own: false),
        ])
        menu("File", [
            item("Open Window", #selector(AppDelegate.showMain(_:)), "n"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", own: false),
        ])
        menu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "c", own: false),
            item("Paste", #selector(NSText.paste(_:)), "v", own: false),
            item("Select All", #selector(NSText.selectAll(_:)), "a", own: false),
            .separator(),
            item("Find in Scrollback", #selector(AppDelegate.find(_:)), "f"),
        ])
        menu("View", [
            item("Palette", #selector(AppDelegate.showPalette(_:)), "k"),
            item("History", #selector(AppDelegate.showHistory(_:)), "y"),
            .separator(),
            item("Larger Text", #selector(AppDelegate.larger(_:)), "+"),
            item("Smaller Text", #selector(AppDelegate.smaller(_:)), "-"),
            item("Actual Size", #selector(AppDelegate.actualSize(_:)), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], own: false),
        ])
        var agents = [
            item("Next That Needs You", #selector(AppDelegate.nextWaiting(_:)), "j"),
            item("Hide Agent", #selector(AppDelegate.hideDetail(_:)), "w", [.command, .shift]),
            item("Pin Agent", #selector(AppDelegate.togglePin(_:)), "p", [.command, .shift]),
            .separator(),
            item("Master", #selector(AppDelegate.selectNumber(_:)), "1", tag: 1),
        ]
        agents += (2...9).map {
            item("Agent \($0 - 1)", #selector(AppDelegate.selectNumber(_:)), "\($0)", tag: $0)
        }
        agents += [
            .separator(),
            item("Emergency: Stop Open Agent", #selector(AppDelegate.emergencyStop(_:))),
            item("Emergency: Type into Open Agent", #selector(AppDelegate.emergencyType(_:))),
        ]
        menu("Agents", agents)
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", own: false),
            item("Zoom", #selector(NSWindow.performZoom(_:)), own: false),
        ])
        menu("Help", [item("Show Logs", #selector(AppDelegate.showLogs(_:)))])
        return main
    }
}

/// The scrollback as text with the system's own find bar. The server keeps
/// scrollback, so the screen has none of its own to search.
@MainActor
enum ScrollbackWindow {
    static var open: NSWindow?

    static func show(text: String, title: String) {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = false
        view.font = Preferences.terminalFont()
        view.string = text
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.setAccessibilityLabel(title)
        let window = open ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = title
        window.contentView = scroll
        if open == nil { window.center() }
        open = window
        guard !TestRun.isHidden else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        view.scrollToEndOfDocument(nil)
        let item = NSMenuItem()
        item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        view.performTextFinderAction(item)
    }
}

/// A line in our own log for what would otherwise leave no trace there. The
/// full report is the one macOS writes, and nothing leaves this Mac.
enum CrashReports {
    static func install() {
        NSSetUncaughtExceptionHandler { exception in
            Log.shared.error(
                "exception \(exception.name.rawValue): \(exception.reason ?? "") "
                    + exception.callStackSymbols.prefix(20).joined(separator: " | "))
            Log.shared.flush()
        }
    }
}
