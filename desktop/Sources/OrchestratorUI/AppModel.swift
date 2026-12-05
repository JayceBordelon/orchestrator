import AppKit
import OrchestratorCore
import Combine
import SwiftUI

/// What the window shows. Nothing here is known to the server.
@MainActor
public final class AppModel: ObservableObject {
    public let store: SessionStore
    public let pool: TerminalPool

    /// The agent that is shown over the orchestrator, one at most.
    @Published public private(set) var open: [String] = []
    @Published public var showsHistory = false
    @Published public var paletteShown = false
    /// Whether anyone can see the window.
    @Published public var isSeen = true {
        didSet {
            guard isSeen != oldValue else { return }
            store.isSeen = isSeen
            feed.isSeen = isSeen
        }
    }

    /// An agent opened for typing, because master can not be used.
    @Published public private(set) var emergency: String?
    @Published public var notice: String?
    @Published public var masterConnected = false

    /// The orchestrator's conversation, from its transcript.
    public let feed = ConversationFeed()
    /// Questions answered with a card, by pane, with the fingerprint of what was asked.
    @Published public internal(set) var answered: [String: String] = [:]
    /// The project the window is on, with its files and its editor. Nil is the plain
    /// conversation, as before there were projects.
    @Published var workbench: Workbench?
    /// The window's project as the runtime has it: its workspace and its own
    /// orchestrator. Nil while the window is on the home orchestrator.
    @Published var runtimeProject: OpenProject?
    var projectAttach: Task<Void, Never>?
    /// Other than the runtime's own only in tests.
    var projectOpener: ProjectOpener?
    /// Brings the window forward for a folder that was asked for from outside.
    var onOpenFromOutside: ((URL) -> Void)?
    /// The agents of this project that work in a worktree of their own, and the way
    /// between their files and the project's. Read when who works where changes.
    @Published var lanes: LaneSet = .none
    var lanesKey: [String] = []
    var lanesRead: Task<Void, Never>?
    var lanesBag: Set<AnyCancellable> = []
    /// Other than git's own only in tests.
    var checkoutsOf: @Sendable (String) -> [Checkout] = { Worktrees.read($0) }
    /// Card answers that wait in the queue, with the agent and the question they answer.
    /// One whose question ended meanwhile is not sent.
    var queuedAnswers: [String: (pane: String, question: String)] = [:]
    /// Whether the agents stand beside the conversation. Cmd 0.
    @Published public var sidebarShown = true
    /// The agent row under the pointer.
    public var hovered: String?
    /// What happened, for the menu bar item and VoiceOver.
    public var onPulse: (Pulse) -> Void = { _ in }


    // MARK: Messages, see Messages.swift

    /// The text view of the message bar, while there is one.
    weak var messageText: MessageText?
    /// What is being written. Kept on disk, so a crash loses nothing.
    var draft = "" { didSet { saveMessages(); draftChanged(); updateSlash() } }
    /// Files and pictures that go with the message, shown as chips in the entry box.
    @Published public internal(set) var attachments: [String] = [] { didSet { saveMessages(); draftChanged() } }
    /// Written while the orchestrator worked, sent in order when it is done.
    @Published public internal(set) var outbox: [String] = [] { didSet { saveMessages() } }
    var messageFile: MessageFile
    private var messageSave: Task<Void, Never>?

