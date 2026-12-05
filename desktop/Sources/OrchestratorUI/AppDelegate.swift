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
    /// The app's one window of its own: the conversation with the orchestrator.
    private let home: AppModel
    private var window: NSWindow?
    /// One window for each agent that writes, on the directory it works in.
    private(set) var agents: AgentWindows!
    private let resolve: @Sendable () -> RuntimeLocation
    private let state: URL
    /// What a command of the menu about the conversation acts on.
    private var model: AppModel { home }
    /// What a command of the menu about files acts on: the agent's window in front.
    private var bench: Workbench? { agents?.key?.bench ?? home.workbench }
    private var statusItem: NSStatusItem?
    private var bag: Set<AnyCancellable> = []

    var modelForTests: AppModel { home }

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
        state = MessageFile.directory(testRun: testRun)
        self.resolve = resolve
        home = AppModel(store: store, pool: pool, messages: MessageFile(directory: state))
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
        makeAgentWindows()
        openWindow()
        if !TestRun.isHidden { setUpStatusItem() }
        TestRun.leaveWhenTouched()
        home.onPulse = { [weak self] in self?.showPulse($0) }
        setUpNotifications()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        store.onNewQuestion = { [weak self] in self?.notify($0) }
        store.$rows.combineLatest(store.$phase)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.refreshCounts() }
            .store(in: &bag)
        store.$rows.receive(on: RunLoop.main)
            .sink { [weak self] rows in self?.agents.follow(rows) }
            .store(in: &bag)
        store.$master.compactMap { $0?.paneID }.removeDuplicates()
            .sink { [weak self] _ in self?.home.focusMessage() }
            .store(in: &bag)
        // There while it looks at a runtime, gone when that is.
        store.$phase.combineLatest(store.$location)
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, location in
                guard phase == .live else { return }
                self?.home.listen(to: location)
                Task { await self?.home.readAwake() }
            }
            .store(in: &bag)
        // The orchestrator's conversation is read from its transcript.
        store.claudeHome = ClaudeHome.forThisRun(
            environment: ProcessInfo.processInfo.environment, isTest: TestRun.isOn,
            home: FileManager.default.homeDirectoryForCurrentUser)
        store.start()
        home.$workbench.map { $0?.project }.removeDuplicates()
            .sink { [weak self] project in
                guard let self, let window = self.window as? MainWindow else { return }
                self.fit(window, to: project)
            }
            .store(in: &bag)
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

    // MARK: Windows of the agents

    private func makeAgentWindows() {
        agents = AgentWindows(parts: AgentWindowParts(
            makeBridge: { EditorBridge() },
            makeWindow: { [weak self] site, index in self?.makeWindow(for: site, index: index) },
            rows: { [weak self] in self?.store.rows ?? [] },
            onKey: { [weak self] _, key, reference in
                // Lines he selected in an agent's window go to the conversation.
                guard let self, key == .reference else { return }
                if let reference { self.home.attach(FileReference.make(path: reference.id, from: reference.from, to: reference.to)) }
                self.openWindow()
                self.home.focusMessage()
            }))
        AppModel.agentWindows = agents
        // The panes beside an agent's editor, each registered once.
        ProgressPanes.register(store: store)
        LivePane.register()
        // A dev server finds node and the package managers as a login shell would, and
        // its log lies beside the app's own files.
        LiveSessions.shared.logFolder = state.appendingPathComponent("live")
        LiveSessions.shared.environment = { ServerLauncher.loginEnvironment(base: ProcessInfo.processInfo.environment) }
        agents.onEnd = { pane in
            LivePane.ended(pane: pane)
            ProgressPanes.ended(pane: pane)
        }
        // What an agent writes or asks for reaches its window, and the conversation's model as before.
        let before = store.onEdits
        store.onEdits = { [weak self] entries in
            before(entries)
            self?.agents.heard(entries)
        }
    }

    /// The window of one agent, beside the conversation's and never over it where the
    /// screen has room. It takes no keys from what he is typing.
    private func makeWindow(for site: AgentSite, index: Int) -> NSWindow {
        let window = makeMainWindow(name: "agent-" + site.pane, content: NSHostingView(rootView: AgentWindowView(site: site, isSeen: !TestRun.isHidden || StageTrace.folder != nil)))
        window.title = TestRun.isOn ? "TEST, not the app" : site.title
        window.representedURL = URL(fileURLWithPath: site.directory)
        window.least = Stage.least
        window.fitText(Preferences.textScale)
        if TestRun.isHidden {
            window.park()
        } else if Self.quiet {
            window.ignoresMouseEvents = true
            window.orderBack(nil)
        } else {
            let screen = (self.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 880)
            window.setFrame(AgentWindows.frame(chat: self.window?.isVisible == true ? self.window?.frame : nil, screen: screen, index: index), display: false)
            // In sight, and the keys stay where he is typing.
            window.fadeIn(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        return window
    }

    /// The bench of a window: an agent's, or the conversation's own where it has one.
    private func bench(of window: NSWindow?) -> Workbench? { agents?.site(of: window)?.bench ?? (window === self.window ? home.workbench : nil) }

    /// A window with text of his that is not on disk writes it first, then closes.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let bench = bench(of: sender), bench.hasUnsaved else { return true }
        bench.saveAll { [weak sender] done in if done { sender?.close() } }
        return false
    }

    /// Every window's unsaved text, before the app ends.
    private var unsavedBenches: [Workbench] {
        ([home.workbench] + (agents?.sites.map(\.bench) ?? [])).compactMap { $0 }.filter(\.hasUnsaved)
    }

    /// Writes what is unsaved in every window, then lets the app end. A file that waits
    /// for his choice keeps the app open, with that file in front.
    private func endAfterSaving(_ benches: [Workbench]) -> NSApplication.TerminateReply {
        guard !benches.isEmpty else { return .terminateNow }
        var left = benches.count
        var all = true
        for bench in benches {
            bench.saveAll { done in
                all = all && done
                left -= 1
                if left == 0 { NSApp.reply(toApplicationShouldTerminate: all) }
            }
        }
        return .terminateLater
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // An agent's window that he closes stays closed until he asks for it again.
        agents?.closed(window: window)
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    public func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        // Logging out or shutting down must not be held up by a question.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.attributeDescriptor(forKeyword: kAEQuitReason) != nil { return endAfterSaving(unsavedBenches) }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "quitWithoutAsking"), store.phase == .live, !TestRun.isOn else {
            return endAfterSaving(unsavedBenches)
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
        return answer == .alertFirstButtonReturn ? endAfterSaving(unsavedBenches) : .terminateCancel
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
        home.saveMessagesNow()
        agents?.stopAll()
        ProgressPanes.endAll()
        if case .upgrading = store.phase { store.skipUpgrade() }
        store.stop()
        pool.closeAll()
        home.listen(to: nil)
        Log.shared.info("quit")
        Log.shared.flush()
    }

    /// A folder dropped on the Dock icon opens nothing: the windows on folders are the
    /// agents', and open with their work.
    public func application(_ application: NSApplication, open urls: [URL]) {
        openWindow()
        home.notice = AppModel.noProjects
    }

    /// A window is named after its project, and has room for the editor and the rail.
    private func fit(_ window: MainWindow, to project: Project?) {
        window.title = TestRun.isOn ? "TEST, not the app" : project?.name ?? Identity.productName
        window.representedURL = project?.root
        window.least = project == nil ? Crew.least : Stage.least
        window.fitText(Preferences.textScale)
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
        let window = makeMainWindow(name: "main", content: NSHostingView(rootView: MainView(model: home)))
        self.window = window
        show(window, model: home)
    }

    private func makeMainWindow(name: String, content: NSView) -> MainWindow {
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
        window.identifier = NSUserInterfaceItemIdentifier(name)
        window.contentView = content
        window.watchLook()
        window.delegate = self
        window.placeButtons()
        window.center()
        if !TestRun.isOn { window.setFrameAutosaveName(name) }
        return window
    }

    private func show(_ window: MainWindow, model: AppModel) {
        if TestRun.isHidden {
            // A run that proves from outside what the window shows takes it as seen, out of sight as it is.
            model.isSeen = StageTrace.folder != nil
            window.park()
        } else if Self.quiet {
            // Nobody may answer a test agent by accident.
            window.ignoresMouseEvents = true
            window.orderBack(nil)
        } else {
            window.comeIn(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            NSApp.activate()
        }
    }

    /// A test run that shows nothing at all.
    public static let hidden = TestRun.isHidden
    /// For test runs on a Mac someone is typing on: never takes the focus.
    public static let quiet = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_DESKTOP_QUIET"] == "1"

    public func windowDidBecomeKey(_ notification: Notification) {
        let window = notification.object as? MainWindow
        window?.placeButtons()
        if window === self.window { home.focusMessage() }
    }

    public func windowDidResize(_ notification: Notification) { (notification.object as? MainWindow)?.placeButtons() }
    public func windowDidExitFullScreen(_ notification: Notification) { (notification.object as? MainWindow)?.placeButtons() }

    /// Each window says for itself whether anyone can see it.
    public func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let seen = window.occlusionState.contains(.visible) || (TestRun.isHidden && StageTrace.folder != nil)
        // An agent's window draws for itself. The conversation's model is its own window's.
        guard window === self.window else { return }
        if home.isSeen != seen { home.isSeen = seen }
    }


    /// A window on a display that is gone comes back to one that is there.
    public func windowDidChangeScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.screen == nil, let screen = NSScreen.main else { return }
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
        let stores = [store]
        let waiting = stores.reduce(0) { $0 + $1.count(.needsYou) }
        let working = stores.reduce(0) { $0 + $1.count(.working) }
        // The first and the last that works change it.
        if store.phase == .live, (working > 0) != someWorked {
            someWorked = working > 0
            Task { await home.readAwake() }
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
        guard canNotify, !(NSApp.isActive && NSApp.keyWindow is MainWindow) else { return }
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

    // MARK: The project

    @objc func quickOpen(_ sender: Any?) { bench?.showQuickOpen() }
    @objc func findInFiles(_ sender: Any?) { bench?.showSearch() }
    @objc func focusEntry(_ sender: Any?) {
        openWindow()
        window?.makeKeyAndOrderFront(nil)
        model.focusEntry()
    }
    @objc func stopOrchestrator(_ sender: Any?) { model.stopShown() }
    @objc func toggleFiles(_ sender: Any?) { bench?.treeShown.toggle() }
    @objc func toggleFollow(_ sender: Any?) { bench?.toggleFollow() }
    @objc func showChanges(_ sender: Any?) { bench?.toggleCompare() }
    @objc func takeTheirs(_ sender: Any?) { bench?.takeTheirs() }
    @objc func keepMine(_ sender: Any?) { bench?.keepMine() }
    @objc func nextTab(_ sender: Any?) { bench?.step(1) }
    @objc func previousTab(_ sender: Any?) { bench?.step(-1) }
    @objc func saveFile(_ sender: Any?) { bench?.bridge?.tell(.save(id: nil)) }
    /// Command W closes the file that is shown, and the window where none is.
    @objc func closeTab(_ sender: Any?) {
        if let bench = bench, bench.active != nil, NSApp.keyWindow is MainWindow { return bench.closeActive() }
        NSApp.keyWindow?.performClose(sender)
    }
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
    @objc func toggleAgents(_ sender: Any?) {
        if let bench = bench { return bench.railShown.toggle() }
        withAnimation(Stage.Motion.ease(Stage.Motion.panel, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !model.isSeen)) { model.sidebarShown.toggle() }
    }
    @objc func showSettings(_ sender: Any?) { SettingsWindow.show(model) }
    @objc func showLogs(_ sender: Any?) { NSWorkspace.shared.open(Log.shared.directory) }
    @objc func openAgent(_ sender: NSMenuItem) {
        openWindow()
        if let pane = sender.representedObject as? String { model.askAbout(pane) }
    }

    /// Cmd F searches the scrollback of the terminal that has the focus.
    @objc func find(_ sender: Any?) {
        // In the editor it is the editor's own find.
        if let bridge = bench?.bridge, let responder = bridge.view.window?.firstResponder as? NSView,
            responder === bridge.view || responder.isDescendant(of: bridge.view) { return bridge.tell(.find) }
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
        case #selector(toggleAgents(_:)): {
            // In an agent's window it is its panes that stand beside the editor.
            if let site = agents?.key {
                item.title = site.bench.railShown ? "Hide Preview, Tests and Progress" : "Show Preview, Tests and Progress"
                return true
            }
            item.title = (bench?.railShown ?? model.sidebarShown) ? "Hide Agents" : "Show Agents"
            return true
        }()
        case #selector(toggleFiles(_:)): {
            item.title = bench?.treeShown == false ? "Show Files" : "Hide Files"
            return bench != nil
        }()
        case #selector(toggleFollow(_:)): {
            let bench = bench
            item.title = bench == nil || bench?.follow == .off || bench?.followPaused == true ? "Follow the Agents" : "Stop Following the Agents"
            return bench != nil
        }()
        case #selector(showChanges(_:)): {
            let bench = bench
            item.title = bench?.comparing != nil ? "Hide Changes" : "Show Changes"
            return bench?.activeTab?.body == .text
        }()
        case #selector(takeTheirs(_:)): bench.flatMap { bench in bench.active.flatMap { bench.conflicts[$0]?.incoming } } != nil
        case #selector(keepMine(_:)): bench.flatMap { bench in bench.active.flatMap { bench.conflicts[$0]?.asks } } == true
        case #selector(quickOpen(_:)), #selector(findInFiles(_:)): bench != nil
        case #selector(saveFile(_:)): bench?.active != nil
        case #selector(nextTab(_:)), #selector(previousTab(_:)): (bench?.tabs.count ?? 0) > 1
        case #selector(stopOrchestrator(_:)): {
            // On an agent's page it stops that agent.
            if let row = model.shownWorkingAgent {
                item.title = "Stop \(row.shownName)"
                return true
            }
            item.title = "Stop the Orchestrator"
            return store.masterState == .working
        }()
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
            item("Open File by Name", #selector(AppDelegate.quickOpen(_:)), "p"),
            item("Find in Files", #selector(AppDelegate.findInFiles(_:)), "f", [.command, .option]),
            .separator(),
            item("Save", #selector(AppDelegate.saveFile(_:)), "s"),
            .separator(),
            item("Show Changes", #selector(AppDelegate.showChanges(_:)), "d"),
            item("Take Theirs", #selector(AppDelegate.takeTheirs(_:)), "t", [.command, .option]),
            item("Keep Mine", #selector(AppDelegate.keepMine(_:)), "k", [.command, .option]),
            .separator(),
            item("Close", #selector(AppDelegate.closeTab(_:)), "w"),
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
            item("Show Files", #selector(AppDelegate.toggleFiles(_:)), "b"),
            .separator(),
            item("Next File", #selector(AppDelegate.nextTab(_:)), "]", [.command, .shift]),
            item("Previous File", #selector(AppDelegate.previousTab(_:)), "[", [.command, .shift]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], own: false),
        ])
        var agents = [
            item("Write to the Orchestrator", #selector(AppDelegate.focusEntry(_:)), "l"),
            item("Stop the Orchestrator", #selector(AppDelegate.stopOrchestrator(_:)), "."),
            item("Follow the Agents", #selector(AppDelegate.toggleFollow(_:)), "f", [.command, .shift]),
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
