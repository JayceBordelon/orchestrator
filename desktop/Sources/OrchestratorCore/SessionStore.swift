import Combine
import Foundation

/// Where the app stands with its server.
public enum Phase: Equatable, Sendable {
    case starting
    /// Homebrew runs before a new runtime. The text is what it does.
    case upgrading(String)
    case live
    /// The connection is gone, the last picture stays on screen.
    case reconnecting(since: Date)
    /// A server has the socket and does not answer. Nothing is started over it.
    case notAnswering(pid: Int32)
    /// The same, in the runtime's own words. `false` when it can not be reached at all.
    case there(String, waits: Bool)
    /// Nothing runs, and starting it did not work.
    case offline(String)
    case versionMismatch(server: UInt32)

    /// No runtime answers, or not one the app can talk to.
    public var isThere: Bool {
        switch self {
        case .notAnswering, .there: true
        default: false
        }
    }

    public var isGone: Bool {
        switch self {
        case .offline, .notAnswering, .there, .versionMismatch: true
        default: false
        }
    }
}

public struct NewQuestion: Equatable, Sendable {
    public var paneID: String
    public var name: String
    public var seq: UInt64
}

/// Everything the interface shows, rebuilt from snapshots of the server.
@MainActor
public final class SessionStore: ObservableObject {
    @Published public private(set) var phase: Phase = .starting {
        didSet {
            if phase == .live { notLiveSince = nil } else if notLiveSince == nil { notLiveSince = Date() }
        }
    }
    /// Whether anyone sees the window. Unseen, only what notifications and the menu bar
    /// need is read: no screens of working agents and no models, which nobody looks at.
    public var isSeen = true {
        didSet { if isSeen, !oldValue { Task { await refresh() } } }
    }

    /// Since when the runtime is not live, so a long absence is asked about slowly.
    private var notLiveSince: Date? = Date()
    @Published public private(set) var rows: [AgentRow] = []
    @Published public private(set) var master: PaneInfo?
    @Published public private(set) var masterState: AgentState = .unknown
    /// Entries that arrived while the app was looking.
    public var onTraffic: ([JournalEntry]) -> Void = { _ in }
    /// Every report of an agent that it wrote a file, whatever the scope: a project's
    /// window shows who wrote its files also when that agent works for another
    /// orchestrator. The same report may be told twice.
    public var onEdits: ([JournalEntry]) -> Void = { _ in }

    /// The reports of edits among what the journal gave, of every workspace: the scope
    /// of a window says whose agents it lists, not whose writes its files show.
    public nonisolated static func edits(_ all: [JournalEntry], after: UInt64 = 0) -> [JournalEntry] {
        all.filter { $0.kind == .edited && $0.atMs > after }
    }
    private var wasRead = false
    private var seenUntil: UInt64?
    @Published public private(set) var journal: [JournalEntry] = []
    /// False while the server is too old to keep a history.
    @Published public private(set) var hasHistory = true
    @Published public private(set) var answerProblem: String?
    @Published public var frozen = false {
        didSet { if oldValue && !frozen { rebuild() } }
    }

    @Published public private(set) var location: RuntimeLocation
    /// What of the runtime this store is about. A window on a project shows that
    /// project's orchestrator and agents, and what is said goes to that orchestrator.
    /// Everything read for another scope is dropped when it changes.
    @Published public var scope: SessionScope = .home {
        didSet { if scope != oldValue { rescope() } }
    }
    /// The workspaces that are projects now, for what the journal says of them.
    private var projectWorkspaces: Set<String> = []
    /// The last step of the journal that was read, of any scope.
    private var readUntil: UInt64 = 0
    public private(set) var api: ApiClient
    private let resolve: (@Sendable () -> RuntimeLocation)?
    /// Another server answers where the last one did.
    public var onNewServer: (() -> Void)?
    /// The runtime was found in another place. Nothing of the last one counts.
    public var onMoved: ((RuntimeLocation) -> Void)?
    public var onNewQuestion: ((NewQuestion) -> Void)?

