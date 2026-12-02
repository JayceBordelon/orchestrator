import AppKit
import OrchestratorCore
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case orchestrator, memories, instructions, skills, usage, sessions, appearance
    var id: String { rawValue }

    var title: String {
        switch self {
        case .orchestrator: "Orchestrator"
        case .memories: "Memories"
        case .instructions: "Instructions"
        case .skills: "Skills and hooks"
        case .usage: "Usage"
        case .sessions: "Sessions"
        case .appearance: "Appearance"
        }
    }

    /// What to find there, nil where everything is in sight.
    var find: String? {
        switch self {
        case .memories: "Find a memory"
        case .skills: "Find a skill, plugin or hook"
        case .sessions: "Find what was said"
        default: nil
        }
    }

    /// By what it is called, also the way one would say it.
    static func named(_ name: String) -> SettingsPage? {
        switch name.lowercased() {
        case "memory": .memories
        case "rules", "permissions": .orchestrator
        case "hooks", "plugins", "skills and hooks": .skills
        case "look", "text": .appearance
        default: SettingsPage(rawValue: name.lowercased())
        }
    }
}

struct UsageRow: Equatable, Identifiable {
    var id: String
    var name: String
    /// Nil when its files say nothing.
    var usage: SessionUsage?
}

struct InstructionGroup: Equatable, Identifiable {
    var title: String
    var files: [Instruction]
    var id: String { title }
}

/// A text that is being changed, over what was read.
struct SettingsEditor: Equatable {
    /// Where it goes. A new memory has only its folder.
    var url: URL
    var isNew = false
    /// What is in the file, nil when there is none.
    var base: String?
    var masked: Masked
    var text: String
    /// What someone else made of it since.
    var theirs: String?
    /// What was written here, after going on from what someone else made.
    var mine: String?
    var problem: String?
    var isChanged: Bool { text != masked.shown }
}

/// Pages that read and change what Claude Code keeps on this Mac.
@MainActor
final class SettingsModel: ObservableObject {
    let app: AppModel
    let home: ClaudeHome
    let files: SafeFiles

    @Published var page = SettingsPage.orchestrator
    @Published var query = "" { didSet { if query != oldValue { queryChanged() } } }
    @Published var selected: String?
    /// The one that shows all it has.
    @Published var opened: String?
    @Published private(set) var editor: SettingsEditor?
    /// What was written and not saved, by file, for as long as the app runs.
    private(set) var drafts: [URL: SettingsEditor] = [:]
    @Published var notice: Notice? { didSet { if let notice, !notice.changes.isEmpty { lastChanges = notice.changes } } }
    /// Can be taken back after its notice is gone too.
    private var lastChanges: [FileChange] = []
    @Published var findFocus = 0

    @Published var memories = MemoryFolder(url: URL(fileURLWithPath: "/nonexistent"))
    /// The folders there are, the orchestrator's first.
    @Published var memoryFolders: [URL] = []
    @Published var memoryPlaces: [URL: String] = [:]
    @Published var memoryFolder: URL?
    @Published var instructions: [InstructionGroup] = []
    @Published var rules: [Instruction] = []
    @Published var extensions = Extensions()
    @Published var usage: [UsageRow] = []
    @Published var sessions: [SessionInfo] = []
    @Published var matches: [SessionMatch] = []
    @Published private(set) var isReading: Set<SettingsPage> = []
    @Published private(set) var isSearching = false
    /// Read at least once.
    private(set) var wasRead: Set<SettingsPage> = []

    struct Notice: Equatable {
        var text: String
        /// What can be taken back.
        var changes: [FileChange] = []
        /// A sentence for the orchestrator about it.
        var tell: String?
    }

    private var readings: [SettingsPage: Task<Void, Never>] = [:]
    private var searching: Task<Void, Never>?

    init(app: AppModel, home: ClaudeHome, files: SafeFiles) {
        self.app = app
        self.home = home
        self.files = files
    }

    /// For this run of the app. A test run has a copy or nothing.
    convenience init(app: AppModel) {
        let environment = ProcessInfo.processInfo.environment
        let home = ClaudeHome.forThisRun(
            environment: environment, isTest: TestRun.isOn, home: FileManager.default.homeDirectoryForCurrentUser)
        let testRun = bundledTestDirectory ?? environment["ORCHESTRATOR_RT_DESKTOP_DIR"]
        let backups = MessageFile.directory(testRun: testRun).appendingPathComponent("backups")
        self.init(app: app, home: home, files: SafeFiles(backups: backups, mayWrite: home.home.path != "/nonexistent"))
    }

