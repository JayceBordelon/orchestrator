import AppKit
import Combine
import OrchestratorCore
import SwiftUI

/// One open file of the stage.
struct StageTab: Equatable, Identifiable {
    enum Body: Equatable {
        case loading
        case text
        /// It can not be shown, and why.
        case refused(String)
    }

    var id: String
    var name: String
    var body: Body = .loading
}

/// The tree's rows, apart from the rest so that a change of a tab does not draw the
/// tree again.
@MainActor
final class TreeModel: ObservableObject {
    enum Phase: Equatable { case loading, shown, unreadable }

    let root: String
    @Published private(set) var rows: [FileRow] = []
    @Published private(set) var phase: Phase = .loading
    private(set) var open: Set<String> = []
    private var known: [String: [FileEntry]] = [:]

    init(root: String) {
        self.root = root
        load(root)
    }

    private func load(_ folder: String, then: @escaping @MainActor () -> Void = {}) {
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { FileTree.list(folder) }.value
            do {
                guard let self else { return }
                if folder == self.root { self.phase = found == nil ? .unreadable : .shown }
                self.known[folder] = found ?? []
                self.lay()
                then()
            }
        }
    }

    private func lay() {
        let next = FileTree.rows(root: root, open: open, known: known)
        if next != rows { rows = next }
    }

    func toggle(_ folder: String) {
        if open.contains(folder) {
            open.remove(folder)
            lay()
        } else {
            open.insert(folder)
            if known[folder] == nil { load(folder) } else { lay() }
        }
    }

    /// Opens every folder on the way to a file, so its row is there.
    func show(_ path: String) {
        for folder in FileTree.folders(to: path, root: root) where !open.contains(folder) {
            open.insert(folder)
            if known[folder] == nil { load(folder) }
        }
        lay()
    }

    /// Reads again what is open, after something changed on disk.
    func refresh(_ folders: Set<String>? = nil) {
        for folder in [root] + Array(open) where folders == nil || folders?.contains(folder) == true { load(folder) }
    }

    /// For pictures and tests: what is in it is given, nothing is read.
    func show(known: [String: [FileEntry]], open: Set<String>, phase: Phase = .shown) {
        self.known = known
        self.open = open
        self.phase = phase
        lay()
    }
}

/// What the stage of one project shows: its tree, its tabs and its editor. Nothing here
/// is known to the server.
@MainActor
final class Workbench: ObservableObject {
    let project: Project
    let tree: TreeModel
    /// Nil in pictures and layout tests, where no page is loaded.
    let bridge: EditorBridge?

    @Published private(set) var tabs: [StageTab] = []
    @Published private(set) var active: String?
    @Published var treeShown = true
    @Published var railShown = true
    @Published var quickOpenShown = false
    /// Files whose text he changed and that are not written yet.
    @Published private(set) var dirty: Set<String> = []
    enum EditorPhase: Equatable { case loading, ready, failed(String) }
    @Published private(set) var editor: EditorPhase = .loading
    /// Said under the tabs until it is dismissed.
    @Published var notice: String?

    /// The files of the project by their path from its root, for quick open.
    @Published private(set) var index: [String] = []
    private var indexing = false

    /// Keys of the page that are the window's to act on.
    var onKey: (EditorKey, EditorReference?) -> Void = { _, _ in }
    /// The files that were open, so they open again.
    var onTabs: ([String], String?) -> Void = { _, _ in }
    private var loads: [String: Task<Void, Never>] = [:]

    init(project: Project, bridge: EditorBridge?) {
        self.project = project
        self.bridge = bridge
        tree = TreeModel(root: project.root.path)
        guard let bridge else {
            editor = .ready
            return
        }
        bridge.onEvent = { [weak self] in self?.take($0) }
        if bridge.isReady { editor = .ready } else if let failure = bridge.failure { editor = .failed(failure) }
    }

    var activeTab: StageTab? { tabs.first { $0.id == active } }

    // MARK: Tabs