    public let launcher: ServerLauncher
    private let homebrew: Homebrew
    private var wasLive = false
    private var upgradeDone = false
    private var snapshot: SessionSnapshot? { didSet { onSizes?(sizes) } }
    /// The cells of every program, told on each change.
    public var onSizes: (([String: (columns: Int, rows: Int)]) -> Void)?
    public var sizes: [String: (columns: Int, rows: Int)] {
        Dictionary((snapshot?.layouts ?? []).flatMap(\.panes).map { ($0.paneID, ($0.rect.width, $0.rect.height)) }, uniquingKeysWith: { first, _ in first })
    }
    /// The sessions of the programs in the panes, by pane.
    public var sessions: [String: String] {
        Dictionary(
            (snapshot?.agents ?? []).compactMap { agent in agent.session?.kind == "id" ? agent.session?.value.map { (agent.paneID, $0) } : nil },
            uniquingKeysWith: { a, _ in a })
    }
    /// Where Claude Code keeps its transcripts. Nil reads none, as in tests.
    public var claudeHome: ClaudeHome?
    /// The model of each agent, in its plain name, from its transcript.
    private var models: [String: String] = [:]
    /// Each session's file and how large it was when its model was read.
    private var modelReads: [String: (url: URL, size: Int, at: Date)] = [:]
    /// Sessions whose transcript was not found, and when it was looked for: the
    /// search lists every project folder, so it is not done on every refresh.
    private var modelMisses: [String: Date] = [:]
    /// A model is read again at most this often. It hardly ever changes, and the
    /// read parses the last 256 KB of a transcript that grows every second.
    nonisolated static let modelEvery: TimeInterval = 30
    /// The orchestrator's own transcript, where its conversation is read.
    @Published public private(set) var masterTranscript: URL?
    /// What the orchestrator asks on its own screen, while it asks.
    @Published public private(set) var masterQuestion: Question?
    /// Claude Code's own word for what the orchestrator does now, as "Gestating…".
    @Published public private(set) var masterActivity: String?
    /// When the orchestrator turned to working, for the time its working line shows.
    @Published public private(set) var masterWorkingSince: Date?
    private var screens: [String: String] = [:]
    private var screenRevisions: [String: UInt64] = [:]
    /// A state is told before the last of its output is on the screen, so a
    /// screen is read a few more times after each change.
    private var settling: [String: (status: AgentState, reads: Int)] = [:]
    private static let settleReads = 4
    private var turn = 0
    private var places: [String: Place] = [:]
    private var placesRead = Date.distantPast
    private var firstSeen: [String: Date] = [:]
    private var order = RowOrder()
    private var announced: [String: UInt64] = [:]
    private var events: EventStream?
    private var eventPanes: [String] = []
    private var refreshing = false
    private var refreshAgain = false
    private var timer: Task<Void, Never>?
    private var serverIdentity: ServerIdentity?
    private var startAttempted = false
    private var toldLive = false
    /// Who opened whose task, and at which step of the journal that was read.
    private var parents: [String: TaskParent] = [:]
    private var parentsAt: UInt64?
    private var parentsRead = false
    private var startingSince = Date()
    /// Who has the socket. For tests.
    var holder: @Sendable (String) -> UnixSocket.Holder = { UnixSocket.holder(of: $0) } { didSet { lastLook = nil } }
    /// Since when the kernel does not say who has the socket. The person may start one
    /// then, by `startAnyway`, which the runtime refuses while anything has it.
    @Published public private(set) var unknownSince: Date?
    /// How long the kernel did not say before the person is offered to start one.
    public var beforeStart: TimeInterval = 120
    /// The last look at the kernel, which is a look at every process (133).
    private var lastLook: (at: Date, path: String, holder: UnixSocket.Holder)?
    /// A start that takes longer than this without an answer says so.
    var patience: TimeInterval = 12

    public init(
        location: RuntimeLocation, launcher: ServerLauncher, homebrew: Homebrew = Homebrew(binary: nil),
        resolve: (@Sendable () -> RuntimeLocation)? = nil
    ) {
        self.resolve = resolve
        self.homebrew = homebrew
        self.location = location
        self.launcher = launcher
        api = ApiClient(location: location)
    }