    // MARK: Where one is

    func show(_ page: SettingsPage, item: String? = nil) {
        if self.page != page {
            keepDraft()
            self.page = page
            query = ""
            selected = nil
            opened = nil
            notice = nil
        }
        read(page)
        guard let item, !item.isEmpty else { return }
        keepDraft()
        Task {
            await readings[page]?.value
            reveal(item)
        }
    }

    /// Once what is on the page was read. False when it is not there.
    func lead(to item: String, on page: SettingsPage) async -> Bool {
        await readings[page]?.value
        guard self.page == page else { return false }
        return reveal(item)
    }

    /// Leads to what is called so, or finds it.
    @discardableResult
    func reveal(_ item: String) -> Bool {
        let wanted = item.lowercased()
        func fits(_ text: String) -> Bool { text.lowercased() == wanted }
        let found: String? = switch page {
        case .memories: memories.memories.first { fits($0.slug) || fits($0.name) || fits($0.id) }?.id
        case .skills:
            extensions.skills.first { fits($0.name) }?.id ?? extensions.plugins.first { fits($0.name) || fits($0.id) }?.id
        case .sessions: sessions.first { fits($0.id) || fits($0.title) }?.id
        case .usage: usage.first { fits($0.name) }?.id
        case .orchestrator: rules.first { fits($0.url.lastPathComponent) }?.id
        case .instructions: instructions.flatMap(\.files).first { fits($0.url.path) || fits(home.short($0.url)) }?.id
        case .appearance: nil
        }
        if let found {
            query = ""
            selected = found
            if page != .usage { opened = found }
        } else if page.find != nil {
            query = item
        }
        return found != nil
    }

    func turn(_ step: Int) {
        let all = SettingsPage.allCases
        guard let at = all.firstIndex(of: page) else { return }
        show(all[(at + step + all.count) % all.count])
    }

    // MARK: Read

    /// Everything that is shown comes from disk, never from memory of it.
    func read(_ page: SettingsPage? = nil) {
        let page = page ?? self.page
        if page == .orchestrator { Task { await app.readAwake() } }
        readings[page]?.cancel()
        isReading.insert(page)
        readings[page] = Task { [weak self] in
            await self?.load(page)
            guard !Task.isCancelled, let self else { return }
            self.isReading.remove(page)
            self.wasRead.insert(page)
        }
    }