    /// Shows a file, in a new tab where it has none.
    func open(_ path: String, line: Int? = nil, focus: Bool = true) {
        quickOpenShown = false
        tree.show(path)
        if let tab = tabs.first(where: { $0.id == path }) {
            select(tab.id, line: line, focus: focus)
            return
        }
        withAnimation(Stage.Motion.ease(Stage.Motion.panel, reduced: Self.reduced)) {
            tabs.append(StageTab(id: path, name: (path as NSString).lastPathComponent))
        }
        active = path
        tabsChanged()
        loads[path] = Task { [weak self] in
            let began = Date()
            let read = await Task.detached(priority: .userInitiated) { FileText.read(path) }.value
            guard let self, !Task.isCancelled, let at = self.tabs.firstIndex(where: { $0.id == path }) else { return }
            self.loads[path] = nil
            switch read {
            case let .refused(why):
                self.tabs[at].body = .refused(why)
            case let .text(text):
                self.tabs[at].body = .text
                let shows = self.active == path
                self.bridge?.tell(.open(id: path, path: path, text: text, show: shows, line: line, focus: shows && focus)) { reply in
                    let ms = Int(Date().timeIntervalSince(began) * 1000)
                    Log.shared.info("opened \(self.project.relative(path)), \(reply.int("lines") ?? 0) lines in \(ms) ms")
                }
            }
        }
    }

    func select(_ id: String, line: Int? = nil, focus: Bool = true) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        let changed = active != id
        active = id
        if changed { tabsChanged() }
        if tab.body == .text { bridge?.tell(.show(id: id, line: line, focus: focus)) }
    }

    func close(_ id: String) {
        guard let at = tabs.firstIndex(where: { $0.id == id }) else { return }
        loads[id]?.cancel()
        loads[id] = nil
        let wasText = tabs[at].body == .text
        withAnimation(Stage.Motion.ease(Stage.Motion.quick, reduced: Self.reduced)) { _ = tabs.remove(at: at) }
        dirty.remove(id)
        if wasText { bridge?.tell(.close(id: id)) }
        if active == id {
            active = nil
            if let next = tabs.indices.contains(at) ? tabs[at] : tabs.last { select(next.id) }
        }
        tabsChanged()
    }

    func closeActive() { if let active { close(active) } }

    func step(_ by: Int) {
        guard let active, let at = tabs.firstIndex(where: { $0.id == active }), tabs.count > 1 else { return }
        select(tabs[(at + by + tabs.count) % tabs.count].id)
    }

    private func tabsChanged() { onTabs(tabs.map(\.id), active) }

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: The editor

    func focusEditor() {
        guard let bridge, activeTab?.body == .text else { return }
        bridge.view.window?.makeFirstResponder(bridge.view)
        bridge.tell(.focus)
    }

    func retryEditor() {
        editor = .loading
        bridge?.load()
    }

    private func take(_ event: EditorEvent) {
        switch event {
        case .ready:
            editor = .ready
        case let .failed(text):
            if text == "reload" {
                // The page starts anew and knows no file. Each is given again.
                editor = .loading
                let again = tabs.filter { $0.body == .text }.map(\.id)
                let shown = active
                for id in again { reopen(id, show: id == shown) }
            } else {
                editor = .failed(text)
            }
        case let .dirty(id, isDirty):
            if isDirty { dirty.insert(id) } else { dirty.remove(id) }
        case let .key(key, reference):
            onKey(key, reference)
        case .log, .save, .followPaused, .focus, .cursor:
            break
        }
    }

    private func reopen(_ path: String, show: Bool) {
        Task { [weak self] in
            let read = await Task.detached { FileText.read(path) }.value
            guard let self, case let .text(text) = read else { return }
            self.bridge?.tell(.open(id: path, path: path, text: text, show: show))
        }
    }

    // MARK: Quick open

    func showQuickOpen() {
        quickOpenShown = true
        refreshIndex()
    }

    func refreshIndex() {
        guard !indexing else { return }
        indexing = true
        let root = project.root.path
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { FileIndex.list(root) }.value
            guard let self else { return }
            self.indexing = false
            if found != self.index { self.index = found }
        }
    }

    // MARK: Fixed content for tests and pictures

    func show(tabs: [StageTab], active: String?, dirty: Set<String> = [], editor: EditorPhase = .ready, index: [String] = []) {
        self.tabs = tabs
        self.active = active
        self.dirty = dirty
        self.editor = editor
        self.index = index
    }
}