    /// Rows that wait on the user, in the order of the list.
    public var waiting: [AgentRow] { rows.filter { $0.state == .needsYou } }

    public func count(_ state: RowState) -> Int { rows.filter { $0.state == state }.count }

    public func start() {
        guard timer == nil else { return }
        tick(first: true)
    }

    /// Events come first. This only catches what they can not say: what a working
    /// agent prints, and at rest hardly anything.
    private func tick(first: Bool) {
        timer?.cancel()
        timer = Task { [weak self] in
            if !first { try? await Task.sleep(for: .milliseconds(self?.pace ?? 1000)) }
            while !Task.isCancelled {
                await self?.refresh()
                guard !Task.isCancelled, let pace = self?.pace else { return }
                self?.ticked = pace
                try? await Task.sleep(for: .milliseconds(pace))
            }
        }
    }

    /// Milliseconds to the next look.
    private var pace: Int {
        guard phase == .live else {
            // At once while it comes up. A runtime that stays away is asked about less
            // often: each look connects, and may walk every process for the socket.
            let away = notLiveSince.map { Date().timeIntervalSince($0) } ?? 0
            return away < 10 ? 300 : away < 60 ? 1000 : 5000
        }
        guard events != nil else { return 1000 }
        let busy = masterState == .working || rows.contains { $0.state == .working } || settling.values.contains { $0.reads > 0 }
        return busy ? 1000 : Self.restPace
    }

    static let restPace = 10_000
    private var ticked = 0

    public func stop() {
        timer?.cancel()
        timer = nil
        ticked = 0
        events?.stop()
        events = nil
    }

    /// Called after wake, so the first second already shows the truth.
    public func wake() {
        events?.stop()
        events = nil
        Task { await refresh() }
    }

    /// After two minutes in which the kernel did not say: the runtime is asked to start,
    /// and it looks at the kernel itself and refuses while anything has the socket.
    public func startAnyway() {
        guard case .there = phase, unknownSince.map({ Date().timeIntervalSince($0) >= beforeStart }) == true else { return }
        lastLook = nil
        Task {
            let outcome = await launcher.start(location: location)
            switch outcome {
            case .ready:
                unknownSince = nil
                phase = .starting
                await refresh()
            case let .waiting(words): phase = .there(words, waits: true)
            case let .unreachable(words): phase = .there(words, waits: false)
            case let .failed(reason): phase = .offline(reason.isEmpty ? "It did not start." : reason)
            }
        }
    }

    public func tryAgain() {
        // One that has the socket is asked again, and nothing is started over it.
        if phase.isThere {
            lastLook = nil
            Task { await refresh() }
            return
        }
        startAttempted = false
        startingSince = Date()
        phase = .starting
        Task { await refresh() }
    }

    public func reportMismatch(server: UInt32) { phase = .versionMismatch(server: server) }

    public func refresh() async {
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
        refreshing = false
        // It went to work, or to rest, or away.
        if timer != nil, ticked > 0, pace < ticked { tick(first: false) }
    }

