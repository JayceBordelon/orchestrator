import AppKit
import ImageIO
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
        /// A picture, shown as one.
        case image
    }

    var id: String
    var name: String
    var body: Body = .loading
    /// The file is not on disk any more.
    var gone = false
    /// Text in another encoding than UTF-8, by its name: shown, never written.
    var encoding: String?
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
        // He opened or closed it himself: it is his from now on.
        lent.remove(folder)
        if open.contains(folder) {
            open.remove(folder)
            lay()
        } else {
            open.insert(folder)
            if known[folder] == nil { load(folder) } else { lay() }
        }
    }

    /// Folders that were opened for an agent's file and not by him. They close again
    /// when that file's tab has gone, so his own layout of the tree comes back.
    private(set) var lent: Set<String> = []

    /// Opens every folder on the way to a file, so its row is there. `his` is false
    /// where the editor went there by itself, after an agent.
    func show(_ path: String, his: Bool = true) {
        for folder in FileTree.folders(to: path, root: root) {
            if open.contains(folder) {
                if his { lent.remove(folder) }
                continue
            }
            open.insert(folder)
            if !his { lent.insert(folder) }
            if known[folder] == nil { load(folder) }
        }
        lay()
    }

    /// Closes the folders that were only open for files that are gone from the tabs.
    func release(keeping paths: [String]) {
        guard !lent.isEmpty else { return }
        var needed: Set<String> = []
        for path in paths { needed.formUnion(FileTree.folders(to: path, root: root)) }
        // A folder that holds an open one of his stays too.
        for folder in open.subtracting(lent) { needed.formUnion(FileTree.folders(to: folder, root: root)) }
        let closing = lent.subtracting(needed)
        guard !closing.isEmpty else { return }
        lent.subtract(closing)
        open.subtract(closing)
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

/// The marks of what agents wrote: which files have changes he has not seen, and where
/// each agent wrote last.
@MainActor
final class StageMarks: ObservableObject {
    /// The counts as they are, which grow with every write.
    fileprivate(set) var unseen: [String: Int] = [:] {
        didSet {
            let capped = unseen.mapValues { min($0, 100) }
            if capped != shown { shown = capped }
        }
    }
    /// The counts as they are drawn: up to 99, then "99+". A file an agent writes all
    /// the time stops being drawn anew once its count shows that.
    @Published private(set) var shown: [String: Int] = [:]
    /// Published only when an agent is in another file than before: the line and the
    /// time change with every write and nothing that is drawn shows them.
    @Published fileprivate(set) var files: [String: String] = [:]
    fileprivate(set) var lastEdit: [String: Workbench.Edit] = [:]
    /// What git says of each file against the last commit. A folder that is new as a whole has its own entry.
    @Published fileprivate(set) var git: [String: GitMark] = [:]
    /// Files git knows as deleted: they have no row in the tree.
    @Published fileprivate(set) var gitGone: [String] = []
    /// What each agent changed here since the window opened, the newest first.
    @Published fileprivate(set) var changed: [String: [Workbench.Changed]] = [:]

    /// What `.gitignore` leaves out, as git names it: files, and folders as a whole.
    @Published fileprivate(set) var ignored: Set<String> = []

    /// The mark of a row: its own, or for a closed folder that anything under it changed.
    func gitMark(_ path: String, folderClosed: Bool) -> GitMark? {
        if let own = git[path] { return own }
        guard folderClosed, !git.isEmpty || !gitGone.isEmpty else { return nil }
        let under = path + "/"
        return git.keys.contains { $0.hasPrefix(under) } || gitGone.contains { $0.hasPrefix(under) } ? .modified : nil
    }

    /// Whether a row is of what git leaves out, or of what tools keep for themselves.
    func isIgnored(_ path: String, root: String) -> Bool {
        if ignored.contains(path) { return true }
        if let relative = PathKey.relative(path, to: root), IgnoreRules.byName(relative) { return true }
        return !ignored.isEmpty && ignored.contains { path.hasPrefix($0 + "/") }
    }

    fileprivate func set(_ edits: [String: Workbench.Edit]) {
        lastEdit = edits
        let now = edits.mapValues(\.path)
        if now != files { files = now }
    }
}

/// What the stage of one project shows: its tree, its tabs and its editor. Nothing here
/// is known to the server.
@MainActor
final class Workbench: ObservableObject {
    let project: Project
    let tree: TreeModel
    /// Nil in pictures and layout tests, where no page is loaded.
    private(set) var bridge: EditorBridge?
    /// Counts the pages the editor has had, so the view takes the new one when it is renewed.
    @Published private(set) var pages = 1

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
    /// Said under the tabs for a moment, quietly: what just happened and how to take it
    /// back. It goes by itself.
    @Published var said: String? {
        didSet {
            guard let said else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Stage.Motion.hold))
                if self?.said == said { self?.said = nil }
            }
        }
    }

    /// The files of the project by their path from its root, for quick open.
    @Published private(set) var index: [String] = []
    private var indexing = false

    // MARK: Live edits

    /// Whom the editor follows to where they write.
    enum Follow: Equatable {
        case off
        /// Whoever wrote last.
        case any
        /// One agent, by its pane.
        case agent(String)
    }

    @Published private(set) var follow: Follow = .any
    /// He scrolled or clicked in the editor, so it stays where he is until he says go on.
    @Published private(set) var followPaused = false
    /// What changes with every write of an agent. It is an object of its own, watched
    /// only by the dots and the agents' rows, so a write does not draw the window again.
    let live = StageMarks()
    /// How many changes each file got that he has not looked at.
    private(set) var unseen: [String: Int] {
        get { live.unseen }
        set { if live.unseen != newValue { live.unseen = newValue } }
    }
    /// Where each agent wrote last: the file, the line, and when.
    private(set) var lastEdit: [String: Edit] {
        get { live.lastEdit }
        set {
            // Said once per file an agent turns to, never per edit, so a run can be read from outside.
            for (pane, edit) in newValue where live.lastEdit[pane]?.path != edit.path { noteWriter(pane, edit) }
            live.set(newValue)
        }
    }
    /// Where each open file stands between his text and what is on disk: a change that
    /// waits for him because he has unsaved text, or a file that is gone.
    @Published private(set) var conflicts: [String: FileConflict] = [:]
    /// The file whose bar was just pointed at, because he must choose there first.
    @Published private(set) var nudged: String?
    /// The file whose changes since he last looked are shown side by side.
    @Published private(set) var comparing: String?
    /// The text each file had when he last looked at it.
    private var seenText: [String: String] = [:]
    /// Said when a file could not be written, for the test that nothing is lost in silence.
    private(set) var writeFailures: [String] = []

    struct Edit: Equatable {
        var path: String
        var line: Int
        var at: Date
    }

    /// One file an agent changed: how, how often, and the text it had before the
    /// agent's first change, where that is known.
    struct Changed: Equatable, Identifiable {
        enum Kind: String { case wrote = "M", made = "N", removed = "D", renamed = "R" }
        var path: String
        var kind: Kind
        var writes = 1
        var at: Date
        var before: String?
        var id: String { path }
    }

    /// The agents that changed something here, by pane, in the order they came.
    private(set) var changedOrder: [String] = []

    /// Notes that an agent changed a file, for the list that stays after its turn.
    private func record(_ pane: String, _ path: String, _ kind: Changed.Kind, before: String?, at: Date, from: String? = nil) {
        defer { onChange(pane, path, kind, from, at) }
        var list = live.changed[pane] ?? []
        if let index = list.firstIndex(where: { $0.path == path }) {
            var entry = list.remove(at: index)
            entry.writes += 1
            entry.at = at
            // A file it made and writes again is still one it made.
            if !(entry.kind == .made && kind == .wrote) { entry.kind = kind }
            if entry.before == nil { entry.before = before }
            list.insert(entry, at: 0)
        } else {
            list.insert(Changed(path: path, kind: kind, at: at, before: before), at: 0)
        }
        if list.count > 200 { list.removeLast(list.count - 200) }
        if !changedOrder.contains(pane) { changedOrder.append(pane) }
        live.changed[pane] = list
    }

    /// What an agent changed here, newest first.
    func changes(of pane: String) -> [Changed] { live.changed[pane] ?? [] }

    /// Opens a file from the list of an agent's changes, with what the agent changed
    /// in it beside what it was before. A file that is gone opens nothing.
    func show(_ change: Changed, of pane: String) {
        guard FileManager.default.fileExists(atPath: change.path) else {
            notice = "\((change.path as NSString).lastPathComponent) was removed by \(called(pane))."
            return
        }
        open(change.path)
        guard let before = change.before else { return }
        let path = PathKey.canonical(change.path)
        Task { [weak self] in
            // Once the page has the file.
            for _ in 0..<40 {
                guard let self else { return }
                if self.tabs.first(where: { $0.id == path })?.body == .text { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.active == path, self.tabs.first(where: { $0.id == path })?.body == .text else { return }
            self.comparing = path
            self.bridge?.tell(.compare(id: path, original: before, left: "Before \(self.called(pane))", right: "Now"))
        }
    }

    // MARK: What git says

    private var gitRefresh: Task<Void, Never>?

    /// Reads git's status a moment after the last change, off the main thread.
    func refreshGit(soon: Bool = false) {
        gitRefresh?.cancel()
        let root = project.root.path
        gitRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(soon ? 10 : 400))
            guard !Task.isCancelled else { return }
            let entries = await Task.detached(priority: .utility) { GitStatus.read(root) }.value
            guard let self, !Task.isCancelled, let entries else { return }
            var marks: [String: GitMark] = [:], gone: [String] = [], left: Set<String> = []
            for entry in entries {
                if entry.mark == .ignored { left.insert(entry.path) } else if entry.mark == .deleted { gone.append(entry.path) } else { marks[entry.path] = entry.mark }
            }
            if left != self.live.ignored { self.live.ignored = left }
            if marks != self.live.git { self.live.git = marks }
            if gone != self.live.gitGone { self.live.gitGone = gone }
            // A file an agent wrote that git does not know yet is one it made.
            var lists = self.live.changed
            for (pane, list) in lists {
                lists[pane] = list.map { entry in
                    var entry = entry
                    if entry.kind == .wrote, let mark = marks[entry.path], mark == .untracked || mark == .added { entry.kind = .made }
                    return entry
                }
            }
            if lists != self.live.changed { self.live.changed = lists }
        }
    }

    /// The change that waits for him in a file, where one does.
    func held(_ path: String) -> FileConflict.Incoming? { conflicts[path]?.incoming }

    /// The name of an agent by its pane, as the window knows it.
    var nameOf: (String) -> String? = { _ in nil }
    /// The names the journal gave with the reports of edits, for agents this window has no row of.
    private var names: [String: String] = [:]
    /// What an agent is called in the editor.
    func called(_ pane: String) -> String { nameOf(pane) ?? names[pane] ?? "an agent" }
    private(set) var watcher: ProjectWatcher?
    private var who = Attributor()
    /// Changes that no agent has claimed yet: where they were, for the flag that comes later.
    private var unclaimed: [Int: Edit] = [:]
    private var treeRefresh: Task<Void, Never>?
    private var staleFolders: Set<String> = []

    /// Files that are open and not in front whose newest text the page does not have
    /// yet. A file nobody looks at is not given every write of an agent one by one: it
    /// gets the newest text when it comes to the front.
    private var behind: [String: (text: String, agent: String?)] = [:]
    /// The text the page holds of each open file, as far as the app gave it. What a
    /// file that is behind gets is the change from this to its newest text.
    private var pageText: [String: String] = [:]

    /// Gives the page what changed in a file that is behind, as hunks from what the page
    /// holds, so that it comes to the front with the wash on everything he has not seen
    /// and the lines typing in.
    private func catchUp(_ path: String, follow: Bool = false) {
        guard let entry = behind.removeValue(forKey: path), let bridge else { return }
        guard let held = pageText[path], held.utf8.count <= FileText.most else {
            pageText[path] = entry.text
            bridge.tell(.replace(id: path, text: entry.text)) { [weak self] reply in
                if reply.reason == "dirty" { self?.hold(path, entry.text, entry.agent) }
            }
            return
        }
        let diff = LineDiff.edits(from: held, to: entry.text)
        trace?.note("caught up", ["path": path, "agent": entry.agent ?? ""])
        put(path, entry.text, diff, agent: entry.agent, follow: follow, heard: Date())
    }

    /// Every file that is behind gets its newest text now, for what reads the page's
    /// texts from outside.
    func catchUpAll() { for path in Array(behind.keys) { catchUp(path) } }

    // MARK: Renewing the page

    /// Monaco's page keeps a little of every change it drew, for as long as the page
    /// lives (measured: about 14 KB a change while agents write). So after many changes,
    /// in a moment in which he has not touched the editor and has nothing unsaved, the
    /// editor gets a new page: it is made out of sight, given the open files, and put in
    /// the old one's place at once, where he is in the file. The app renews its own
    /// lists the same way (`AgentList.renewAfter`).
    private var drawn = 0
    private var touched = Date()
    private var renewing = false
    private var nextPage: EditorBridge?
    /// Makes the next page. Tests give one that WebKit takes as seen.
    var makeBridge: () -> EditorBridge = { EditorBridge() }
    private(set) var renewals = 0

    private func renewWhenQuiet() {
        guard !renewing, drawn >= Stage.renewAfter, dirty.isEmpty, conflicts.isEmpty, comparing == nil,
            Date().timeIntervalSince(touched) >= Stage.renewRest, let old = bridge, old.isReady
        else { return }
        renewing = true
        // Where he is in the file in front, so the new page shows the same lines.
        old.tell(.state()) { [weak self] state in
            guard let self else { return }
            let line = state.int("firstLine"), top = state.double("scrollTop")
            let next = self.makeBridge()
            // Held here until it takes the old one's place, or is let go.
            self.nextPage = next
            next.scale = old.scale
            next.onEvent = { [weak self, weak next] event in
                guard let self, let next, case .ready = event else { return }
                self.fill(next, line: line, top: top, hadKeys: state.bool("focused") ?? false)
            }
            if next.isReady { self.fill(next, line: line, top: top, hadKeys: state.bool("focused") ?? false) }
        }
    }

    /// Gives a new page the open files, then puts it in the place of the old one.
    private func fill(_ next: EditorBridge, line: Int?, top: Double?, hadKeys: Bool) {
        guard renewing, bridge !== next else { return }
        next.onEvent = { _ in }
        let open = tabs.filter { $0.body == .text }.map(\.id)
        var given: [String: String] = [:]
        for path in open {
            guard let text = watcher?.knownText(path) ?? pageText[path] else { continue }
            given[path] = text
            next.tell(.open(id: path, path: path, text: text, show: path == active, line: path == active ? line : nil))
        }
        // Scrolled to the very point where the old page stands.
        if let top, active != nil { next.tell(.scroll(top: top)) }
        // The answer to the last message says that all before it are in.
        next.tell(.follow(follow != .off && !followPaused)) { [weak self] _ in
            guard let self, self.renewing else { return }
            self.renewing = false
            self.nextPage = nil
            // If he came back to it meanwhile, the old page stays.
            guard self.dirty.isEmpty, self.conflicts.isEmpty, self.comparing == nil else { return }
            next.onEvent = { [weak self] in self?.take($0) }
            self.bridge = next
            self.pageText = given
            // What changed on disk while the page was made is given when its file is shown.
            self.behind = [:]
            for path in open {
                if let known = self.watcher?.knownText(path), known != given[path] { self.behind[path] = (known, nil) }
            }
            self.drawn = 0
            self.renewals += 1
            self.pages += 1
            if let active = self.active { self.catchUp(active) }
            if hadKeys { DispatchQueue.main.async { self.focusEditor() } }
            Log.shared.info("the editor's page was renewed after many changes, \(open.count) files given to the new one")
        }
    }

    private var nudge: Timer?

    /// While he has unsaved text the page is asked now and then to save what he left
    /// alone for a moment. Its own clock does that too, but the system may hold the
    /// clock of a window back that nobody looks at, and an agent would read old text.
    private func nudgeWhileUnsaved() {
        if dirty.isEmpty {
            nudge?.invalidate()
            nudge = nil
        } else if nudge == nil {
            nudge = Timer.scheduledTimer(withTimeInterval: Stage.Motion.autosave / 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.bridge?.tell(.idle) }
            }
        }
    }

    /// In a test run that asks for it: what the stage showed, written down.
    private var trace: StageTrace?

    /// In a test run the trace also follows the agents' rows and the reply being written.
    func traces(_ model: AppModel) { trace?.watch(model) }

    // MARK: Lanes. What they do is in Workbench+Lanes.swift.

    /// The agents that write in a checkout of their own. Their folders are watched
    /// too, and a file of theirs opens as a tab like any other, by its own path.
    @Published var lanes: LaneSet = .none {
        didSet { if lanes != oldValue { lanesChanged() } }
    }
    /// Changes he has not seen, by the project's own path: in his files and in every
    /// lane's copy of them. Only kept while there are lanes, see `marks`.
    @Published var laneMarks: [String: Int] = [:]
    /// The file in front in every checkout that has it: his own and each lane's.
    @Published var copies: [FileCopy] = []
    /// Whose copy each open file is, where it is a lane's: "scout's copy".
    @Published var laneLabels: [String: String] = [:]
    var laneBag: Set<AnyCancellable> = []

    /// An agent changed a file here: its pane, the path, how, the old path of a rename,
    /// and when. For the panes of an agent's window.
    var onChange: (String, String, Changed.Kind, String?, Date) -> Void = { _, _, _, _, _ in }
    /// Keys of the page that are the window's to act on.
    var onKey: (EditorKey, EditorReference?) -> Void = { _, _ in }
    /// The files that were open, so they open again.
    var onTabs: ([String], String?) -> Void = { _, _ in }
    private var loads: [String: Task<Void, Never>] = [:]

    /// `watches` is off in pictures and layout tests, which change nothing on disk.
    init(project: Project, bridge: EditorBridge?, watches: Bool = true) {
        self.project = project
        self.bridge = bridge
        tree = TreeModel(root: project.root.path)
        if watches {
            let made = ProjectWatcher(root: project.root.path) { [weak self] batch in
                Task { @MainActor in self?.take(batch) }
            }
            watcher = made
            made.start()
            refreshGit(soon: true)
        }
        guard let bridge else {
            editor = .ready
            return
        }
        bridge.onEvent = { [weak self] in self?.take($0) }
        trace = StageTrace(self)
        if bridge.isReady { editor = .ready } else if let failure = bridge.failure { editor = .failed(failure) }
    }

    var activeTab: StageTab? { tabs.first { $0.id == active } }

    // MARK: Tabs

    /// Shows a file, in a new tab where it has none.
    func open(_ path: String, line: Int? = nil, focus: Bool = true) {
        open(path, line: line, focus: focus, arrival: nil, front: true)
    }

    /// With an arrival it is an agent's write that opens the file, not he: the tab is
    /// the agent's, it shows the text of before with the change coming in, and it may
    /// open behind the file in front.
    private func open(_ path: String, line: Int?, focus: Bool, arrival: Arrival?, front: Bool) {
        // One name for one file, however it was asked for.
        let path = PathKey.canonical(path)
        if arrival == nil { quickOpenShown = false }
        if front { tree.show(path, his: arrival == nil) }
        if let tab = tabs.first(where: { $0.id == path }) {
            if front { select(tab.id, line: line, focus: focus, his: arrival == nil) } else if arrival == nil { his(path) }
            return
        }
        // The tab bar eases it in, where someone sees it.
        tabs.append(StageTab(id: path, name: (path as NSString).lastPathComponent))
        if let arrival {
            arrived.insert(path)
            writtenAt[path] = arrival.heard
        }
        if front {
            look(path)
            // Where he was, to go back to when the agent's tab leaves.
            if arrival != nil, let active, !arrived.contains(active) { cameFrom = active }
            active = path
            if let arrival {
                shown.insert(path)
                lingers(path, since: arrival.heard)
            }
        }
        tabsChanged()
        let given = arrival?.before
        loads[path] = Task { [weak self] in
            let began = Date()
            let (read, before, foreign, picture) = await Task.detached(priority: .userInitiated) { () -> (FileText, String?, (text: String, encoding: String)?, Bool) in
                let read = FileText.read(path)
                var foreign: (text: String, encoding: String)?
                var picture = false
                if case .refused = read {
                    // A picture by its name and by what it holds, not by its name alone.
                    if FileText.isPicture(path), let data = FileManager.default.contents(atPath: path),
                        let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
                        CGImageSourceCreateImageAtIndex(source, 0, nil) != nil {
                        picture = true
                    } else {
                        foreign = FileText.foreign(path)
                    }
                }
                // What the file held before an agent's first write here is not known: the
                // last commit says what is new in it.
                return (read, arrival == nil ? nil : given ?? FileIndex.committed(path), foreign, picture)
            }.value
            guard let self, !Task.isCancelled, let at = self.tabs.firstIndex(where: { $0.id == path }) else { return }
            self.loads[path] = nil
            switch read {
            case .refused where picture:
                self.tabs[at].body = .image
            case .refused where foreign != nil:
                // Text in another encoding: shown as it reads, and never written.
                guard let foreign else { return }
                self.tabs[at].body = .text
                self.tabs[at].encoding = foreign.encoding
                self.pageText[path] = foreign.text
                self.seenText[path] = foreign.text
                self.bridge?.tell(.open(id: path, path: path, text: foreign.text, show: self.active == path, line: line, focus: false, readOnly: true))
            case let .refused(why):
                self.tabs[at].body = .refused(why)
            case let .text(text):
                self.tabs[at].body = .text
                self.watcher?.track(path, text: text)
                self.offText[path] = nil
                // An agent's file opens on the text of before, and its change comes in
                // before his eyes like any other.
                var first = text
                if arrival != nil, let before, before != text, before.utf8.count <= FileText.most { first = before }
                self.seenText[path] = first
                self.pageText[path] = first
                let shows = self.active == path
                self.bridge?.tell(.open(id: path, path: path, text: first, show: shows, line: first == text ? line : nil, focus: shows && focus)) { reply in
                    let ms = Int(Date().timeIntervalSince(began) * 1000)
                    Log.shared.info("opened \(self.project.relative(path)), \(reply.int("lines") ?? 0) lines in \(ms) ms")
                }
                // What it changed is not known: the file still says who wrote it.
                if let arrival, first == text { self.bridge?.tell(.flag(id: path, line: line ?? 1, name: arrival.agent)) }
                guard let arrival, first != text else { return }
                if shows {
                    self.put(path, text, LineDiff.edits(from: first, to: text), agent: arrival.agent, follow: true, heard: arrival.heard)
                } else {
                    self.behind[path] = (text, arrival.agent)
                }
            }
        }
    }

    /// `his` is false where the editor goes to a file by itself, after an agent.
    func select(_ id: String, line: Int? = nil, focus: Bool = true, his: Bool = true, follow: Bool = false) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if his { self.his(id) }
        let changed = active != id
        if changed { leave() }
        if changed, !his, let active, !arrived.contains(active), arrived.contains(id) { cameFrom = active }
        active = id
        look(id)
        waiting.removeAll { $0 == id }
        if changed, !his { tree.show(id, his: false) }
        if changed, !his, arrived.contains(id) { explainFollowing() }
        if changed, arrived.contains(id) {
            // Its moment after the last write counts from when it is seen.
            shown.insert(id)
            lingers(id)
        }
        if changed { tabsChanged() }
        if tab.body == .text {
            // Shown first, so what it missed comes in before his eyes.
            bridge?.tell(.show(id: id, line: line, focus: focus))
            catchUp(id, follow: follow)
        }
    }

    /// `keeping` is for a tab of an agent that leaves by itself: the file's text stays
    /// known for a while, so the agent's next write there comes in as hunks again.
    func close(_ id: String, keeping: Bool = false, next: String? = nil) {
        guard let at = tabs.firstIndex(where: { $0.id == id }) else { return }
        loads[id]?.cancel()
        loads[id] = nil
        arrived.remove(id)
        leaving[id]?.cancel()
        leaving[id] = nil
        writtenAt[id] = nil
        shown.remove(id)
        waiting.removeAll { $0 == id }
        if cameFrom == id { cameFrom = nil }
        let wasText = tabs[at].body == .text
        tabs.remove(at: at)
        dirty.remove(id)
        conflicts[id] = nil
        behind[id] = nil
        pageText[id] = nil
        seenText[id] = nil
        if comparing == id { comparing = nil }
        if keeping, wasText, let known = watcher?.knownText(id) {
            offText[id] = known
            watcher?.release(id)
        } else {
            offText[id] = nil
            watcher?.untrack(id)
        }
        if wasText { bridge?.tell(.close(id: id)) }
        tree.release(keeping: tabs.map(\.id))
        if active == id {
            active = nil
            let chosen = next.flatMap { want in tabs.first { $0.id == want } }
            // Going on to the next file is not his opening of it.
            if let next = chosen ?? (tabs.indices.contains(at) ? tabs[at] : tabs.last) { select(next.id, focus: !keeping, his: false, follow: keeping) }
        }
        tabsChanged()
    }

    // MARK: Tabs the agents open

    /// An agent's write that opens a file.
    private struct Arrival {
        var agent: String
        /// The file's text before the write, where it is known.
        var before: String?
        var heard: Date
    }

    /// The tabs an agent's write opened and he has not made his own. They leave by
    /// themselves a moment after the last write. His own tabs never do.
    private(set) var arrived: Set<String> = []
    private var leaving: [String: Task<Void, Never>] = [:]
    private var writtenAt: [String: Date] = [:]
    /// The file of his that was in front before the agents' tabs came.
    private var cameFrom: String?
    /// The text of files that are not open and were written lately, so the next write
    /// there can be shown as what changed. Never more than the watcher keeps.
    private var offText: [String: String] = [:]
    /// The text before a change that no agent has claimed yet, and when.
    private var beforeUnclaimed: [String: (text: String, at: Date)] = [:]

    /// Said once, the first time the editor goes to an agent's file by itself: what
    /// following is, where it is seen. Never in a test run.
    var explains = !TestRun.isOn && NSClassFromString("XCTestCase") == nil
    static let explainedKey = "stageFollowingExplained"

    private func explainFollowing() {
        guard explains, !UserDefaults.standard.bool(forKey: Self.explainedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.explainedKey)
        said = "The editor follows the agents: it opens the files they write, goes to the lines as they land, and comes back to your file after. Shift Command F, or the eye beside the tabs, stops that."
    }

    /// The agents' tabs that have been in front. Only those leave by themselves: one
    /// that never came to the front waits for its turn.
    private var shown: Set<String> = []
    /// The agents' files that wait to come to the front, the oldest first.
    private(set) var waiting: [String] = []
    /// The pane that wrote each file last.
    private var writer: [String: String] = [:]
    /// Whether the agent of a pane works now. An agent's file in front stays while its
    /// agent is still at work, so the editor does not go back to his file between two
    /// of its writes.
    var isWorking: (String) -> Bool = { _ in false }
    /// The agents that work now and could write in this project, by their panes.
    var workers: () -> [String] = { [] }

    /// He opened it, clicked its tab, moved in it or typed in it: the tab is his now and stays.
    private func his(_ path: String) {
        waiting.removeAll { $0 == path }
        guard arrived.remove(path) != nil else { return }
        shown.remove(path)
        leaving[path]?.cancel()
        leaving[path] = nil
        writtenAt[path] = nil
        tabsChanged()
    }

    /// An agent's tab was written to, or came to the front: it stays a moment longer
    /// from now. One that has not been in front yet does not count its moment.
    private func lingers(_ path: String, since: Date? = nil) {
        guard arrived.contains(path) else { return }
        if let since { writtenAt[path] = since }
        guard shown.contains(path) else { return }
        leaving[path]?.cancel()
        leaving[path] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Stage.Motion.linger))
            guard let self, !Task.isCancelled else { return }
            self.leaves(path)
        }
    }

    /// The moment after the last write is over. The tab goes. Where it was in front
    /// the editor goes straight to the agents' file that waits, and only back to where
    /// he was when no agent is at work on it any more.
    private func leaves(_ path: String) {
        leaving[path] = nil
        guard arrived.contains(path) else { return }
        // With his text in it, or looked at side by side, it is his.
        guard !dirty.contains(path), conflicts[path] == nil, comparing != path else { return his(path) }
        guard active == path else {
            trace?.note("left", ["path": path])
            return close(path, keeping: true)
        }
        waiting.removeAll { queued in !tabs.contains { $0.id == queued } }
        var next = waiting.first
        if next == nil {
            let last = writtenAt[path] ?? .distantPast
            if let pane = writer[path], isWorking(pane), Date().timeIntervalSince(last) < Stage.Motion.patience {
                // Its agent is still at work: its next write is likely here or in the
                // next file, and his own file in between would only flash.
                leaving[path] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Stage.Motion.rest / 2))
                    guard let self, !Task.isCancelled else { return }
                    self.leaves(path)
                }
                return
            }
            next = cameFrom
        } else {
            waiting.removeFirst()
            followedAt = Date()
            trace?.note("followed", ["path": next ?? "", "later": true, "handover": true])
        }
        trace?.note("left", ["path": path])
        close(path, keeping: true, next: next)
    }

    private func remember(_ path: String, _ text: String?) {
        offText[path] = text
        guard offText.count > 48 else { return }
        offText = offText.filter { watcher?.knownText($0.key) != nil }
    }

    func closeActive() { if let active { shut(active) } }

    // MARK: Nothing of his is lost

    /// He closes a tab himself. Text he has not saved is written first, without the
    /// wait for a quiet second. Where an agent's change waits for his choice the tab
    /// stays and the bar is pointed at, since writing would decide for him.
    func shut(_ id: String) {
        guard dirty.contains(id) else { return close(id) }
        saveAll(only: [id]) { [weak self] done in if done { self?.close(id) } }
    }

    /// True while text of his is not on disk.
    var hasUnsaved: Bool { !dirty.isEmpty }

    /// Writes every unsaved text now: the window closes, the project closes or the app
    /// ends. `then(true)` once all of it is on disk. False when a file waits for his
    /// choice between his text and an agent's: that file comes to the front.
    func saveAll(only: Set<String>? = nil, then: @escaping (Bool) -> Void) {
        let wanted = dirty.filter { only?.contains($0) ?? true }
        if let held = wanted.sorted().first(where: { conflicts[$0]?.asks == true }) {
            if active != held { select(held) }
            run(.nudge, held)
            return then(false)
        }
        guard let bridge, !wanted.isEmpty else { return then(true) }
        var left = wanted.count
        var answered = false
        let failed = writeFailures.count
        let finish = { (ok: Bool) in
            guard !answered else { return }
            answered = true
            then(ok)
        }
        for path in wanted {
            bridge.tell(.text(id: path)) { [weak self] reply in
                if let self, let text = reply.string("text") {
                    self.save(path, text: text, version: reply.int("version") ?? 0, byKey: false)
                    self.trace?.note("flushed", ["path": path])
                }
                left -= 1
                if left == 0 { finish((self?.writeFailures.count ?? failed) == failed) }
            }
        }
        // A page that is gone has no text to give. Nothing waits on it for long.
        Task {
            try? await Task.sleep(for: .seconds(Stage.Motion.rest))
            if !answered { Log.shared.error("the editor did not give its unsaved text in time: \(wanted.sorted())") }
            finish(true)
        }
    }

    func step(_ by: Int) {
        guard let active, let at = tabs.firstIndex(where: { $0.id == active }), tabs.count > 1 else { return }
        select(tabs[(at + by + tabs.count) % tabs.count].id)
    }

    /// What opens again next time is his own tabs. The agents' come and go.
    private func tabsChanged() {
        let kept = tabs.map(\.id).filter { !arrived.contains($0) }
        let front = active.flatMap { arrived.contains($0) ? cameFrom : $0 }
        onTabs(kept, front.flatMap { kept.contains($0) ? $0 : nil })
    }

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
            touched = Date()
            if isDirty {
                handAt = Date()
                his(id)
            }
            if isDirty { dirty.insert(id) } else { dirty.remove(id) }
            nudgeWhileUnsaved()
            send(id, isDirty ? .typed : .untyped)
        case let .key(key, reference):
            if key == .compare { return toggleCompare() }
            if key == .escape { return endCompare() }
            onKey(key, reference)
        case .hand:
            touched = Date()
            handAt = Date()
        case let .save(id, text, version, why):
            save(id, text: text, version: version, byKey: why == "key")
        case let .cursor(id, _, _, _):
            touched = Date()
            handAt = Date()
            his(id)
            // He moved in the file himself: he has seen it as it is now.
            if id == active { saw(id) }
        case .log, .focus:
            break
        }
    }

    // MARK: What changed on disk

    /// He has this file in front of him now, so its changes are seen.
    private func look(_ path: String) {
        if unseen[path] != nil { unseen[path] = nil }
    }

    /// He goes to another file. What this one holds now is what he saw of it last.
    private func leave() {
        guard let active, comparing != active else { return }
        saw(active)
    }

    /// He has seen the file as it is on disk now: the next "what changed since I looked"
    /// starts from here, and the quiet marks beside its lines go.
    private func saw(_ path: String) {
        guard let known = watcher?.knownText(path) else { return }
        if seenText[path] != known {
            seenText[path] = known
            bridge?.tell(.seen(id: path))
        }
    }

    // MARK: He and an agent in one file

    /// One event for a file's state, and what it asks for is done.
    private func send(_ path: String, _ event: FileConflict.Event) {
        var state = conflicts[path] ?? FileConflict()
        let effects = state.take(event)
        if state != conflicts[path] { conflicts[path] = state == FileConflict() ? nil : state }
        for effect in effects { run(effect, path) }
    }

    private func run(_ effect: FileConflict.Effect, _ path: String) {
        switch effect {
        case let .apply(text, _):
            // What waited goes in now that his text is the saved one again.
            behind[path] = nil
            pageText[path] = text
            bridge?.tell(.replace(id: path, text: text))
        case let .replaceEditor(text):
            pageText[path] = text
            dirty.remove(path)
            let agent = taking
            taking = nil
            guard let bridge else { return }
            // Their text comes in over his as a change like any other: washed, marked and
            // with their name, and as one step that Command Z takes back.
            bridge.tell(.text(id: path)) { [weak self] reply in
                let diff = reply.string("text").map { LineDiff.edits(from: $0, to: text) }
                if let diff, !diff.whole, !diff.endsChanged {
                    bridge.tell(.apply(id: path, edits: diff.edits, base: diff.base, agent: agent, follow: true, animate: true, force: true)) { applied in
                        if !applied.ok { bridge.tell(.replace(id: path, text: text, force: true)) }
                    }
                } else {
                    bridge.tell(.replace(id: path, text: text, force: true))
                }
                self?.said = "Your text in \((path as NSString).lastPathComponent) was replaced by \(agent.map { "\($0)'s" } ?? "the text on disk"). Command Z brings it back."
            }
        case .write:
            guard let bridge else { return }
            bridge.tell(.text(id: path)) { [weak self] reply in
                guard let self, let text = reply.string("text") else { return }
                self.write(path, text: text, version: reply.int("version") ?? 0)
            }
        case .nudge:
            nudged = path
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Stage.Motion.wash))
                if self?.nudged == path { self?.nudged = nil }
            }
        case let .compare(theirs):
            comparing = path
            let who = conflicts[path]?.incoming?.agent.map { "\($0)'s change" } ?? "The change on disk"
            bridge?.tell(.compare(id: path, original: theirs, left: who, right: "Your text, not saved", theirs: true))
        case .endCompare:
            if comparing == path { comparing = nil }
            bridge?.tell(.endCompare)
        }
    }

    /// The bar's buttons, and their keys.
    func takeTheirs(_ path: String? = nil) {
        guard let path = path ?? active else { return }
        taking = conflicts[path]?.incoming?.agent
        send(path, .takeTheirs)
    }
    /// Whose text he is taking, for the moment between his choice and the editor's answer.
    private var taking: String?
    func keepMine(_ path: String? = nil) { if let path = path ?? active { send(path, .keepMine) } }

    /// Command D. With a change that waits: his text beside theirs. Otherwise what
    /// changed in the file since he last looked at it. Again, or Escape, ends it.
    func toggleCompare() {
        guard let path = active, activeTab?.body == .text else { return }
        if comparing == path { return endCompare() }
        if conflicts[path]?.incoming != nil { return send(path, .showDiff) }
        guard let now = watcher?.knownText(path) else { return }
        comparing = path
        bridge?.tell(.compare(id: path, original: seenText[path] ?? now, left: "When you last looked", right: "Now"))
    }

    func endCompare() {
        guard let path = comparing else { return }
        if conflicts[path]?.comparing == true { return send(path, .hideDiff) }
        comparing = nil
        bridge?.tell(.endCompare)
        saw(path)
    }

    /// The page gives his text to be written: he pressed Command S, or stopped typing.
    private func save(_ path: String, text: String, version: Int, byKey: Bool) {
        var state = conflicts[path] ?? FileConflict()
        // The page knows of his typing before the app does.
        if !state.dirty { _ = state.take(.typed) }
        let effects = state.take(.saveAsked(byKey: byKey))
        conflicts[path] = state
        for effect in effects {
            if effect == .write { write(path, text: text, version: version) } else { run(effect, path) }
        }
    }

    /// Writes his text. Never over a change on disk that the app has not shown him yet.
    private func write(_ path: String, text: String, version: Int) {
        let known = watcher?.knownText(path)
        let isGone = !FileManager.default.fileExists(atPath: path)
        if !isGone, let known, case let .text(disk) = FileText.read(path), disk != known {
            // Someone wrote a moment ago and the system has not said so yet.
            watcher?.expect(path, text: disk)
            send(path, .diskChanged(text: disk, agent: nil))
            return
        }
        watcher?.expect(path, text: text)
        do {
            if isGone { try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
            // In place, so the file keeps its mode and its owner.
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            send(path, .saved)
            trace?.note("saved", ["path": path, "sha": StageTrace.sha(text)])
            bridge?.tell(.saved(id: path, version: version))
            seenText[path] = text
            pageText[path] = text
        } catch {
            if let known { watcher?.expect(path, text: known) }
            let words = "\((path as NSString).lastPathComponent) could not be saved: \(error.localizedDescription) Your text stays in the editor."
            writeFailures.append(words)
            notice = words
            Log.shared.error("could not write \(path): \(error)")
        }
    }

    /// When his hand was last in the editor: a key, a click or the wheel.
    private(set) var handAt = Date.distantPast
    /// When following last took the editor to another file.
    private var followedAt = Date.distantPast

    /// Whether nothing holds the front: he is not at work in the file in front, and
    /// the editor has stayed its moment with a file it followed to.
    private func frontIsFree(_ at: Date) -> Bool {
        // Never away from a file he is at work in: his next key would land elsewhere.
        if let active, dirty.contains(active) { return false }
        if at.timeIntervalSince(handAt) < Stage.Motion.hands { return false }
        return at.timeIntervalSince(followedAt) >= Stage.Motion.stay
    }

    /// Whether following may take the editor to this file now. It stays with one file
    /// for a moment, so several agents that write at once can be read. A file that can
    /// not come now waits in line and comes when its turn is, never dropped.
    private func mayGo(to path: String, at: Date) -> Bool {
        if path == active { return true }
        if waiting.isEmpty, frontIsFree(at) {
            followedAt = at
            return true
        }
        if !waiting.contains(path) {
            waiting.append(path)
            // A burst of many files is not paraded one by one: the newest few are shown,
            // the others count as passed and leave like tabs that were seen.
            while waiting.count > Stage.lineMost {
                let passed = waiting.removeFirst()
                shown.insert(passed)
                lingers(passed)
            }
        }
        wake()
        return false
    }

    /// Wakes when the front may be free again.
    private var turn: Task<Void, Never>?

    private func wake() {
        guard turn == nil else { return }
        let now = Date()
        let free = max(handAt.addingTimeInterval(Stage.Motion.hands), followedAt.addingTimeInterval(Stage.Motion.stay))
        let wait = max(Stage.Motion.quick, free.timeIntervalSince(now))
        turn = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.turn = nil
            self.advance()
        }
    }

    /// The next file in line comes to the front, where the front is free now.
    private func advance() {
        waiting.removeAll { queued in queued == active || !tabs.contains { $0.id == queued } }
        guard let path = waiting.first else { return }
        guard follow != .off, !followPaused else { return }
        guard frontIsFree(Date()) else { return wake() }
        waiting.removeFirst()
        followedAt = Date()
        select(path, focus: false, his: false, follow: true)
        trace?.note("followed", ["path": path, "later": true])
        if !waiting.isEmpty { wake() }
    }

    /// Whether the editor goes to where this pane wrote.
    func follows(_ pane: String?) -> Bool {
        guard !followPaused, let pane else { return false }
        switch follow {
        case .off: return false
        case .any: return true
        case let .agent(only): return only == pane
        }
    }

    /// Command Shift F, and the eye: following goes on, or is switched off.
    func toggleFollow() {
        if follow == .off || followPaused {
            if follow == .off { follow = .any }
            followPaused = false
            bridge?.tell(.follow(true))
            advance()
        } else {
            follow = .off
            bridge?.tell(.follow(false))
        }
    }

    /// The eye of one agent: only it is followed, or everyone again.
    func followOnly(_ pane: String) {
        follow = follow == .agent(pane) && !followPaused ? .any : .agent(pane)
        followPaused = false
        bridge?.tell(.follow(true))
    }

    /// Goes to where an agent wrote last. False where it has not written here.
    @discardableResult
    func jump(to pane: String) -> Bool {
        guard let edit = lastEdit[pane], FileManager.default.fileExists(atPath: edit.path) else { return false }
        open(edit.path, line: edit.line)
        return true
    }

    /// One batch of what changed on disk. What is open is put into the editor in
    /// hunks, at once. The tree is read again once, a moment later.
    func take(_ batch: DiskBatch) {
        // Kept for a moment: who made a new file may be said only after it was seen.
        born = born.filter { batch.heard.timeIntervalSince($0.value) < Stage.Motion.hands }
        for path in batch.created { born[path] = batch.heard }
        for line in batch.skipped { Log.shared.info("not watched: \(line)") }
        if !batch.folders.isEmpty {
            staleFolders.formUnion(batch.folders)
            if treeRefresh == nil {
                // Read a moment after the first change, once for all that came in it. A
                // file that is saved through a temporary one never shows that one.
                treeRefresh = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(Stage.Motion.quick * 1000)))
                    guard let self else { return }
                    self.treeRefresh = nil
                    let folders = self.staleFolders
                    self.staleFolders = []
                    if !folders.isEmpty { self.tree.refresh(folders) }
                }
            }
        }
        let moved = renamed(in: batch)
        if !batch.changes.isEmpty || !batch.folders.isEmpty { refreshGit() }
        // One or two files at once are an agent's write. Many at once are a checkout
        // or a formatter, which nobody is presumed to have written.
        let few = batch.changes.count <= 2
        for change in batch.changes where moved[change.path] == nil && !moved.values.contains(change.path) { take(change, few: few) }
        lanesHeard(batch)
    }

    /// A file that went and one that came with the same text in the same moment: it
    /// was renamed. Its tab moves to the new name, with no question. Old path to new.
    private func renamed(in batch: DiskBatch) -> [String: String] {
        let gone = batch.changes.filter { change in
            change.kind == .gone && !dirty.contains(change.path) && tabs.contains { $0.id == change.path && $0.body == .text }
        }
        guard !gone.isEmpty else { return [:] }
        var moved: [String: String] = [:]
        let came = batch.changes.filter { change in change.kind == .touched && !tabs.contains { $0.id == change.path } }
        for old in gone {
            guard let text = pageText[old.path] ?? watcher?.knownText(old.path) else { continue }
            guard let new = came.first(where: { change in
                !moved.values.contains(change.path) && { if case let .text(found) = FileText.read(change.path) { return found == text } else { return false } }()
            }) else { continue }
            moved[old.path] = new.path
            let wasFront = active == old.path, agents = arrived.contains(old.path), pane = writer[old.path]
            let at = tabs.firstIndex { $0.id == old.path }
            trace?.note("renamed", ["path": old.path, "to": new.path])
            if let pane = writer[old.path] {
                live.changed[pane]?.removeAll { $0.path == old.path }
                record(pane, new.path, .renamed, before: nil, at: new.at, from: old.path)
            }
            close(old.path, next: wasFront ? nil : active)
            if agents, let pane {
                _ = who.changed(new.path, at: new.at)
                open(new.path, line: nil, focus: false, arrival: Arrival(agent: called(pane), before: text, heard: new.at), front: wasFront)
                writer[new.path] = pane
            } else {
                open(new.path, line: nil, focus: false, arrival: nil, front: wasFront)
            }
            // It stands where the old name stood.
            if let at, let now = tabs.firstIndex(where: { $0.id == new.path }), at < tabs.count, now != at {
                tabs.insert(tabs.remove(at: now), at: at)
            }
            if unseen[old.path] != nil { unseen[old.path] = nil }
        }
        return moved
    }

    /// The agent that is taken to have written a change before its report is there:
    /// the only one that works now. Its report confirms it a moment later, or names
    /// another.
    private func presumed(_ few: Bool) -> String? {
        guard few else { return nil }
        let at = workers()
        return at.count == 1 ? at[0] : nil
    }
    /// Changes that were taken as an agent's before its report came: which pane, and where.
    private var presumedEdits: [Int: (pane: String, edit: Edit)] = [:]

    private func take(_ change: DiskChange, few: Bool = false) {
        let path = change.path
        let isOpen = tabs.contains { $0.id == path && $0.body == .text }
        switch change.kind {
        case .gone:
            if unseen[path] != nil { unseen[path] = nil }
            // The agent that wrote it, or the only one at work, is taken to have removed it.
            if let pane = writer[path] ?? presumed(few) { record(pane, path, .removed, before: pageText[path] ?? offText[path], at: change.at) }
            if let at = tabs.firstIndex(where: { $0.id == path }) {
                // A tab the agents opened goes quietly with its file. The question is
                // only for a tab of his own, or one with his text in it.
                if arrived.contains(path), !dirty.contains(path), conflicts[path] == nil {
                    trace?.note("left", ["path": path, "gone": true])
                    var next: String?
                    if active == path { next = waiting.first ?? cameFrom }
                    return close(path, next: next)
                }
                tabs[at].gone = true
            }
            if isOpen { send(path, .diskDeleted) }
        case let .refused(why):
            if isOpen, path == active { notice = "\((path as NSString).lastPathComponent) changed on disk and can not be shown any more. \(why)" }
        case .touched:
            let found = who.changed(path, at: change.at)
            let edit = Edit(path: path, line: 1, at: change.at)
            remember(path, watcher?.knownText(path))
            // A file that is gone again already was a temporary one of a save.
            let pane = found.pane ?? (FileManager.default.fileExists(atPath: path) ? presumed(few) : nil)
            if found.pane == nil, let pane { presumedEdits[found.id] = (pane, edit) }
            if let pane {
                if path != active { unseen[path, default: 0] += 1 }
                wrote(pane, edit)
            } else {
                unclaimed[found.id] = edit
            }
        case let .text(new, diff):
            if let at = tabs.firstIndex(where: { $0.id == path }), tabs[at].gone { tabs[at].gone = false }
            var found = who.changed(path, at: change.at)
            let edit = Edit(path: path, line: diff.lastLine ?? 1, at: change.at)
            if found.pane == nil, let pane = presumed(few) {
                presumedEdits[found.id] = (pane, edit)
                found.pane = pane
            }
            let name = found.pane.map { called($0) }
            if found.pane == nil { unclaimed[found.id] = edit }
            if let pane = found.pane { writer[path] = pane }
            guard isOpen else {
                let before = offText[path]
                remember(path, new)
                if path != active, found.pane != nil { unseen[path, default: 0] += 1 }
                if let pane = found.pane {
                    wrote(pane, edit, before: before)
                } else if let before, beforeUnclaimed[path].map({ change.at.timeIntervalSince($0.at) > Attributor.window }) ?? true {
                    beforeUnclaimed[path] = (before, change.at)
                }
                return
            }
            lingers(path, since: change.at)
            let follows = follows(found.pane) && mayGo(to: path, at: change.at)
            if follows, active != path { select(path, focus: false, his: false) }
            if follows { trace?.note("followed", ["path": path, "agent": name ?? "", "line": edit.line, "ms": Date().timeIntervalSince(change.at) * 1000]) }
            if path != active, found.pane != nil { unseen[path, default: 0] += 1 }
            if let pane = found.pane {
                lastEdit[pane] = edit
                record(pane, path, .wrote, before: pageText[path], at: change.at)
            }
            // Over his unsaved text nothing is written: the change waits, and the bar is up.
            var state = conflicts[path] ?? FileConflict()
            let effects = state.take(.diskChanged(text: new, agent: name))
            if state != conflicts[path] { conflicts[path] = state == FileConflict() ? nil : state }
            if effects.isEmpty { trace?.note("held", ["path": path, "agent": name ?? "", "sha": StageTrace.sha(new)]) }
            for effect in effects {
                guard case .apply = effect else {
                    run(effect, path)
                    continue
                }
                if path == active {
                    put(path, new, diff, agent: name, follow: follows, heard: change.at)
                } else {
                    // Not in front: it is marked now, and gets what changed when it is shown.
                    behind[path] = (new, name)
                    Self.onScreen?(path, Date().timeIntervalSince(change.at))
                    trace?.note("marked", ["path": path, "agent": name ?? "", "ms": Date().timeIntervalSince(change.at) * 1000])
                }
            }
        }
        if unclaimed.count > 200 { unclaimed = unclaimed.filter { change.at.timeIntervalSince($0.value.at) < Attributor.window } }
        if presumedEdits.count > 200 { presumedEdits = presumedEdits.filter { change.at.timeIntervalSince($0.value.edit.at) < Attributor.window } }
    }

    /// Puts a change into the editor's text. His unsaved text is never written over:
    /// there the change waits for him.
    private func put(_ path: String, _ new: String, _ diff: LineDiff.Result, agent: String?, follow: Bool, heard: Date) {
        guard let bridge else { return }
        pageText[path] = new
        let whole = diff.whole || diff.endsChanged
        let command: EditorCommand = whole
            ? .replace(id: path, text: new)
            : .apply(id: path, edits: diff.edits, base: diff.base, agent: agent, follow: follow, animate: path == active)
        let told = Date()
        bridge.tell(command) { [weak self] reply in
            guard let self else { return }
            if reply.ok {
                self.drawn += 1
                self.renewWhenQuiet()
                Self.onScreen?(path, Date().timeIntervalSince(heard))
                self.trace?.note("applied", ["path": path, "agent": agent ?? "", "ms": Date().timeIntervalSince(heard) * 1000, "sha": StageTrace.sha(new), "line": diff.lastLine ?? 0, "page": Date().timeIntervalSince(told) * 1000, "own": reply.values["ms"] as? Double ?? -1, "before": told.timeIntervalSince(heard) * 1000])
                return
            }
            switch reply.reason {
            case "dirty": self.hold(path, new, agent)
            case "stale":
                // The hunks did not fit what the page holds. It takes the text whole.
                bridge.tell(.replace(id: path, text: new)) { [weak self] again in
                    if again.reason == "dirty" { self?.hold(path, new, agent) }
                }
            default: break
            }
        }
    }

    /// The page had his typing before the app knew of it, and refused the change. It waits.
    private func hold(_ path: String, _ text: String, _ agent: String?) {
        trace?.note("held", ["path": path, "agent": agent ?? "", "sha": StageTrace.sha(text)])
        send(path, .typed)
        send(path, .diskChanged(text: text, agent: agent))
    }

    /// The files that were made in the last seconds, and when that was seen.
    private var born: [String: Date] = [:]

    /// For the tests of smoothness: a change is on screen, so long after it was heard.
    nonisolated(unsafe) static var onScreen: ((String, TimeInterval) -> Void)?

    /// An agent wrote this. The editor goes there where it follows that agent.
    /// The file has no tab, or one that is still being read: it gets one, in front
    /// where the editor may go there now, else behind what is in front.
    private func wrote(_ pane: String, _ edit: Edit, before: String? = nil) {
        lastEdit[pane] = edit
        writer[edit.path] = pane
        let isNew = born[edit.path] != nil || live.git[edit.path] == .untracked || live.git[edit.path] == .added
        record(pane, edit.path, isNew ? .made : .wrote, before: before ?? beforeUnclaimed[edit.path]?.text, at: edit.at)
        let name = called(pane)
        trace?.note("wrote", ["path": edit.path, "agent": name])
        let waited = beforeUnclaimed.removeValue(forKey: edit.path)
        guard follows(pane) else { return }
        let front = mayGo(to: edit.path, at: edit.at)
        if tabs.contains(where: { $0.id == edit.path }) {
            lingers(edit.path, since: edit.at)
            if front, active != edit.path { select(edit.path, focus: false, his: false) }
            return
        }
        let known = before ?? waited.flatMap { edit.at.timeIntervalSince($0.at) <= Attributor.window ? $0.text : nil }
        open(edit.path, line: edit.line, focus: false, arrival: Arrival(agent: name, before: known, heard: edit.at), front: front)
        trace?.note("followed", ["path": edit.path, "agent": name, "line": edit.line, "ms": Date().timeIntervalSince(edit.at) * 1000, "opened": true, "front": front])
    }

    /// New entries of the runtime's journal. A change that was seen before its agent
    /// said so gets its name now.
    func heard(_ entries: [JournalEntry]) {
        for entry in entries { if let name = entry.name, !name.isEmpty { names[entry.paneID] = name } }
        for claim in who.take(entries) {
            if let taken = presumedEdits.removeValue(forKey: claim.change) {
                // The report names the agent that was presumed, or another one.
                guard taken.pane != claim.pane else { continue }
                writer[taken.edit.path] = claim.pane
                lastEdit[claim.pane] = taken.edit
                bridge?.tell(.flag(id: taken.edit.path, line: taken.edit.line, name: called(claim.pane)))
                trace?.note("named", ["path": taken.edit.path, "agent": called(claim.pane), "line": taken.edit.line, "renamed": true])
                continue
            }
            guard let edit = unclaimed.removeValue(forKey: claim.change) else { continue }
            writer[edit.path] = claim.pane
            if isOpenText(edit.path) { record(claim.pane, edit.path, .wrote, before: nil, at: edit.at) }
            // It is an agent's change now, and counts as one he has not looked at.
            if edit.path != active { unseen[edit.path, default: 0] += 1 }
            let isOpen = tabs.contains { $0.id == edit.path && $0.body == .text }
            let follows = follows(claim.pane) && (!isOpen || mayGo(to: edit.path, at: edit.at))
            if isOpen {
                if behind[edit.path] != nil, behind[edit.path]?.agent == nil { behind[edit.path]?.agent = called(claim.pane) }
                if var state = conflicts[edit.path], state.incoming != nil {
                    state.named(called(claim.pane))
                    conflicts[edit.path] = state
                }
                lastEdit[claim.pane] = edit
                if follows, active != edit.path { select(edit.path, focus: false, his: false) }
                // A change that waits over his text is not in the editor: no flag points at a line of his.
                if conflicts[edit.path]?.incoming == nil { bridge?.tell(.flag(id: edit.path, line: edit.line, name: called(claim.pane), follow: follows)) }
                trace?.note("named", ["path": edit.path, "agent": called(claim.pane), "line": edit.line])
            } else {
                wrote(claim.pane, edit)
            }
        }
    }

    private func isOpenText(_ path: String) -> Bool { tabs.contains { $0.id == path && $0.body == .text } }

    private func reopen(_ path: String, show: Bool) {
        Task { [weak self] in
            let read = await Task.detached { FileText.read(path) }.value
            guard let self, case let .text(text) = read else { return }
            self.bridge?.tell(.open(id: path, path: path, text: text, show: show))
        }
    }

    // MARK: Find in files

    @Published var searchShown = false
    @Published private(set) var hits: [TextSearch.Hit] = []
    /// Whether an answer to the newest query is still on its way.
    @Published private(set) var searching = false
    private var searchTask: Task<Void, Never>?

    func showSearch() {
        quickOpenShown = false
        searchShown = true
        refreshIndex()
    }

    /// Looks for a text in the project's files. Only the newest query's answer is taken.
    func search(_ query: String) {
        searchTask?.cancel()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            hits = []
            searching = false
            return
        }
        searching = true
        let root = project.root.path, files = index
        searchTask = Task { [weak self] in
            // A moment after the last key, so each letter does not start a search.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { TextSearch.search(query, root: root, files: files) }.value
            guard let self, !Task.isCancelled else { return }
            self.hits = found
            self.searching = false
        }
    }

    func open(_ hit: TextSearch.Hit) {
        searchShown = false
        open(project.root.appendingPathComponent(hit.path).path, line: hit.line)
    }

    // MARK: Quick open

    func showQuickOpen() {
        searchShown = false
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

    func show(unseen: [String: Int] = [:], lastEdit: [String: Edit] = [:], follow: Follow = .any, paused: Bool = false) {
        self.unseen = unseen
        self.lastEdit = lastEdit
        self.follow = follow
        followPaused = paused
    }

    func show(tabs: [StageTab], active: String?, dirty: Set<String> = [], editor: EditorPhase = .ready, index: [String] = []) {
        self.tabs = tabs
        self.active = active
        self.dirty = dirty
        self.editor = editor
        self.index = index
    }
}
