import AppKit
import OrchestratorCore

/// One agent at work in one directory, with a window of its own: the files of that
/// directory, an editor that shows only this agent's edits, and its panes.
@MainActor
final class AgentSite: Identifiable {
    /// The runtime's pane id of the agent. One agent is one site.
    let pane: String
    /// The directory, canonical. Usually the agent's worktree.
    let directory: String
    let bench: Workbench
    let context: AgentPaneContext
    /// Nil where no window is made, as in tests.
    fileprivate(set) var window: NSWindow?
    /// True while the app itself closes the window, so that is not taken as his wish.
    fileprivate var closing = false

    nonisolated var id: String { pane }

    init(pane: String, directory: String, bench: Workbench, context: AgentPaneContext) {
        self.pane = pane
        self.directory = directory
        self.bench = bench
        self.context = context
    }

    /// For tests that have a window of their own.
    func adopt(_ window: NSWindow) { self.window = window }

    /// What the window is called: the agent, and its branch or folder.
    var title: String { "\(context.agent) · \(context.branch ?? bench.project.name)" }
}

/// What the windows of the agents are made of. The shell gives these.
@MainActor
struct AgentWindowParts {
    /// The editor's page. Nil loads none, for tests.
    var makeBridge: () -> EditorBridge?
    /// The window on a site, shown beside the conversation. Nil makes none.
    var makeWindow: (AgentSite, Int) -> NSWindow?
    /// The agents as the conversation's window lists them.
    var rows: () -> [AgentRow]
    /// A key of the editor that is the app's to act on, such as lines for the conversation.
    var onKey: (AgentSite, EditorKey, EditorReference?) -> Void = { _, _, _ in }
    var defaults: UserDefaults = .standard
    var now: () -> Date = { Date() }
}

/// The windows of the agents: one for each agent that writes, on the directory it works
/// in. A window opens with the agent's first write there or when the agent asks for it
/// (`orchestrator ide open`), closes when its agent is gone, and comes back from the
/// agent's row after the person closed it. Nobody opens one on a folder by hand.
@MainActor
final class AgentWindows: ObservableObject {
    private let parts: AgentWindowParts
    /// In the order they were opened.
    @Published private(set) var sites: [AgentSite] = []
    /// Where each agent was last seen at work, by pane, so its window can come back.
    private(set) var places: [String: String] = [:]
    /// The agents whose window the person closed. Their writes open none again.
    private(set) var shut: Set<String>
    /// The windows changed, for the menu and the rail.
    var onChange: () -> Void = {}
    /// An agent's window is gone, by its pane: what ran for it ends.
    var onEnd: (String) -> Void = { _ in }

    static let shutKey = "agentWindowsShut"
    /// A report older than this is one of before: it opens a window only for an agent
    /// that is still at work.
    static let fresh = 60.0

    init(parts: AgentWindowParts) {
        self.parts = parts
        shut = Set(parts.defaults.stringArray(forKey: Self.shutKey) ?? [])
    }

    func site(pane: String) -> AgentSite? { sites.first { $0.pane == pane } }
    func site(of window: NSWindow?) -> AgentSite? { window.flatMap { window in sites.first { $0.window === window } } }
    /// The site whose window has the keys, for what the menu does.
    var key: AgentSite? { site(of: NSApp.keyWindow) }

    private func row(_ pane: String) -> AgentRow? { parts.rows().first { $0.id == pane && $0.state != .ended } }

    // MARK: What the runtime says

    /// New entries of the runtime's journal: an agent wrote a file, or asks for its
    /// window. The same entry may come twice.
    func heard(_ entries: [JournalEntry]) {
        for entry in entries {
            switch entry.kind {
            case .ide: asked(entry)
            case .edited: wrote(entry)
            default: break
            }
        }
    }

    private var askedSeen: Set<UInt64> = []

    /// `orchestrator ide open [--dir]` and `ide close`, from the agent itself.
    private func asked(_ entry: JournalEntry) {
        guard askedSeen.insert(entry.seq).inserted, let row = row(entry.paneID) else { return }
        guard let named = entry.text, !named.isEmpty else {
            if let site = site(pane: entry.paneID) { close(site) }
            return
        }
        guard let directory = AgentPlace.asked(named, cwd: row.cwd.map(PathKey.canonical)).map(PathKey.canonical) else { return }
        if let why = Project.refusal(directory) {
            return Log.shared.info("no window for \(row.shownName): \(why)")
        }
        // What an agent asks for it gets, also after the person closed its window.
        forget(shut: entry.paneID)
        open(row, directory: directory)
    }