    private func refreshOnce() async {
        lastRefresh = Date()
        // The journal is asked for beside the snapshot, not after it: what an agent just
        // wrote is told to the window a round trip sooner.
        let from = readUntil
        async let early = try? api.history(after: from)
        async let shot = api.snapshot()
        let ahead = await early
        let whole: SessionSnapshot
        do {
            whole = try await shot
        } catch {
            if await moved() {
                refreshAgain = true
                return
            }
            await disconnected(error)
            return
        }
        let identity = ServerIdentity.of(socket: location.apiSocket)
        if identity != serverIdentity {
            // Another runtime numbers its steps anew, and its orchestrator is another.
            if serverIdentity != nil {
                // What came after the last step it saw is still news.
                seenUntil = journal.last?.atMs
                journal = []
                readUntil = 0
                announced = [:]
                onNewServer?()
            }
            serverIdentity = identity
            screens = [:]
            screenRevisions = [:]
            events?.stop()
            events = nil
        }
        startAttempted = false
        wasLive = true
        // Before the journal is taken, so a step of another project is never shown here.
        let asked = scope
        projectWorkspaces = whole.projectWorkspaces
        let snapshot = whole.scoped(to: asked)
        // Another runtime numbers its steps anew: then what was asked ahead is not the answer.
        let read = from == readUntil ? ahead : try? await api.history(after: readUntil)
        if let all = read ?? nil {
            // The scope was changed while this was asked: the next turn reads it anew.
            guard scope == asked else {
                refreshAgain = true
                return
            }
            readUntil = all.last?.seq ?? readUntil
            let edits = Self.edits(all, after: seenUntil ?? 0)
            if hasHistory || seenUntil != nil, wasRead, !edits.isEmpty { onEdits(edits) }
            let entries = all.filter { asked.holds($0, projects: projectWorkspaces) }
            // What happened before the app looked is history, not traffic.
            if hasHistory || seenUntil != nil, wasRead { onTraffic(entries.filter { $0.atMs > seenUntil ?? 0 && !toldEarly.contains($0.seq) }) }
            toldEarly = toldEarly.filter { $0 > readUntil }
            seenUntil = nil
            // A published value tells every view to draw again, even set to what it was:
            // only what changed is set, so a quiet second draws nothing.
            if !hasHistory { hasHistory = true }
            wasRead = true
            if !entries.isEmpty {
                var grown = journal
                grown.append(contentsOf: entries)
                if grown.count > 4000 { grown.removeFirst(grown.count - 4000) }
                journal = grown
            }
        } else if journal.isEmpty, hasHistory {
            hasHistory = false
        }
        guard scope == asked else {
            refreshAgain = true
            return
        }
        // Rarely changes, and then with an event of the journal.
        // Asked again only when the journal moved, an empty answer included.
        if !parentsRead || journal.last?.seq != parentsAt {
            parents = await api.parents()
            parentsAt = journal.last?.seq
            parentsRead = true
        }
        self.snapshot = snapshot
        await readScreens(snapshot)
        await readPlaces(snapshot)
        await readModels(snapshot)
        if case .versionMismatch = phase {} else if phase != .live { phase = .live }
        follow(snapshot.panes.map(\.paneID))
        rebuild()
        if !toldLive {
            toldLive = true
            // For the measure of a cold open.
            Log.shared.info("live with \(rows.count) agents")
        }
    }

    /// Another scope: nothing of the one before is shown, and its journal is not news.
    private func rescope() {
        journal = []
        readUntil = 0
        wasRead = false
        seenUntil = nil
        parentsRead = false
        announced = [:]
        firstSeen = [:]
        snapshot = nil
        rows = []
        master = nil
        masterState = .unknown
        masterTranscript = nil
        masterQuestion = nil
        masterActivity = nil
        masterWorkingSince = nil
        Task { await refresh() }
    }

    /// A runtime that was switched to another name answers in another place. Only
    /// looked for once the one before does not answer, and only one that is up.
    private func moved() async -> Bool {
        guard let resolve else { return false }
        let now = location
        let found = await Task.detached { () -> RuntimeLocation? in
            let found = resolve()
            return found != now && UnixSocket.accepts(found.apiSocket) ? found : nil
        }.value
        guard let found, location == now else { return false }
        Log.shared.info("runtime now at \(found.directory.path)")
        events?.stop()
        events = nil
        eventPanes = []
        location = found
        api = ApiClient(location: found)
        serverIdentity = nil
        screens = [:]
        screenRevisions = [:]
        settling = [:]
        journal = []
        readUntil = 0
        hasHistory = true
        wasRead = false
        firstSeen = [:]
        announced = [:]
        snapshot = nil
        rows = []
        master = nil
        masterState = .unknown
        startAttempted = false
        phase = .starting
        onMoved?(found)
        return true
    }