    private func detached<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let task = Task.detached(priority: .userInitiated, operation: work)
        let found = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return Task.isCancelled ? nil : found
    }

    private var masterCwd: String { app.store.master?.cwd ?? home.home.path }

    private func load(_ page: SettingsPage) async {
        let home = home, cwd = masterCwd
        switch page {
        case .orchestrator:
            let session = app.store.master.flatMap { app.store.sessions[$0.paneID] }
            guard let found = await detached({
                (home.orchestratorRules(), home.readExtensions(),
                    session.flatMap { Transcript.file($0, in: home, cwd: cwd) }.flatMap { Transcript.usage($0) })
            }) else { return }
            rules = found.0
            extensions = found.1
            master = found.2
        case .memories:
            let chosen = memoryFolder
            guard let found = await detached({ () -> (MemoryFolder, [URL], [URL: String]) in
                let own = home.memoryFolder(cwd)
                let all = [own] + home.memoryFolders().filter { $0.path != own.path }
                let folder = chosen.flatMap { all.contains($0) ? $0 : nil } ?? own
                return (MemoryFolder.read(folder), all, Dictionary(all.map { ($0, home.projectPlace($0)) }, uniquingKeysWith: { a, _ in a }))
            }) else { return }
            memories = found.0
            memoryFolders = found.1
            memoryPlaces = found.2
        case .instructions:
            let places = [cwd] + app.store.rows.compactMap(\.cwd)
            guard let found = await detached({ () -> [InstructionGroup] in
                var groups = [InstructionGroup(title: "Every session", files: home.sharedInstructions())]
                var seen = Set<String>()
                for place in places where seen.insert(place).inserted {
                    let files = home.instructions(place).filter { file in !groups.contains { $0.files.contains { $0.url == file.url } } }
                    if !files.isEmpty { groups.append(InstructionGroup(title: home.short(URL(fileURLWithPath: place)), files: files)) }
                }
                return groups
            }) else { return }
            instructions = found
        case .skills:
            guard let found = await detached({ home.readExtensions() }) else { return }
            extensions = found
        case .usage:
            let store = app.store
            let panes = [store.master.map { ($0.paneID, "Orchestrator", $0.cwd) }].compactMap { $0 }
                + store.rows.map { ($0.id, $0.name, $0.cwd) }
            let sessions = store.sessions
            // The names are there at once, long files take a moment.
            usage = panes.map { pane in UsageRow(id: pane.0, name: pane.1, usage: usage.first { $0.id == pane.0 }?.usage) }
            for pane in panes {
                guard let session = sessions[pane.0] else { continue }
                let found = await detached { Transcript.file(session, in: home, cwd: pane.2).flatMap { Transcript.usage($0) } }
                guard let found else { if Task.isCancelled { return }; continue }
                if let index = usage.firstIndex(where: { $0.id == pane.0 }) { usage[index].usage = found }
            }
        case .sessions:
            guard let found = await detached({ Transcript.sessions(home.project(cwd)) }) else { return }
            sessions = found
            search()
        case .appearance: break
        }
    }

    /// What the orchestrator runs with, from its own file.
    @Published var master: SessionUsage?

    private func queryChanged() {
        selected = nil
        opened = nil
        if page == .sessions { search() }
    }

    private func search() {
        searching?.cancel()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard page == .sessions, needle.count > 1 else {
            matches = []
            isSearching = false
            return
        }
        isSearching = true
        let sessions = sessions
        searching = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let found = await detached({ Transcript.search(sessions, needle) }) else { return }
            matches = found
            isSearching = false
        }
    }

    // MARK: What is shown

    private func fits(_ texts: String...) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let all = texts.joined(separator: " ").lowercased()
        return words.allSatisfy { all.contains($0) }
    }

    @Published var memoryType: String?
    var memoryTypes: [String] { Array(Set(memories.memories.map(\.type)).subtracting([""])).sorted() }
    var shownMemories: [Memory] {
        memories.memories.filter { (memoryType == nil || $0.type == memoryType) && fits($0.name, $0.slug, $0.summary, $0.type, $0.body) }
    }
    var shownSkills: [SkillInfo] { extensions.skills.filter { fits($0.name, $0.summary) } }
    var shownPlugins: [PluginInfo] { extensions.plugins.filter { fits($0.id, $0.summary) } }
    var shownHooks: [HookInfo] { extensions.hooks.filter { fits($0.event, $0.matcher, $0.command) } }
    var shownSessions: [SessionInfo] {
        let found = Set(matches.map(\.session))
        return sessions.filter { query.trimmingCharacters(in: .whitespaces).count < 2 || found.contains($0.id) || fits($0.title) }
    }

    /// What the arrows go through, from the top.
    var items: [String] {
        switch page {
        case .orchestrator:
            (app.bypass == nil ? [] : ["bypass"]) + (app.awake.map { ["awake"] + AwakeChoice.switches($0).map(\.title) } ?? []) + rules.map(\.id)
        case .memories: shownMemories.map(\.id)
        case .instructions: instructions.flatMap(\.files).map(\.id)
        case .skills:
            shownSkills.map(\.id) + shownPlugins.map(\.id) + (shownHooks.isEmpty && extensions.hooksRun ? [] : ["hooks"])
        case .usage: []
        case .sessions: shownSessions.map(\.id)
        case .appearance: ["text"] + Look.allCases.map(\.rawValue)
        }
    }

    // MARK: Look

    enum Look: String, CaseIterable {
        case lights, badge, asks

        var title: String {
            switch self {
            case .lights: "Light between agents"
            case .badge: "Number of agents that need you in the Dock"
            case .asks: "Ask before quitting"
            }
        }
    }

    func isOn(_ look: Look) -> Bool {
        switch look {
        case .lights: Preferences.lights
        case .badge: Preferences.badge
        case .asks: !Preferences.defaults.bool(forKey: "quitWithoutAsking")
        }
    }

    func set(_ look: Look, _ on: Bool) {
        objectWillChange.send()
        switch look {
        case .lights: Preferences.lights = on
        case .badge: Preferences.badge = on
        case .asks: Preferences.defaults.set(!on, forKey: "quitWithoutAsking")
        }
        NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil)
    }

    func setText(_ scale: CGFloat) {
        objectWillChange.send()
        Preferences.textScale = (scale * 10).rounded() / 10
        NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil)
    }

    // MARK: Keys

    /// Left and right: the size of the text, or the memories of another project.
    func sideways(_ step: Int) -> Bool {
        if page == .orchestrator, selected == "awake" {
            turnAwake(step)
            return true
        }
        if page == .appearance, selected == "text" {
            setText(Preferences.textScale + CGFloat(step) * 0.1)
            return true
        }
        guard page == .memories, memoryFolders.count > 1, let at = memoryFolders.firstIndex(of: memories.url) else { return false }
        choose(memoryFolders[(at + step + memoryFolders.count) % memoryFolders.count])
        return true
    }

    func choose(_ folder: URL) {
        memoryFolder = folder
        memoryType = nil
        opened = nil
        selected = nil
        read()
    }

    func move(_ step: Int) {
        let items = items
        guard !items.isEmpty else { return }
        if let selected, let at = items.firstIndex(of: selected) {
            self.selected = items[min(max(at + step, 0), items.count - 1)]
        } else {
            selected = step > 0 ? items.first : items.last
        }
    }

    /// To the mode beside the one that is set.
    func turnAwake(_ step: Int) {
        guard let awake = app.awake else { return }
        let all: [Awake.Mode] = [.whileWorking, .always, .off]
        let at = awake.mode.flatMap(all.firstIndex) ?? 0
        app.setAwake(AwakeChoice.Change.mode(all[(at + step + all.count) % all.count]).params(now: Date()))
    }

    /// What a click does too.
    func activate(_ id: String) {
        selected = id
        if id == "bypass", let bypass = app.bypass { return app.setBypass(bypass != .on) }
        if let awake = app.awake, page == .orchestrator {
            if id == "awake" { return turnAwake(1) }
            if let choice = AwakeChoice.switches(awake).first(where: { $0.title == id }) {
                return app.setAwake(choice.change.params(now: Date()))
            }
        }
        if id == "hooks" { return setHooks(!extensions.hooksRun) }
        switch page {
        case .memories, .sessions: opened = opened == id ? nil : id
        case .orchestrator, .instructions: edit(URL(fileURLWithPath: id))
        case .skills:
            if let skill = extensions.skills.first(where: { $0.id == id }) { setSkill(skill, !skill.isOn) }
            if let plugin = extensions.plugins.first(where: { $0.id == id }) { setPlugin(plugin, !plugin.isOn) }
        case .appearance: if let look = Look(rawValue: id) { set(look, !isOn(look)) }
        case .usage: break
        }
    }

    /// Closes the innermost thing. False when only the window is left.
    func back() -> Bool {
        if editor != nil {
            closeEditor()
        } else if opened != nil {
            opened = nil
        } else if !query.isEmpty {
            query = ""
        } else {
            return false
        }
        return true
    }

    func takeBack() {
        guard !lastChanges.isEmpty else { return }
        let changes = lastChanges
        lastChanges = []
        do {
            for change in changes.reversed() { try files.undo(change) }
            notice = Notice(text: "Taken back.")
        } catch {
            notice = Notice(text: "It was changed again since, so it stays as it is now.")
        }
        read()
    }

    // MARK: Change

    func edit(_ url: URL) {
        keepDraft()
        switch SafeFiles.read(url) {
        case let .text(text): open(url, text)
        case .missing: open(url, nil)
        case let .tooLarge(size): notice = Notice(text: "It is \(size / 1024) KB, too large to edit here.")
        case let .unreadable(why): notice = Notice(text: why)
        }
    }

    private func open(_ url: URL, _ base: String?) {
        if var draft = drafts[url], !draft.isNew {
            if draft.base != base { draft.theirs = Masked.text(base ?? "") }
            editor = draft
        } else {
            let masked = Masked(base ?? "")
            editor = SettingsEditor(url: url, base: base, masked: masked, text: masked.shown)
        }
    }

    func newMemory() {
        guard page == .memories else { return }
        let url = memories.url
        keepDraft()
        editor = drafts[url] ?? SettingsEditor(
            url: url, isNew: true, base: nil, masked: Masked(MemoryFolder.template), text: MemoryFolder.template)
    }

    func type(_ text: String) {
        guard editor != nil, editor?.text != text else { return }
        editor?.text = text
        editor?.problem = nil
    }

    private func keepDraft() {
        guard let now = editor else { return }
        drafts[now.url] = now.isChanged ? now : nil
        editor = nil
    }

    func closeEditor() { keepDraft() }

    /// Back to what is in the file.
    func discard() {
        guard let now = editor else { return }
        drafts[now.url] = nil
        editor = nil
    }

    func save() {
        guard var now = editor else { return }
        let text = now.masked.restore(now.text)
        do {
            let changes: [FileChange]
            if now.isNew {
                try FileManager.default.createDirectory(at: now.url, withIntermediateDirectories: true)
                changes = try files.write(try MemoryFolder.making(text, in: now.url))
            } else {
                if page == .memories, let problem = MemoryFolder.problem(text) { throw SafeFileError.refused(problem) }
                changes = [try files.write(now.url, text, over: now.base)]
            }
            drafts[now.url] = nil
            editor = nil
            let file = changes[0].url
            notice = Notice(text: "Saved. Sessions read it when they start.", changes: changes, tell: tell(file, "changed"))
            if page == .memories { selected = file.lastPathComponent }
            read()
        } catch let SafeFileError.changed(content) {
            if now.isNew {
                now.problem = "A memory of this name is there already, or the index was changed just now."
            } else {
                now.theirs = Masked.text(content.text ?? "")
                now.problem = "It was changed by someone else since you opened it."
            }
            editor = now
        } catch {
            now.problem = Self.words(error)
            editor = now
        }
    }

    /// Goes on from what is there now. What was written here stays in sight, to
    /// be put in again.
    func takeTheirs() {
        guard let now = editor, now.theirs != nil else { return }
        drafts[now.url] = nil
        editor = nil
        edit(now.url)
        editor?.mine = now.text
    }

    func remove(_ memory: Memory) {
        guard let base = SafeFiles.read(memory.url).text else {
            notice = Notice(text: "It can not be read, so it was not deleted.")
            return
        }
        do {
            let changes = try files.write(try MemoryFolder.removing(memory.url, base: base))
            drafts[memory.url] = nil
            opened = nil
            notice = Notice(text: "Deleted \(memory.name).", changes: changes, tell: tell(memory.url, "deleted"))
        } catch {
            notice = Notice(text: Self.words(error))
        }
        read()
    }

    private func tell(_ url: URL, _ what: String) -> String {
        "I \(what) \(home.short(url))." + (what == "deleted" ? " " : " Read it again. ")
    }

    func tellOrchestrator() {
        guard let text = notice?.tell else { return }
        notice = nil
        app.putInMessage(text)
        SettingsWindow.leave()
    }

    func setSkill(_ skill: SkillInfo, _ on: Bool) { setSetting(["skillOverrides", skill.name], on ? nil : "off", skill.name, on) }
    func setPlugin(_ plugin: PluginInfo, _ on: Bool) { setSetting(["enabledPlugins", plugin.id], on, plugin.name, on) }
    func setHooks(_ on: Bool) { setSetting(["disableAllHooks"], on ? nil : true, "Hooks", on) }

    private func setSetting(_ path: [String], _ value: Any?, _ name: String, _ on: Bool) {
        do {
            let change = try files.write([try home.changingSettings(path, to: value)])
            notice = Notice(text: "\(name): \(on ? "on" : "off") from the next start of a session on.", changes: change)
        } catch {
            notice = Notice(text: Self.words(error))
        }
        extensions = home.readExtensions()
        read()
    }

    func goOn(_ session: SessionInfo) {
        app.putInMessage("Go on with the session \"\(session.title)\" (\(session.id)). ")
        SettingsWindow.leave()
    }

    func reveal(inFinder url: URL) {
        guard !TestRun.isOn else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private static func words(_ error: Error) -> String {
        switch error {
        case let SafeFileError.refused(why): why
        case SafeFileError.changed: "It was changed just now by someone else, so nothing was written. Look at it again."
        default: "It could not be written. \((error as NSError).localizedDescription)"
        }
    }

    // MARK: Fixed content for tests and pictures

    func put(editor: SettingsEditor?) { self.editor = editor }
}

/// The lines that differ between two texts.
struct LineDifference: Equatable {
    struct Line: Equatable { var isMine: Bool; var text: String }
    var lines: [Line] = []
    /// Too much to compare line by line.
    var isTooLong = false

    init(theirs: String, mine: String) {
        var a = theirs.components(separatedBy: "\n")[...], b = mine.components(separatedBy: "\n")[...]
        while let x = a.first, let y = b.first, x == y { a.removeFirst(); b.removeFirst() }
        while let x = a.last, let y = b.last, x == y { a.removeLast(); b.removeLast() }
        guard a.count * b.count <= 4_000_000 else {
            isTooLong = true
            return
        }
        let difference = Array(b).difference(from: Array(a))
        // Where each stands in the text that has it, what was there before what is mine.
        var found: [(Int, Int, Line)] = []
        for change in difference {
            switch change {
            case let .remove(at, text, _): found.append((at, 0, Line(isMine: false, text: text)))
            case let .insert(at, text, _): found.append((at, 1, Line(isMine: true, text: text)))
            }
        }
        lines = found.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        if lines.count > 400 {
            lines = []
            isTooLong = true
        }
    }
}
