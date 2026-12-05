import AppKit
import OrchestratorCore

/// The window on a project. One at a time for now: the app's window shows the plain
/// conversation, or a project with it in the rail.
extension AppModel {
    static let projectKey = "stageProject"
    static let tabsKey = "stageTabs"
    /// Tests that change files on disk without an editor page switch this on.
    nonisolated(unsafe) static var watchesProjects = false

    /// Whether he is typing in the editor now, so nothing takes the keys from it.
    var editorHasKeys: Bool {
        guard let view = workbench?.bridge?.view, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder === view || responder.isDescendant(of: view)
    }

    /// Opens a folder as the project of the window. Says why where it can not.
    @discardableResult
    public func openProject(_ url: URL) -> Bool { openProject(url, bridge: EditorBridge()) }

    /// With no bridge no page is loaded, for pictures and layout tests.
    @discardableResult
    func openProject(_ url: URL, bridge: EditorBridge?) -> Bool {
        let url = url.standardizedFileURL
        if let why = Project.refusal(url.path) {
            notice = why
            return false
        }
        let project = Project(root: url)
        if workbench?.project == project {
            // Asked again, as after a runtime that was started anew.
            if runtimeProject == nil { attachProject() }
            return true
        }
        let bench = Workbench(project: project, bridge: bridge, watches: bridge != nil || Self.watchesProjects)
        bench.onKey = { [weak self] key, reference in self?.editorKey(key, reference) }
        bench.nameOf = { [weak self] pane in self?.store.rows.first { $0.id == pane }?.shownName }
        bench.isWorking = { [weak self] pane in
            guard let store = self?.store else { return false }
            if store.master?.paneID == pane { return store.masterState == .working }
            return store.rows.first { $0.id == pane }?.state == .working
        }
        bench.workers = { [weak self] in
            guard let store = self?.store else { return [] }
            var panes = store.rows.filter { $0.state == .working }.map(\.id)
            if store.masterState == .working, let master = store.master?.paneID { panes.append(master) }
            return panes
        }
        let key = Self.tabsKey + ":" + project.root.path
        bench.onTabs = { [weak self] tabs, active in
            self?.defaults.set(["tabs": tabs, "active": active ?? "", "at": Date().timeIntervalSince1970], forKey: key)
        }
        let kept = defaults.dictionary(forKey: key)
        Self.pruneTabs(in: defaults, keeping: key)
        bench.traces(self)
        workbench = bench
        defaults.set(project.root.path, forKey: Self.projectKey)
        // What was open the last time opens again, where it is still there.
        let tabs = (kept?["tabs"] as? [String] ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        let active = kept?["active"] as? String
        for path in tabs.prefix(20) { bench.open(path, focus: false) }
        if let active, tabs.contains(active) { bench.select(active, focus: false) }
        Log.shared.info("opened the project \(project.root.path)")
        attachProject()
        return true
    }

    /// The most projects whose tabs are kept.
    static let keptProjects = 40

    /// Forgets the tabs of projects whose folder is gone, and of all but the newest
    /// `keptProjects`, so one key per project ever opened does not pile up (UX-43).
    static func pruneTabs(in defaults: UserDefaults, keeping current: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        let prefix = tabsKey + ":"
        var alive: [(key: String, at: Double)] = []
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) && key != current {
            if exists(String(key.dropFirst(prefix.count))) {
                alive.append((key, (value as? [String: Any])?["at"] as? Double ?? 0))
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        for old in alive.sorted(by: { $0.at > $1.at }).dropFirst(keptProjects - 1) {
            defaults.removeObject(forKey: old.key)
        }
    }

    public func closeProject() {
        guard let bench = workbench else { return }
        if bench.hasUnsaved {
            // His text is written first. A file that waits for his choice keeps the project open.
            return bench.saveAll { [weak self] done in if done, self?.workbench === bench { self?.closeProject() } }
        }
        workbench = nil
        defaults.removeObject(forKey: Self.projectKey)
        // The project lives on in the runtime. The window is the home orchestrator's again.
        attachProject()
        focusMessage()
    }

    /// The project of the last time, where its folder is still there.
    public func restoreProject() {
        guard workbench == nil, let path = defaults.string(forKey: Self.projectKey), Project.refusal(path) == nil else { return }
        openProject(URL(fileURLWithPath: path))
    }

    /// Command L: the keys go to the entry box in the rail.
    public func focusEntry() {
        if let workbench {
            workbench.railShown = true
            workbench.quickOpenShown = false
            workbench.bridge?.view.window?.makeFirstResponder(nil)
        }
        focusMessage()
    }

    /// Command Period: the orchestrator's turn is stopped, as Escape does without a project.
    public func stopOrchestrator() {
        if store.masterState == .working { keyToOrchestrator("\u{1b}") }
    }

    /// A key the editor page gave back.
    func editorKey(_ key: EditorKey, _ reference: EditorReference?) {
        guard let workbench else { return }
        switch key {
        case .reference:
            // Lines he selected go with the message as a chip that names them.
            if let reference { attach(FileReference.make(path: reference.id, from: reference.from, to: reference.to)) }
            focusEntry()
        case .quickOpen: workbench.showQuickOpen()
        case .closeTab: workbench.closeActive()
        case .tree: workbench.treeShown.toggle()
        case .previousTab: workbench.step(-1)
        case .nextTab: workbench.step(1)
        case .palette: paletteShown.toggle()
        case .openFolder: NSApp.sendAction(#selector(AppDelegate.openFolder(_:)), to: nil, from: nil)
        case .follow: workbench.toggleFollow()
        case .compare, .escape: break
        }
    }
}