    private func disconnected(_ error: Error) async {
        events?.stop()
        events = nil
        switch phase {
        case .live:
            phase = .reconnecting(since: Date())
        case .versionMismatch, .offline: return
        case .notAnswering, .there:
            await noAnswer()
            return
        case .starting, .reconnecting, .upgrading: break
        }
        if case let .reconnecting(since) = phase, Date().timeIntervalSince(since) < 3 { return }
        // A server that is busy or restarting is not a server that is gone.
        let gone = error as? WireError == .io(ENOENT) || error as? WireError == .io(ECONNREFUSED)
        guard gone, !startAttempted else {
            if Date().timeIntervalSince(startingSince) >= patience { await noAnswer() }
            return
        }
        if await noAnswer() { return }
        startAttempted = true
        await upgradeFirst()
        // It may have come meanwhile.
        if await noAnswer() { return }
        let outcome = await launcher.start(location: location)
        startingSince = Date()
        switch outcome {
        case .ready: break
        case let .waiting(words): phase = .there(words, waits: true)
        case let .unreachable(words): phase = .there(words, waits: false)
        case let .failed(reason):
            if await !noAnswer() { phase = .offline(reason.isEmpty ? "It did not start." : reason) }
        }
    }

    /// Whether a server has the socket, which is said then. One that had it and is gone
    /// may be started, by the person.
    @discardableResult
    private func noAnswer() async -> Bool {
        let path = location.apiSocket, holder = holder
        let found: UnixSocket.Holder
        if let last = lastLook, last.path == path, Date().timeIntervalSince(last.at) < 3 {
            found = last.holder
        } else {
            found = await Task.detached { holder(path) }.value
            lastLook = (Date(), path, found)
        }
        if case .unknown = found { unknownSince = unknownSince ?? Date() } else { unknownSince = nil }
        if case .live = phase { return true }
        let now: Phase
        switch found {
        case let .process(pid):
            if case .there = phase { return true }
            now = .notAnswering(pid: pid)
        case .unknown:
            now = .there("Whether it runs can not be told. Nothing was ended and nothing was started. Waiting.", waits: true)
        case .nobody:
            if phase.isThere { phase = .offline("It ended by itself.") }
            return false
        }
        if phase != now { phase = now }
        return true
    }

    /// Only for a runtime that is new. One that went away while the app was
    /// looking at it comes back at once.
    private func upgradeFirst() async {
        guard !wasLive, !upgradeDone else { return }
        upgradeDone = true
        phase = .upgrading("Upgrading Homebrew packages")
        let outcome = await homebrew.upgrade { [weak self] line in
            Task { @MainActor in
                guard let self, case .upgrading = self.phase else { return }
                self.phase = .upgrading(line)
            }
        }
        Log.shared.info("homebrew: \(outcome)")
        phase = .starting
    }

    public func skipUpgrade() { homebrew.skip() }

    private func follow(_ panes: [String]) {
        guard events == nil || eventPanes != panes else { return }
        events?.stop()
        eventPanes = panes
        events = EventStream(
            location: location, panes: panes,
            onEvent: { [weak self] in Task { @MainActor in self?.soon() } },
            onEnd: { [weak self] in
                Task { @MainActor in
                    self?.events = nil
                    self?.soon()
                }
            })
    }

    private var pending = false

    /// Events come in bursts. One refresh answers all of them.
    private func soon() {
        newsNow()
        guard !pending else { return }
        pending = true
        // A burst of events makes one refresh, and refreshes stay 120 ms apart: a busy
        // agent sends events far faster than anything on screen can use. The first
        // event after a quiet moment is answered at once.
        let since = lastRefresh.map { Date().timeIntervalSince($0) } ?? 1
        let wait = max(0.005, 0.12 - since)
        Task {
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            pending = false
            await refresh()
        }
    }

    private var lastRefresh: Date?
    /// Steps of the journal that were told before their refresh, so they are told once.
    private var toldEarly: Set<UInt64> = []
    private var newsRunning = false
    private var newsAgain = false