    private func wrote(_ entry: JournalEntry) {
        guard let said = entry.text, said.hasPrefix("/") else { return }
        // By the name the system gives it, as the window's directory is.
        let path = PathKey.canonical(said)
        if let site = site(pane: entry.paneID) {
            // Only what is in its directory is this window's.
            if AgentPlace.holds(site.directory, path) { site.bench.heard([entry]) }
            return
        }
        guard !shut.contains(entry.paneID), let row = row(entry.paneID) else { return }
        let age = parts.now().timeIntervalSince1970 - Double(entry.atMs) / 1000
        if age > Self.fresh, row.state != .working, row.state != .needsYou { return }
        guard let directory = AgentPlace.directory(cwd: row.cwd.map(PathKey.canonical), wrote: path), Project.refusal(directory) == nil else { return }
        guard let site = open(row, directory: directory) else { return }
        // The write that opened the window was on disk before the window looked.
        if age <= Self.fresh, FileManager.default.fileExists(atPath: path) {
            site.bench.open(path, focus: false)
            site.context.tell(AgentChange(path: path, kind: .wrote, agent: site.context.agent, pane: site.pane, at: Date(timeIntervalSince1970: Double(entry.atMs) / 1000)))
        }
    }

    /// The agents changed: a window whose agent is gone closes, and the others learn
    /// their agent's name, whether it works, and its branch.
    func follow(_ rows: [AgentRow]) {
        for site in sites {
            guard let row = rows.first(where: { $0.id == site.pane && $0.state != .ended }) else {
                close(site)
                continue
            }
            site.context.renamed(row.shownName)
            if site.context.working != (row.state == .working) { site.context.working = row.state == .working }
            let branch = AgentPlace.branch(of: site.directory)
            if site.context.branch != branch { site.context.branch = branch }
            if let window = site.window, window.title != site.title, !TestRun.isOn { window.title = site.title }
        }
        // An agent that is gone is forgotten.
        let alive = Set(rows.filter { $0.state != .ended }.map(\.id))
        if !rows.isEmpty {
            places = places.filter { alive.contains($0.key) }
            let kept = shut.intersection(alive)
            if kept != shut {
                shut = kept
                parts.defaults.set(Array(shut).sorted(), forKey: Self.shutKey)
            }
        }
    }

    // MARK: Opening and closing

    @discardableResult
    private func open(_ row: AgentRow, directory: String) -> AgentSite? {
        let directory = PathKey.canonical(directory)
        if let site = site(pane: row.id) {
            if site.directory == directory {
                site.window?.orderFront(nil)
                return site
            }
            // It moved on to another directory: its window goes there with it.
            close(site)
        }
        let bench = Workbench(project: Project(root: URL(fileURLWithPath: directory)), bridge: parts.makeBridge(), watches: true)
        let context = AgentPaneContext(agent: row.shownName, pane: row.id, directory: URL(fileURLWithPath: directory), branch: AgentPlace.branch(of: directory))
        context.working = row.state == .working
        let site = AgentSite(pane: row.id, directory: directory, bench: bench, context: context)
        let pane = row.id
        bench.nameOf = { [weak self] asked in self?.parts.rows().first { $0.id == asked }?.shownName }
        // Only this agent is at work here, whoever else writes in the folder.
        bench.isWorking = { [weak self] asked in asked == pane && self?.row(pane)?.state == .working }
        bench.workers = { [weak self] in self?.row(pane)?.state == .working ? [pane] : [] }
        bench.onKey = { [weak self, weak site] key, reference in
            guard let self, let site else { return }
            self.key(site, key, reference)
        }
        bench.onChange = { [weak context] who, path, kind, from, at in
            guard let context, who == context.pane else { return }
            context.tell(AgentChange(path: path, from: from, kind: Self.kind(kind), agent: context.agent, pane: who, at: at))
        }
        context.onJump = { [weak bench] path, line in bench?.open(path, line: line, focus: false) }
        context.show(.progress)
        sites.append(site)
        places[row.id] = directory
        site.window = parts.makeWindow(site, sites.count - 1)
        Log.shared.info("a window for \(row.shownName) on \(directory), \(sites.count) open")
        onChange()
        return site
    }

    static func kind(_ kind: Workbench.Changed.Kind) -> AgentChange.Kind {
        switch kind {
        case .wrote: .wrote
        case .made: .made
        case .removed: .removed
        case .renamed: .renamed
        }
    }