    /// A moment after the last key, so a fast typist is not slowed by the disk.
    private func saveMessages() {
        messageSave?.cancel()
        messageSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { self?.saveMessagesNow() }
        }
    }

    func saveMessagesNow() {
        messageSave?.cancel()
        do {
            try messageFile.save(.init(draft: Outgoing(files: attachments, text: draft).encoded, queue: outbox, sending: sending))
            if notice == Self.notKept { notice = nil }
        } catch {
            Log.shared.error("the message could not be kept on disk: \(error)")
            // Said once, it stays until a save works again.
            if notice == nil { notice = Self.notKept }
        }
    }

    static let notKept = "Your text can not be kept on disk, the disk may be full. It stays here while the app runs."
    /// Newest last.
    var sent: [String] = []
    var isSending: Bool { sending != nil }
    /// On its way. On disk before it goes, so a crash does not send it again.
    @Published var sending: String?
    /// Send now was pressed: what waits goes, then Claude Code's send-now key.
    var wantsSendNow = false
    /// Waiting messages the person removed, hidden until the host no longer lists them.
    @Published var removing: Set<String> = []
    /// When Escape was last pressed on a written message: a second press clears it.
    var escapedAt: Date?
    /// "Esc again to clear" shows, for the time of a second press.
    @Published var escapeAgain = false
    /// The `/` menu of skills and commands while a command's name is written.
    @Published var slash = SlashMenuState()
    /// The skills and commands the orchestrator offers, for the menu.
    let catalog = SlashCatalog()
    /// Sent and shown at once, until the transcript has it.
    @Published var echoes: [Echo] = []
    struct Echo: Equatable { let text: String; let at: Date }
    /// The person wants the keys in the terminal, for a menu or a picker.
    @Published public var wantsTerminal = false
    /// The height of the bar with what stands over it, and of its field.
    var onBarHeight: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onSendChange: () -> Void = {}
    /// Whether there is anything to send.
    @Published private(set) var canSend = false

    /// Whether the Mac stays awake. Nil while no runtime says it.
    @Published var awake: Awake?

    /// Counts what was asked, so an answer that is older than the last one taken, or
    /// than the last change, does not replace it.
    private var awakeAsked = 0, awakeTaken = 0

    func readAwake() async {
        awakeAsked += 1
        let asked = awakeAsked
        let now = try? await store.api.awake()
        takeAwake(now, asked: asked)
    }

    func takeAwake(_ now: Awake?, asked: Int) {
        guard asked > awakeTaken else { return }
        awakeTaken = asked
        awake = now
    }

    func nextAwakeAsk() -> Int {
        awakeAsked += 1
        return awakeAsked
    }

    func setAwake(_ change: [String: any Sendable]) {
        Task {
            do {
                let now = try await store.api.setAwake(change)
                // Newer than whatever was asked before its answer came.
                takeAwake(now, asked: nextAwakeAsk())
            } catch {
                await readAwake()
                notice = "The change was not taken. Only the installed app changes it."
            }
        }
    }

    private var socket: (location: RuntimeLocation, socket: AppSocket)?

    /// Is there for the orchestrator's `ui show`, beside the runtime it looks at.
    func listen(to location: RuntimeLocation?) {
        guard socket?.location != location else { return }
        socket?.socket.stop()
        socket = nil
        guard let location, let path = AppSocket.path(for: location) else { return }
        let api = ApiClient(location: location)
        let made = AppSocket(
            path: path, judge: { api.isOrchestrator($0) },
            show: { [weak self] ask in await self?.show(ask) ?? .refused(code: "busy", message: "The app is closing.") },
            open: { [weak self] path in await self?.openFromOutside(path) ?? .refused(code: "busy", message: "The app is closing.") },
            refused: { Log.shared.info("a page was asked for by a process that is not the orchestrator's") })
        guard made.start() else { return Log.shared.error("no socket of its own at \(path)") }
        socket = (location, made)
    }

    /// Whether something lies over the orchestrator's terminal.
    var hasSheet: Bool { searching != nil || showsHistory || openRows.last != nil }

    func draftChanged() {
        let can = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        guard can != canSend else { return }
        canSend = can
        onSendChange()
    }


    private var bag: Set<AnyCancellable> = []
    let defaults: UserDefaults

    public init(store: SessionStore, pool: TerminalPool, defaults: UserDefaults = .standard, messages: MessageFile) {
        self.store = store
        self.pool = pool
        self.defaults = defaults
        messageFile = messages
        let kept = messages.load()
        pool.configure = { [weak self] host in self?.configure(host) }
        // Nothing is sent by itself after a start. What waited is text again, for the
        // person to send to whoever is there now.
        let back = Outgoing.joined(([kept.sending].compactMap { $0 } + kept.queue + [kept.draft]).filter { !$0.isEmpty })
        draft = back.text
        attachments = back.files
        draftChanged()
        if kept.sending != nil {
            notice = "It is not certain that the first of this was sent. Look at the orchestrator before you send it again."
        } else if !kept.queue.isEmpty {
            notice = "What was queued is back here and was not sent."
        }
        store.onNewServer = { [weak self] in
            self?.takeBackQueue("The runtime was started anew")
            // Its workspaces are other ones, so the project is opened in it again.
            self?.reattachProject()
        }
        store.onMoved = { [weak self] place in
            guard let self else { return }
            self.pool.move(to: place)
            self.open = []
            self.takeBackQueue("The runtime was switched")
            self.reattachProject()
        }
        store.onSizes = { [weak pool] in pool?.sizes = $0 }
        store.$master.sink { [weak pool] in pool?.masterID = $0?.paneID }.store(in: &bag)
        // The orchestrator's terminal is never shown. It stays connected, out of sight,
        // so the person's answer to its own question reaches it as a key.
        store.$master.map { $0?.paneID }.removeDuplicates().sink { [weak pool] id in
            guard let pool, let id, pool.fixtures == nil else { return }
            DispatchQueue.main.async { _ = pool.host(id) }
        }.store(in: &bag)
        feed.follow(store)
        followLanes()
        store.$rows.sink { [weak self] rows in
            self?.prune(rows)
        }.store(in: &bag)
        store.$masterState.sink { [weak self] state in
            // After the store has it, so what follows reads the new state.
            DispatchQueue.main.async { self?.orchestratorChanged(to: state) }
        }.store(in: &bag)
        // What an agent wrote gets its name in the editor, whoever that agent works for.
        store.onEdits = { [weak self] entries in self?.workbench?.heard(entries) }
        store.onTraffic = { [weak self] entries in
            guard let self else { return }
            let failed = Set(self.store.rows.filter { $0.state == .failed }.map(\.id))
            // What the person did themselves is in History only.
            for entry in entries where Self.isShown(entry) {
                let name = self.store.rows.first { $0.id == entry.paneID }?.name
                    ?? (entry.paneID == self.store.master?.paneID ? "the orchestrator" : "an agent")
                self.passed.insert(Self.told(entry, name: name), at: 0)
            }
            // Only two are shown and History keeps them all: the rest is not held for days,
            // except what stays until it is closed by hand.
            if self.passed.count > 40 {
                let held = self.passed.filter(\.stays)
                self.passed = Array((self.passed.filter { !$0.stays }.prefix(20) + held.prefix(20)))
                    .sorted { $0.id > $1.id }
            }
            for entry in entries {
                if let pulse = Traffic.pulse(entry, master: self.store.master?.paneID, failed: failed) {
                    self.onPulse(pulse)
                }
            }
        }
    }

    private func configure(_ host: TerminalHost) {
        let pane = host.paneID
        host.toMessage = { [weak self] in self?.putInMessage($0) }
        host.imageToMessage = { [weak self] in self?.putPicture($0) }
        if pane == store.master?.paneID {
            // Its own questions and menus take keys, nothing else does.
            host.writable = { [weak self] in self?.keysGoToTerminal ?? true }
            host.keepsInput = { [weak self] in self?.wantsTerminal ?? false }
        } else {
            host.writable = { [weak self] in self?.emergency == pane && self?.masterIsOut == true }
            host.scrolls = { [weak self] in
                self?.store.rows.first { $0.id == pane }?.state != .needsYou
            }
        }
        host.onReleased = { [weak self] in self?.focusMessage() }
        host.onState = { [weak self] connected in
            if pane == self?.store.master?.paneID { self?.masterConnected = connected }
        }
        host.onEnded = { [weak self] why in
            if self?.lost[pane] != why { self?.lost[pane] = why }
        }
        host.onMismatch = { [weak self] in self?.store.reportMismatch(server: $0) }
        host.onEcho = { FrameMeter.shared.echo($0) }
        host.onNotice = { [weak self] in self?.notice = $0 }
    }

    /// Panes whose terminal is elsewhere now, and why.
    @Published public private(set) var lost: [String: String] = [:]

    public func takeBack(_ pane: String) {
        lost[pane] = nil
        pool.existing(pane)?.takeBack()
        focusMessage()
    }

    // MARK: Search

    @Published public private(set) var searching: String?
    @Published public private(set) var searchText: String?
    var searchName: String {
        guard let searching, searching != store.master?.paneID else { return "the orchestrator" }
        return store.rows.first { $0.id == searching }?.name ?? "this agent"
    }

    public func openSearch(_ pane: String) {
        showsHistory = false
        searching = pane
        searchText = nil
        Task {
            let text = try? await store.api.scrollback(pane: pane, lines: 100_000)
            guard searching == pane else { return }
            if text == nil { notice = "The scrollback could not be read." }
            searchText = text ?? ""
        }
    }

    public func closeSearch() {
        searching = nil
        searchText = nil
        focusMessage()
    }

    /// Answers master passed on since the app looked, newest first. Each stays until
    /// the person dismissed it or had it in sight for a while. History keeps it.
    @Published public private(set) var passed: [PassedAnswer] = []

    public struct PassedAnswer: Identifiable, Equatable {
        public let id: UInt64
        public let pane: String
        public let sentence: String
        /// Until it is closed by hand: it was neither the person nor the orchestrator.
        public var stays = false
        /// Nobody known did it.
        public var isForeign = false
    }

    static func isShown(_ entry: JournalEntry) -> Bool {
        switch entry.kind {
        case .answered: entry.source != .terminal && entry.source != .appStop
        // Another client of the person is nothing to say, one of nobody known is.
        case .attached: entry.source?.isForeign ?? true
        // It did not go on after all wakes, and the person is told of it once.
        case .stands: true
        default: false
        }
    }

    static func told(_ entry: JournalEntry, name: String) -> PassedAnswer {
        // Masked whole, before anything of it is cut or put into a sentence.
        var entry = entry
        entry.text = entry.text.map(Masked.seen)
        entry.by = entry.by.map(Masked.seen)
        let name = Masked.seen(name)
        switch entry.kind {
        case .attached: return attached(entry, name: name)
        case .stands:
            let what = Text.clean(entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return PassedAnswer(id: entry.seq, pane: entry.paneID, sentence: "\(name) does not go on." + (what.isEmpty ? "" : " \(what)"), stays: true)
        default: return passedAnswer(entry, name: name)
        }
    }

    private static func attached(_ entry: JournalEntry, name: String) -> PassedAnswer {
        let foreign = entry.source?.isForeign ?? true
        let what = Text.clean(entry.text ?? "attached to the terminal")
        let whole = switch what {
        case "opened the board": what
        case "took the terminal over": "took the terminal of \(name) over"
        default: "\(what) of \(name)"
        }
        var sentence = foreign ? "Something unknown \(whole)." : "You \(whole) in another client."
        if foreign { sentence += by(entry) }
        return PassedAnswer(id: entry.seq, pane: entry.paneID, sentence: sentence, stays: foreign, isForeign: foreign)
    }

    private static func by(_ entry: JournalEntry) -> String {
        let by = Text.clean(entry.by ?? "")
        guard let said = program(by) else { return " The runtime does not know who." }
        return " It came from \(said)."
    }

    /// The runtime names a process with what it descends from ("OrchestratorDes 95838 <
    /// bash 13461 < claude.exe 71050 < orchestrator 35367"). A person reads the program,
    /// and what started it where that says more, never pids or shells (UX-33).
    static func program(_ line: String) -> String? {
        let names = line.components(separatedBy: " < ").compactMap { part -> String? in
            let words = part.split(separator: " ").filter { !$0.allSatisfy(\.isNumber) && $0 != "pid" }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
        guard let first = names.first else { return nil }
        // Shells say nothing, and every pane descends from the runtime itself.
        let silent: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "login", "tmux", "screen", "env", "sudo", "nohup", "timeout", "gtimeout", "nice", "caffeinate", "xargs", "orchestrator", "build"]
        let starter = names.dropFirst()
            .first { !silent.contains(($0 as NSString).lastPathComponent.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))) }
        let program = known(first)
        guard let starter, known(starter) != program else { return program }
        return "\(program), started by \(known(starter))"
    }

    /// A process's name as a person knows the program. The kernel cuts names at 15 letters.
    static func known(_ name: String) -> String {
        let plain = (name as NSString).lastPathComponent
        let lower = plain.lowercased()
        if lower.hasPrefix("orchestratordes") { return "another \(Identity.productName) app" }
        if lower == "orchestrator" || lower == "build" { return "the \(Identity.productName.lowercased()) command" }
        if lower.hasPrefix("claude") { return "Claude Code" }
        if lower.hasPrefix("node") { return "a Node program" }
        if lower.hasPrefix("python") { return "a Python program" }
        return plain
    }

    static func passedAnswer(_ entry: JournalEntry, name: String) -> PassedAnswer {
        let parts = (entry.text ?? "").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let option = parts.first.map { Text.clean(String($0)) } ?? "?"
        let question = parts.count > 1 ? Question.detect(screen: String(parts[1])) : nil
        var sent = option
        if let question, let number = Int(option), question.options.indices.contains(number - 1) {
            sent += ", \(question.options[number - 1])"
        }
        let source = entry.source ?? .orchestrator
        var sentence = switch source {
        case .orchestrator: "The orchestrator answered \(name) with \(sent)."
        case .terminal: "You answered \(name) at the terminal with \(sent)."
        case .appStop: "\(name) was stopped by you."
        case .unknown, .other: "Something else answered for \(name) with \(sent)."
        }
        if let asked = question?.text.last(where: { !$0.isEmpty }) { sentence += " It asked: \(asked)" }
        if source.isForeign { sentence += by(entry) }
        return PassedAnswer(id: entry.seq, pane: entry.paneID, sentence: sentence, stays: source.isForeign, isForeign: source.isForeign)
    }

    /// Those that stay until they are closed. What nobody known did comes first,
    /// so nothing the orchestrator or an agent does can push it out of sight.
    var held: [PassedAnswer] { passed.filter { $0.stays && $0.isForeign } + passed.filter { $0.stays && !$0.isForeign } }

    public func dismissPassed(_ id: UInt64) { passed.removeAll { $0.id == id } }

    // MARK: When the orchestrator can not be used

    /// Whether master can not be talked to: it is gone, or asks something
    /// itself.
    public var masterIsOut: Bool { store.master == nil || store.masterState == .blocked }

    public func setEmergency(_ id: String?) {
        guard id == nil || masterIsOut else { return }
        emergency = id
        Log.shared.info("emergency: \(id ?? "off")")
    }

    public var openRows: [AgentRow] {
        open.compactMap { id in store.rows.first { $0.id == id } }
    }

    private func prune(_ rows: [AgentRow]) {
        if emergency != nil, !masterIsOut { emergency = nil }
        guard store.phase == .live else { return }
        let alive = Set(rows.map(\.id))
        if !open.allSatisfy(alive.contains) { open = open.filter(alive.contains) }
        keepTerminals()
    }

    private func keepTerminals() {
        let wanted = Set(open).union([store.master?.paneID].compactMap { $0 })
        pool.keep(only: wanted)
        if !lost.keys.allSatisfy(wanted.contains) { lost = lost.filter { wanted.contains($0.key) } }
    }

    /// Shows an agent over the orchestrator.
    public func select(_ id: String) {
        showsHistory = false
        paletteShown = false
        searching = nil
        open = [id]
        keepTerminals()
        focusMessage()
    }

    public func toggle(_ id: String) { open.contains(id) ? dismiss(id) : select(id) }

    public func dismiss(_ id: String) {
        open.removeAll { $0 == id }
        keepTerminals()
        focusMessage()
    }

    public func selectNumber(_ number: Int) {
        if number == 1 { return closeAll() }
        if let row = store.rows.first(where: { $0.number == number - 1 }) { select(row.id) }
    }

    /// Whatever lies over the orchestrator goes.
    public func closeAll() {
        showsHistory = false
        searching = nil
        searchText = nil
        paletteShown = false
        open = []
        keepTerminals()
        focusMessage()
    }

    public func selectNextWaiting() {
        if let row = store.waiting.first { askAbout(row.id) }
    }

    public func changeFont(by step: CGFloat) {
        Preferences.textScale = step == 0 ? 1 : ((Preferences.textScale + step * 0.1) * 10).rounded() / 10
        NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil)
        objectWillChange.send()
    }

    // MARK: Fixed content for tests and pictures.

    public func show(open: [String]) {
        self.open = open
        keepTerminals()
    }
}