    /// What agents just did is told at once, without the whole picture a refresh
    /// reads: an edit gets its agent's name and the editor goes there right away. Only
    /// steps of this window's scope by the workspaces known so far, the rest and the
    /// journal itself come with the refresh.
    private func newsNow() {
        guard phase == .live, hasHistory, wasRead, seenUntil == nil else { return }
        if newsRunning {
            newsAgain = true
            return
        }
        newsRunning = true
        Task {
            repeat {
                newsAgain = false
                let from = readUntil, asked = scope
                guard let all = try? await api.history(after: from), from == readUntil, asked == scope else { continue }
                let edits = Self.edits(all)
                if !edits.isEmpty { onEdits(edits) }
                let news = all.filter { asked.holds($0, projects: projectWorkspaces) && !toldEarly.contains($0.seq) }
                if !news.isEmpty {
                    toldEarly.formUnion(news.map(\.seq))
                    onTraffic(news)
                }
            } while newsAgain
            newsRunning = false
        }
    }

    private func readScreens(_ snapshot: SessionSnapshot) async {
        // One whose program ended has its last words on its screen.
        let agents = Set(snapshot.agents.map(\.paneID)), there = Set(snapshot.panes.map(\.paneID))
        for pane in settling.keys where there.contains(pane) && !agents.contains(pane) && settling[pane]?.status != .unknown {
            settling[pane] = (.unknown, Self.settleReads)
        }
        let ended = settling.filter { !agents.contains($0.key) && there.contains($0.key) && $0.value.reads > 0 }.map(\.key)
        for agent in snapshot.agents where settling[agent.paneID]?.status != agent.agentStatus {
            settling[agent.paneID] = (agent.agentStatus, Self.settleReads)
        }
        // One that rests is read in turn, one at a time, in case it said more
        // without a change of its state.
        turn &+= 1
        let resting = snapshot.agents.filter { $0.agentStatus != .working && $0.agentStatus != .blocked }
        let next = resting.isEmpty ? nil : resting[turn % resting.count].paneID
        let seen = isSeen
        let wanted = snapshot.agents.filter {
            // Unseen, only one that asks is read, for its question.
            if !seen { return $0.agentStatus == .blocked }
            // The orchestrator's own screen only while it asks, for its question, and
            // while it works, for the word it turns.
            return $0.paneID == snapshot.masterPane?.paneID ? ($0.agentStatus == .blocked || $0.agentStatus == .working) : ($0.agentStatus == .blocked || screenRevisions[$0.paneID] != $0.revision
                    || $0.agentStatus == .working || $0.paneID == next || settling[$0.paneID]?.reads ?? 0 > 0)
        }
        let api = self.api
        await withTaskGroup(of: (String, UInt64, String?).self) { group in
            for agent in wanted {
                group.addTask {
                    (agent.paneID, agent.revision, try? await api.screen(pane: agent.paneID))
                }
            }
            for pane in ended {
                group.addTask { (pane, 0, try? await api.screen(pane: pane)) }
            }
            for await (pane, revision, text) in group {
                guard let text else { continue }
                screens[pane] = text
                screenRevisions[pane] = revision
                settling[pane]?.reads -= 1
            }
        }
        let alive = Set(snapshot.panes.map(\.paneID))
        // Everything kept by pane goes with the pane, or it grows for as long as the app runs.
        screens = screens.filter { alive.contains($0.key) }
        settling = settling.filter { alive.contains($0.key) }
        if !screenRevisions.keys.allSatisfy(alive.contains) { screenRevisions = screenRevisions.filter { alive.contains($0.key) } }
        if !firstSeen.keys.allSatisfy(alive.contains) { firstSeen = firstSeen.filter { alive.contains($0.key) } }
        if !announced.keys.allSatisfy(alive.contains) { announced = announced.filter { alive.contains($0.key) } }
    }

    private func readPlaces(_ snapshot: SessionSnapshot) async {
        let directories = Set(
            snapshot.panes.compactMap { $0.foregroundCwd ?? $0.cwd }
                + snapshot.agents.compactMap { $0.foregroundCwd ?? $0.cwd })
        let stale = Date().timeIntervalSince(placesRead) > 5
        guard stale || directories.contains(where: { places[$0] == nil }) else { return }
        placesRead = Date()
        places = await Task.detached {
            var found: [String: Place] = [:]
            for directory in directories { found[directory] = Place.read(cwd: directory) }
            return found
        }.value
    }