    private func key(_ site: AgentSite, _ key: EditorKey, _ reference: EditorReference?) {
        switch key {
        case .quickOpen: site.bench.showQuickOpen()
        case .closeTab: site.bench.closeActive()
        case .tree: site.bench.treeShown.toggle()
        case .previousTab: site.bench.step(-1)
        case .nextTab: site.bench.step(1)
        case .follow: site.bench.toggleFollow()
        case .reference, .palette, .openFolder, .compare, .escape: parts.onKey(site, key, reference)
        }
    }

    /// From the agent's row: its window comes forward, or opens again where the agent
    /// was last at work. False where the agent has no directory a window could show.
    @discardableResult
    func show(_ pane: String) -> Bool {
        if let site = site(pane: pane) {
            site.window?.makeKeyAndOrderFront(nil)
            return true
        }
        guard let row = row(pane), let directory = place(of: row) else { return false }
        forget(shut: pane)
        guard let site = open(row, directory: directory) else { return false }
        site.window?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Where an agent's window would stand: where it wrote last, else the checkout or
    /// folder it stands in. Nil where that is a whole home folder or nothing.
    func place(of row: AgentRow) -> String? {
        if let known = places[row.id], Project.refusal(known) == nil { return known }
        guard let cwd = row.cwd, !cwd.isEmpty else { return nil }
        let stands = PathKey.canonical(cwd)
        let place = AgentPlace.checkout(of: stands) ?? stands
        guard !AgentPlace.tooWide(place, home: NSHomeDirectory()), Project.refusal(place) == nil else { return nil }
        return place
    }

    /// Whether the agent's row offers its window.
    func canShow(_ row: AgentRow) -> Bool { site(pane: row.id) != nil || place(of: row) != nil }

    private func forget(shut pane: String) {
        guard shut.remove(pane) != nil else { return }
        parts.defaults.set(Array(shut).sorted(), forKey: Self.shutKey)
    }

    /// Closes an agent's window from the app's side: its agent is gone or asked for it.
    /// What the person typed there is written first.
    func close(_ site: AgentSite) {
        guard let index = sites.firstIndex(where: { $0 === site }) else { return }
        sites.remove(at: index)
        site.closing = true
        let window = site.window
        site.window = nil
        if site.bench.hasUnsaved {
            site.bench.saveAll { _ in window?.close() }
        } else {
            window?.close()
        }
        Log.shared.info("closed the window of \(site.context.agent), \(sites.count) open")
        onEnd(site.pane)
        onChange()
    }

    /// For `windowWillClose`: the person closed it. False for a window that is no agent's.
    @discardableResult
    func closed(window: NSWindow) -> Bool {
        guard let site = site(of: window) else { return false }
        sites.removeAll { $0 === site }
        site.window = nil
        if !site.closing {
            shut.insert(site.pane)
            parts.defaults.set(Array(shut).sorted(), forKey: Self.shutKey)
        }
        Log.shared.info("the window of \(site.context.agent) was closed, \(sites.count) open")
        onEnd(site.pane)
        onChange()
        return true
    }

    /// The app ends. Nothing is remembered as closed by him.
    func stopAll() {
        for site in sites {
            site.closing = true
            site.window = nil
            onEnd(site.pane)
        }
        sites = []
    }

    // MARK: Where a window stands

    /// The frame of the `index`th agent's window: beside the conversation's window
    /// where the screen has room on a side, else at the screen's far edge from it, and
    /// each next one a step down and in, so every title stays in reach. It never
    /// leaves the screen.
    static func frame(chat: NSRect?, screen: NSRect, index: Int, wanted: CGSize = Stage.agentWindow, least: CGSize = CGSize(width: 760, height: 480)) -> NSRect {
        var size = CGSize(width: min(wanted.width, screen.width), height: min(wanted.height, screen.height))
        var x = screen.maxX - size.width
        // Which way the next ones step: away from the conversation.
        var away: CGFloat = -1
        if let chat {
            let right = screen.maxX - chat.maxX - Stage.beside, left = chat.minX - screen.minX - Stage.beside
            if right >= least.width, right >= left {
                size.width = min(size.width, right)
                x = chat.maxX + Stage.beside
                away = 1
            } else if left >= least.width {
                size.width = min(size.width, left)
                x = chat.minX - Stage.beside - size.width
            } else if chat.midX > screen.midX {
                // No room on either side: it covers the far half, the conversation's near edge stays seen.
                x = screen.minX
                away = 1
            }
        }
        let step = CGFloat(index % 6) * Stage.cascade
        var y = screen.maxY - size.height - step
        x += away * step
        x = min(max(x, screen.minX), screen.maxX - size.width)
        y = min(max(y, screen.minY), screen.maxY - size.height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width.rounded(), height: size.height.rounded())
    }
}
