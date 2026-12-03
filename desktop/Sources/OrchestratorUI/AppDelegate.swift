import AppKit
import OrchestratorCore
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

    var modelForTests: AppModel { model }

    public override init() {
        let resolve: @Sendable () -> RuntimeLocation = { RuntimeLocation.resolve(
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser.path)
        }
        let location = resolve()
        store = SessionStore(
            location: location, launcher: ServerLauncher(binary: ServerLauncher.bundledBinary()),
            homebrew: Homebrew.forThisRun(environment: ProcessInfo.processInfo.environment), resolve: resolve)
        // A test run can show the same cells through the other renderer.
        pool = TerminalPool(
            location: location,
            metal: !(TestRun.isOn && ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_CPU"] == "1"))
        let testRun = bundledTestDirectory ?? ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_DESKTOP_DIR"]
        model = AppModel(
            store: store, pool: pool, messages: MessageFile(directory: MessageFile.directory(testRun: testRun)))
        super.init()
    }

    // MARK: Life

    public func applicationDidFinishLaunching(_ notification: Notification) {
        CrashReports.install()
        Log.shared.info("started, runtime at \(store.location.directory.path)")
        NSApp.mainMenu = MenuBuilder.mainMenu(target: self)
        if let look = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_LOOK"], TestRun.isOn {
            NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
        }
        if TestRun.isOn, ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] != nil { Probes.on = true }
        openWindow()
        if !TestRun.isHidden { setUpStatusItem() }
        TestRun.leaveWhenTouched()
        model.onPulse = { [weak self] in self?.showPulse($0) }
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
            .sink { [weak self] _ in self?.model.focusMessage() }
            .store(in: &bag)
        // There while it looks at a runtime, gone when that is.
        store.$phase.combineLatest(store.$location)
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, location in
                guard phase == .live else { return }
                self?.model.listen(to: location)
                Task { await self?.model.readAwake() }
            }
            .store(in: &bag)
        // The orchestrator's conversation is read from its transcript.
        store.claudeHome = ClaudeHome.forThisRun(
            environment: ProcessInfo.processInfo.environment, isTest: TestRun.isOn,
            home: FileManager.default.homeDirectoryForCurrentUser)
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
        alert.messageText = "Quit \(Identity.productName)?"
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
        guard all > 0 else { return "The orchestrator keeps running. Open Orchestrator again to come back to it." }
        let agents = all == 1 ? "1 agent keeps" : "\(all) agents keep"
        var text = "The orchestrator and \(agents) running"
        if working > 0 || waiting > 0 {
            let parts = [working > 0 ? "\(working) working" : nil, waiting > 0 ? "\(waiting) waiting on you" : nil]
            text += " (" + parts.compactMap { $0 }.joined(separator: ", ") + ")"
        }
        return text + ". Open Orchestrator again to come back to them."
    }

    public func applicationWillTerminate(_ notification: Notification) {
        model.saveMessagesNow()
        if case .upgrading = store.phase { store.skipUpgrade() }
        store.stop()
        pool.closeAll()
        model.listen(to: nil)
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
        window.fitText(Preferences.textScale)
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.isReleasedWhenClosed = false
        window.isRestorable = true
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.delegate = self
        window.placeButtons()
        window.center()
        if !TestRun.isOn { window.setFrameAutosaveName("main") }
        self.window = window
        if TestRun.isHidden {
            model.isSeen = false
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

    /// A test run that shows nothing at all.
    public static let hidden = TestRun.isHidden
    /// For test runs on a Mac someone is typing on: never takes the focus.
    public static let quiet = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_DESKTOP_QUIET"] == "1"

    public func windowDidBecomeKey(_ notification: Notification) {
        (window as? MainWindow)?.placeButtons()
        model.focusMessage()
    }

    public func windowDidResize(_ notification: Notification) { (window as? MainWindow)?.placeButtons() }
    public func windowDidExitFullScreen(_ notification: Notification) { (window as? MainWindow)?.placeButtons() }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        let seen = window?.occlusionState.contains(.visible) ?? false
        if model.isSeen != seen { model.isSeen = seen }
    }


    /// A window on a display that is gone comes back to one that is there.
    public func windowDidChangeScreen(_ notification: Notification) {
        guard let window, window.screen == nil, let screen = NSScreen.main else { return }
        window.setFrame(
            MainWindow.frame(window.frame, on: screen.visibleFrame, least: window.minSize), display: true)
    }

    // MARK: Menu bar item, badge, notifications

    /// The menu bar item lights for a moment, and VoiceOver hears what matters.
    private func showPulse(_ pulse: Pulse) {
        guard Preferences.lights else { return }
        if !pulse.isFaint {
            statusItem?.button?.contentTintColor = Theme.signal(pulse.kind, dark: true)
            glyphRest?.cancel()
            let rest = DispatchWorkItem { [weak self] in self?.statusItem?.button?.contentTintColor = nil }
            glyphRest = rest
            DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.linger, execute: rest)
        }
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        func name(_ end: Pulse.End) -> String {
            guard case let .agent(id) = end else { return "the orchestrator" }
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
            context.addPath(Mark.glyph(in: rect.insetBy(dx: 1, dy: 1), size: 18))
            context.setFillColor(Theme.maskNS.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = Identity.productName
        return image
    }

    private var someWorked = false

    private func refreshCounts() {
        let waiting = store.count(.needsYou)
        let working = store.count(.working)
        // The first and the last that works change it.
        if store.phase == .live, (working > 0) != someWorked {
            someWorked = working > 0
            Task { await model.readAwake() }
        }
        NSApp.dockTile.badgeLabel = Preferences.badge && waiting > 0 ? "\(waiting)" : nil
        // Only the logo stands in the menu bar, no number beside it (Jayce, Dec 3). Who
        // works and who needs you is in its menu, its label and the light of the logo.
        statusItem?.button?.title = TestRun.isOn ? " TEST" : ""
        statusItem?.button?.setAccessibilityLabel(
            "\(Identity.productName), \(waiting) need you, \(working) working")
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
        content.title = "\(Masked.seen(question.name)) needs you"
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
        if !model.paletteShown { model.focusMessage() }
    }
    @objc func showHistory(_ sender: Any?) { model.showsHistory.toggle() }
    @objc func nextWaiting(_ sender: Any?) {
        openWindow()
        model.selectNextWaiting()
    }
    @objc func selectNumber(_ sender: NSMenuItem) { model.selectNumber(sender.tag) }
    /// Only there when the orchestrator can not be reached.
    @objc func emergencyMenu(_ sender: Any?) {}
    @objc func emergencyStop(_ sender: Any?) {
        guard model.masterIsOut, let row = model.openRows.last else { return }
        Task { await store.interrupt(row) }
    }
    @objc func emergencyType(_ sender: Any?) {
        let last = model.open.last
        model.setEmergency(model.emergency == last ? nil : last)
    }
    @objc func keysToTerminal(_ sender: Any?) {
        model.toggleTerminalKeys()
    }
    @objc func larger(_ sender: Any?) { model.changeFont(by: 1) }
    @objc func smaller(_ sender: Any?) { model.changeFont(by: -1) }
    @objc func actualSize(_ sender: Any?) { model.changeFont(by: 0) }
    @objc func toggleAgents(_ sender: Any?) { withAnimation(.easeOut(duration: Crew.Motion.panel)) { model.sidebarShown.toggle() } }
    @objc func showSettings(_ sender: Any?) { SettingsWindow.show(model) }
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
        openWindow()
        model.openSearch(pane)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(nextWaiting(_:)): !store.waiting.isEmpty
        case #selector(keysToTerminal(_:)): { item.state = model.wantsTerminal ? .on : .off; return true }()
        case #selector(toggleAgents(_:)): { item.title = model.sidebarShown ? "Hide Agents" : "Show Agents"; return true }()
        // Only while master can not be talked to.
        case #selector(emergencyMenu(_:)): { item.isHidden = !model.masterIsOut; return model.masterIsOut }()
        case #selector(emergencyStop(_:)): model.masterIsOut && model.openRows.last?.state == .working
        case #selector(emergencyType(_:)): model.masterIsOut && !model.open.isEmpty
        default: true
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    /// One choice, with a check at what is set. It is read again, and shown in the open
    /// menu, because what is held changes by itself.
    private func addAwake(to menu: NSMenu) {
        guard let awake = model.awake else {
            Task { await model.readAwake() }
            return
        }
        // One switch, Keep Alive, with a check while it is on.
        let item = NSMenuItem(title: "Keep Alive", action: #selector(setAwake(_:)), keyEquivalent: "")
        item.target = self
        func show(_ awake: Awake) {
            let choice = AwakeChoice.keepAlive(awake)
            item.representedObject = choice.change
            item.state = choice.isOn ? .on : .off
        }
        show(awake)
        menu.addItem(item)
        if let warning = AwakeChoice.warning(awake) {
            let line = NSMenuItem(title: warning, action: nil, keyEquivalent: "")
            line.view = AwakeChoice.label(warning)
            menu.addItem(line)
        }
        Task {
            await model.readAwake()
            guard let awake = model.awake else { return }
            show(awake)
        }
    }

    @objc private func setAwake(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? AwakeChoice.Change else { return }
        model.setAwake(choice.params(now: Date()))
    }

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
            if store.count(.working) > 0 { line("\(store.count(.working)) working") }
        case .starting, .upgrading: line("Starting")
        case .reconnecting: line("Reconnecting")
        case .notAnswering, .there(_, waits: true): line("The server is not answering yet")
        case .there: line("The server can not be reached")
        case .offline: line("The server is not running")
        case .versionMismatch: line("Version mismatch")
        }
        for row in store.waiting.prefix(8) {
            let item = NSMenuItem(
                title: "\(row.shownName) needs you", action: #selector(openAgent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.id
            menu.addItem(item)
        }
        addAwake(to: menu)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open \(Identity.productName)", action: #selector(showMain(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(
            title: store.rows.isEmpty
                ? "Quit, the orchestrator keeps running" : "Quit, \(store.rows.count) agents keep running",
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
        menu(Identity.productName, [
            item("About \(Identity.productName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), own: false),
            .separator(),
            item("Settings", #selector(AppDelegate.showSettings(_:)), ","),
            .separator(),
            item("Hide \(Identity.productName)", #selector(NSApplication.hide(_:)), "h", own: false),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], own: false),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), own: false),
            .separator(),
            item("Quit \(Identity.productName)", #selector(NSApplication.terminate(_:)), "q", own: false),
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
            item("Find", #selector(AppDelegate.find(_:)), "f"),
        ])
        menu("View", [
            item("Palette", #selector(AppDelegate.showPalette(_:)), "k"),
            item("History", #selector(AppDelegate.showHistory(_:)), "y"),
            .separator(),
            item("Larger Text", #selector(AppDelegate.larger(_:)), "+"),
            item("Smaller Text", #selector(AppDelegate.smaller(_:)), "-"),
            item("Actual Size", #selector(AppDelegate.actualSize(_:))),
            item("Show Agents", #selector(AppDelegate.toggleAgents(_:)), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], own: false),
        ])
        var agents = [
            item("Next That Needs You", #selector(AppDelegate.nextWaiting(_:)), "j"),
            .separator(),
            item("Orchestrator", #selector(AppDelegate.selectNumber(_:)), "1", tag: 1),
        ]
        agents += (2...9).map {
            item("Agent \($0 - 1)", #selector(AppDelegate.selectNumber(_:)), "\($0)", tag: $0)
        }
        let emergency = NSMenuItem(title: "Emergency", action: #selector(AppDelegate.emergencyMenu(_:)), keyEquivalent: "")
        emergency.target = target
        let inside = NSMenu(title: "Emergency")
        inside.addItem(item("Stop Open Agent", #selector(AppDelegate.emergencyStop(_:))))
        inside.addItem(item("Type into Open Agent", #selector(AppDelegate.emergencyType(_:))))
        emergency.submenu = inside
        agents += [.separator(), emergency]
        menu("Agents", agents)
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", own: false),
            item("Zoom", #selector(NSWindow.performZoom(_:)), own: false),
        ])
        menu("Help", [item("Show Logs", #selector(AppDelegate.showLogs(_:)))])
        return main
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