    /// Each agent's model from the end of its transcript, read again only when the
    /// file grew. Nothing is read without a home.
    private func readModels(_ snapshot: SessionSnapshot) async {
        guard let home = claudeHome, isSeen || masterTranscript == nil else { return }
        let master = snapshot.masterPane?.paneID
        let wanted = snapshot.agents.compactMap { agent -> (pane: String, session: String, cwd: String?)? in
            guard agent.session?.kind == "id", let session = agent.session?.value else { return nil }
            return (agent.paneID, session, agent.cwd ?? agent.foregroundCwd)
        }
        let known = modelReads
        let misses = modelMisses
        let had = models
        let now = Date()
        let found = await Task.detached { () -> [(String, String, URL?, Int, String?)] in
            var out: [(String, String, URL?, Int, String?)] = []
            for agent in wanted {
                let kept = known[agent.session]
                if kept == nil, let missed = misses[agent.session], now.timeIntervalSince(missed) < Self.modelEvery {
                    out.append((agent.pane, agent.session, nil, 0, nil))
                    continue
                }
                guard let url = kept?.url ?? Transcript.file(agent.session, in: home, cwd: agent.cwd) else {
                    out.append((agent.pane, agent.session, nil, 0, nil))
                    continue
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                let fresh = kept.map { now.timeIntervalSince($0.at) < Self.modelEvery } ?? false
                if let kept, kept.size == size || (fresh && had[agent.pane] != nil) {
                    out.append((agent.pane, agent.session, url, kept.size, nil))
                    continue
                }
                out.append((agent.pane, agent.session, url, size, ModelName.plain(Transcript.lastModel(url, size: size))))
            }
            return out
        }.value
        var transcript: URL?
        for (pane, session, url, size, model) in found {
            guard let url else {
                if modelReads[session] == nil, modelMisses[session] == nil || now.timeIntervalSince(modelMisses[session]!) >= Self.modelEvery {
                    modelMisses[session] = now
                }
                if pane == master { transcript = masterTranscript }
                continue
            }
            modelMisses[session] = nil
            if model != nil || modelReads[session] == nil {
                modelReads[session] = (url, size, now)
            }
            if let model { models[pane] = model }
            if pane == master { transcript = url }
        }
        let alive = Set(wanted.map(\.pane))
        let sessions = Set(wanted.map(\.session))
        models = models.filter { alive.contains($0.key) }
        modelReads = modelReads.filter { sessions.contains($0.key) }
        modelMisses = modelMisses.filter { sessions.contains($0.key) }
        if masterTranscript != transcript { masterTranscript = transcript }
    }

    private func rebuild() {
        guard let snapshot else { return }
        let now = Date()
        for pane in snapshot.panes where firstSeen[pane.paneID] == nil {
            firstSeen[pane.paneID] = now
        }
        let built = RowBuilder.rows(
            snapshot: snapshot, journal: journal, screens: screens, places: places,
            firstSeen: firstSeen, now: now, parents: parents)
        var withModels = built
        for index in withModels.indices { withModels[index].model = models[withModels[index].id] }
        let ordered = order.update(withModels, frozen: frozen)
        // Publishing only what changed keeps a quiet app quiet.
        if rows != ordered { rows = ordered }
        if master != snapshot.masterPane { master = snapshot.masterPane }
        let state = snapshot.agents.first { $0.paneID == snapshot.masterPane?.paneID }?
            .agentStatus ?? .unknown
        if masterState != state {
            masterWorkingSince = state == .working ? Date() : nil
            masterState = state
        }
        let asks = state == .blocked ? snapshot.masterPane.flatMap { screens[$0.paneID] }.flatMap(Question.detect) : nil
        if masterQuestion != asks { masterQuestion = asks }
        let doing = state == .working ? snapshot.masterPane.flatMap { screens[$0.paneID] }.flatMap(Activity.live) : nil
        if masterActivity != doing { masterActivity = doing }
        announce(snapshot)
    }

    func announce(_ snapshot: SessionSnapshot) {
        let blocked = snapshot.agents.filter {
            $0.agentStatus == .blocked && $0.paneID != snapshot.masterPane?.paneID
        }
        for agent in blocked where announced[agent.paneID] != agent.stateChangeSeq {
            announced[agent.paneID] = agent.stateChangeSeq
            let name = rows.first { $0.id == agent.paneID }?.name ?? agent.paneID
            onNewQuestion?(
                NewQuestion(paneID: agent.paneID, name: name, seq: agent.stateChangeSeq))
        }
    }

    // MARK: Actions. Each one is a click or a key of the user.

    public func dismissAnswerProblem() { if answerProblem != nil { answerProblem = nil } }

    @discardableResult
    public func perform(
        _ what: String, _ method: String, _ params: [String: Any]
    ) async -> Bool {
        do {
            _ = try await api.call(method, params)
            answerProblem = nil
            await refresh()
            return true
        } catch let failure as ApiFailure where failure.code == "agent_asks" {
            answerProblem = "\(what): it asks something, so the runtime took no key from the app. Tell the orchestrator."
        } catch let failure as ApiFailure {
            answerProblem = "\(what): \(Text.clean(failure.message))"
        } catch {
            answerProblem = "\(what): the server did not answer."
        }
        return false
    }

    public enum Told: Equatable, Sendable {
        case sent
        case refused(String)
        /// The connection ended while the server had it.
        case unknown
    }

    /// Says something to the orchestrator. The server refuses while it asks
    /// something itself, before anything is typed.
    /// Files go before the text, each pasted alone, so a picture reaches Claude as a
    /// picture and not as a path it would have to open.
    public func tellOrchestrator(_ text: String, files: [String] = []) async -> Told {
        guard let master else { return .refused("The orchestrator is not there, so nothing was sent.") }
        do {
            var params: [String: Any] = ["target": master.paneID, "text": text]
            if !files.isEmpty { params["attachments"] = files }
            _ = try await api.call("agent.prompt", params)
            await refresh()
            return .sent
        } catch let failure as ApiFailure {
            if failure.code == "agent_blocked" {
                return .refused("The orchestrator asks something itself. Answer that first, your text stays here.")
            }
            if failure.code == "timeout" { return .unknown }
            return .refused("Not sent: \(Text.clean(failure.message))")
        } catch let error as WireError {
            return error == .io(ENOENT) || error == .io(ECONNREFUSED)
                ? .refused("The server is not there, so nothing was sent.") : .unknown
        } catch {
            return .unknown
        }
    }

    /// Keys of Claude Code for the orchestrator's own program, as a person at its
    /// terminal would type them: Send now, or the host's command that removes one
    /// waiting message. The server refuses while it asks something.
    @discardableResult
    public func typeToMaster(_ keys: String, what: String) async -> Bool {
        guard let master else { return false }
        return await perform(what, "pane.send_text", ["pane_id": master.paneID, "text": keys])
    }

    /// Escape, the agent's own way to stop a turn. The program stays. An agent
    /// that asks something would take it as an answer, so it is checked first.
    public func interrupt(_ row: AgentRow) async {
        guard let now = try? await api.snapshot(),
            now.agents.first(where: { $0.paneID == row.id })?.agentStatus == .working
        else {
            answerProblem = "\(row.name) is not working any more, so nothing was sent."
            return
        }
        await perform("Stop \(row.name)", "pane.send_keys", ["pane_id": row.id, "keys": ["esc"]])
    }

    // MARK: Fixed content for tests and pictures.

    public func show(
        phase: Phase, rows: [AgentRow], journal: [JournalEntry], master: PaneInfo?,
        masterState: AgentState, hasHistory: Bool = true, problem: String? = nil,
        masterQuestion: Question? = nil, masterTranscript: URL? = nil, masterActivity: String? = nil
    ) {
        self.masterQuestion = masterQuestion
        self.masterActivity = masterActivity
        self.masterTranscript = masterTranscript
        self.phase = phase
        self.rows = rows
        self.journal = journal
        self.master = master
        self.masterState = masterState
        self.hasHistory = hasHistory
        answerProblem = problem
    }
}
