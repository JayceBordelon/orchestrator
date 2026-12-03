import AppKit
import OrchestratorCore

/// One project with a window of its own: its own store, scoped to the project's
/// workspace, its own terminals and its own model. Nothing of it is shared with
/// another window, so two projects never show each other's orchestrator or agents.
@MainActor
final class ProjectSite {
    /// The folder, canonical. One folder is one site.
    let root: String
    let store: SessionStore
    let pool: TerminalPool
    let model: AppModel
    /// Nil where no window is made, as in tests.
    fileprivate(set) var window: NSWindow?

    init(root: String, store: SessionStore, pool: TerminalPool, model: AppModel) {
        self.root = root
        self.store = store
        self.pool = pool
        self.model = model
    }
}

/// What a site is made of. The shell gives these, so how a window looks and where
/// the runtime is stay the shell's to say.
@MainActor
struct ProjectWindowParts {
    /// A store on the same runtime as the app's own, which never starts or upgrades
    /// the runtime itself: that stays with the app's first store.
    var makeStore: () -> SessionStore
    var makePool: () -> TerminalPool
    /// Where what is typed and not sent is kept, per project.
    var messages: (String) -> MessageFile
    /// The editor's page. Nil loads none, for tests.
    var makeBridge: () -> EditorBridge?
    /// The window on a site, shown. Nil makes none.
    var makeWindow: (ProjectSite) -> NSWindow?
    /// The open and recent folders, kept over a restart of the app.
    var kept: KeptProjectsFile
    var defaults: UserDefaults = .standard
    /// Begins to follow the runtime. Other than the store's own start only in tests.
    var start: (SessionStore) -> Void = { $0.start() }
    /// Opens the folder in the runtime. Nil is the runtime's own `project.open`.
    var opener: ProjectOpener?
}

/// The windows of the projects: one per folder. A folder that is asked for again
/// brings its window forward, a closed window ends nothing in the runtime, and the
/// folders that were open are opened again at launch.
@MainActor
final class ProjectWindows {
    enum Opened {
        case opened(ProjectSite)
        /// It had a window, which is in front now.
        case focused(ProjectSite)
        /// Why not, for the person.
        case refused(String)

        var site: ProjectSite? {
            switch self {
            case let .opened(site), let .focused(site): site
            case .refused: nil
            }
        }
    }

    private let parts: ProjectWindowParts
    private(set) var kept: KeptProjects
    /// In the order they were opened.
    private(set) var sites: [ProjectSite] = []
    /// A site was made, before its store starts: the shell hooks what it needs
    /// (notifications, counts, where Claude Code keeps its transcripts).
    var onSite: ((ProjectSite) -> Void)?
    /// A site is gone, after everything of it was ended.
    var onClosed: ((ProjectSite) -> Void)?
    /// The open or recent folders changed, for the menu.
    var onKept: (() -> Void)?

    init(parts: ProjectWindowParts) {
        self.parts = parts
        kept = parts.kept.load()
        // Nothing has a window yet. What was open is opened by `restore`.
        restorable = kept.open
        kept.open = []
    }

    /// The folders that were open when the app ended.
    private var restorable: [String]

    var recent: [String] { kept.recent }

    func site(root: String) -> ProjectSite? { sites.first { $0.root == root } }
    func site(of window: NSWindow?) -> ProjectSite? { window.flatMap { window in sites.first { $0.window === window } } }
    /// The site whose window has the keys, for what the menu does.
    var key: ProjectSite? { site(of: NSApp.keyWindow) }

    /// Opens a folder in a window of its own, or brings its window forward.
    @discardableResult
    func open(_ path: String) -> Opened {
        if let why = Project.refusal(path) { return .refused(why) }
        switch kept.ask(path) {
        case let .focus(root):
            guard let site = site(root: root) else { return make(root) }
            parts.kept.save(kept)
            onKept?()
            site.window?.makeKeyAndOrderFront(nil)
            return .focused(site)
        case let .open(root):
            return make(root)
        }
    }

    private func make(_ root: String) -> Opened {
        let store = parts.makeStore()
        // Before anything is read: this window is about its project and nothing else.
        store.scope = .pending
        let pool = parts.makePool()
        let model = AppModel(store: store, pool: pool, defaults: parts.defaults, messages: parts.messages(root))
        let site = ProjectSite(root: root, store: store, pool: pool, model: model)
        model.projectOpener = parts.opener
        guard model.openProject(URL(fileURLWithPath: root), bridge: parts.makeBridge()) else {
            kept.closed(root)
            pool.closeAll()
            return .refused(model.notice ?? "The folder could not be opened.")
        }
        sites.append(site)
        parts.kept.save(kept)
        onKept?()
        onSite?(site)
        parts.start(store)
        site.window = parts.makeWindow(site)
        Log.shared.info("a window on the project \(root), \(sites.count) open")
        return .opened(site)
    }

    /// The window of a site was closed. Its sessions live on in the runtime.
    func close(_ site: ProjectSite) {
        guard let index = sites.firstIndex(where: { $0 === site }) else { return }
        sites.remove(at: index)
        kept.closed(site.root)
        parts.kept.save(kept)
        onKept?()
        end(site)
        Log.shared.info("closed the window on \(site.root), \(sites.count) open")
    }

    /// For `windowWillClose`. False for a window that is no project's.
    @discardableResult
    func closed(window: NSWindow) -> Bool {
        guard let site = site(of: window) else { return false }
        close(site)
        return true
    }

    private func end(_ site: ProjectSite) {
        site.model.saveMessagesNow()
        site.model.projectAttach?.cancel()
        site.store.stop()
        site.pool.closeAll()
        site.window = nil
        onClosed?(site)
    }

    /// At launch: the folders that were open get their windows again, in their
    /// order. One whose folder is gone opens nothing and is given back to be told.
    @discardableResult
    func restore() -> [String] {
        let wanted = KeptProjects(open: restorable, recent: []).toRestore { Project.refusal($0) == nil }
        restorable = []
        for root in wanted.open { open(root) }
        if wanted.open.isEmpty {
            parts.kept.save(kept)
            onKept?()
        }
        return wanted.gone
    }

    func clearRecent() {
        kept.clearRecent()
        parts.kept.save(kept)
        onKept?()
    }

    /// `orchestrator open <dir>` over the app's socket.
    func answer(_ path: String) -> AppSocket.Answer {
        switch open(path) {
        case let .opened(site), let .focused(site):
            if !TestRun.isHidden, site.window != nil { NSApp.activate() }
            return .opened(path: site.root)
        case let .refused(why): return .refused(code: "not_a_folder", message: why)
        }
    }

    /// The app ends. The folders stay open in the kept list, so they come back.
    func stopAll() {
        for site in sites { end(site) }
        sites = []
    }

    /// The folder of a project's unsent text: one per folder, by a name that is the
    /// same at every launch.
    static func messageFolder(_ root: String, in base: URL) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in root.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return base.appendingPathComponent("projects").appendingPathComponent(String(hash, radix: 16))
    }
}

extension AppModel {
    /// The windows of the projects, where each has one of its own. Set once by the
    /// shell. A folder asked for over the app's socket then goes to its own window.
    static weak var windows: ProjectWindows?
}
