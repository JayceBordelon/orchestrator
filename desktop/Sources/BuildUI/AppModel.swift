import AppKit
import BuildCore
import Combine
import SwiftUI

/// What the window shows. Nothing here is known to the server.
@MainActor
public final class AppModel: ObservableObject {
    public let store: SessionStore
    public let pool: TerminalPool

    /// The agents open beside master, oldest first. Pinned ones stay.
    @Published public private(set) var open: [String] = [] {
        didSet { holdStrands() }
    }
    @Published public private(set) var pinned: Set<String> = []
    @Published public var showsHistory = false
    @Published public var paletteShown = false
    @Published public var finding = false
    @Published public var doneExpanded = false
    @Published public var confirmClose: AgentRow?
    @Published public var notice: String?
    @Published public var masterConnected = false

    /// An answer VoiceOver asked for, waiting for its key.
    public struct PendingAnswer: Equatable {
        public var row: AgentRow
        public var option: Int
        public var since: TimeInterval

        /// The whole question and the choice, as it is spoken and shown.
        public var spoken: String {
            ((row.question?.text ?? []) + ["Your answer: \(row.question?.options[option] ?? "")."])
                .filter { !$0.isEmpty }.joined(separator: ". ")
        }
    }

    public let strands = StrandField()
    /// The step of the history to show first.
    @Published public var historyTarget: UInt64?
    public var hovered: String? {
        didSet { holdStrands() }
    }

    private func holdStrands() { strands.hold(Set(open).union([hovered].compactMap { $0 })) }

    /// What a step sent, as light again.
    func replay(_ entry: JournalEntry) {
        if let pulse = Traffic.pulse(entry, master: store.master?.paneID), pulse.kind != .spawn {
            strands.send(pulse)
        }
    }

    public func showInHistory(_ entry: JournalEntry) {
        historyTarget = entry.seq
        showsHistory = true
    }

    @Published public private(set) var pendingAnswer: PendingAnswer?

    func askAloud(_ row: AgentRow, option: Int) {
        guard row.question?.options.indices.contains(option) == true else { return }
        pendingAnswer = PendingAnswer(
            row: row, option: option, since: ProcessInfo.processInfo.systemUptime)
    }

    func confirmAnswer(_ source: InputSource) {
        guard let pending = pendingAnswer else { return }
        // What is sent is what was spoken. The guard and the server compare it.
        Task {
            await store.answer(pending.row, option: pending.option, source: source)
            if store.answerProblem == nil { cancelAnswer() }
        }
    }

    func cancelAnswer() {
        pendingAnswer = nil
        focusMaster()
    }

    static let maxOpen = 3
    private var bag: Set<AnyCancellable> = []
    private let defaults: UserDefaults

    public init(store: SessionStore, pool: TerminalPool, defaults: UserDefaults = .standard) {
        self.store = store
        self.pool = pool
        self.defaults = defaults
        pool.configure = { [weak self] host in self?.configure(host) }
        pinned = Set(defaults.stringArray(forKey: "pinnedAgents") ?? [])
        open = defaults.stringArray(forKey: "openAgents") ?? []
        store.$master.sink { [weak pool] in pool?.masterID = $0?.paneID }.store(in: &bag)
        store.$rows.sink { [weak self] rows in
            self?.strands.follow(rows)
            self?.prune(rows)
        }.store(in: &bag)
        store.onTraffic = { [weak self] entries in
            guard let self else { return }
            let failed = Set(self.store.rows.filter { $0.state == .failed }.map(\.id))
            for entry in entries {
                if let pulse = Traffic.pulse(entry, master: self.store.master?.paneID, failed: failed) {
                    self.strands.send(pulse)
                }
            }
        }
    }

    private func configure(_ host: TerminalHost) {
        let pane = host.paneID
        // Master is the user's own conversation. Agents are guarded.
        if pane != store.master?.paneID {
            host.refuses = { [weak self] in self?.refuses($0, pane: pane) ?? true }
        }
        host.onState = { [weak self] connected in
            if pane == self?.store.master?.paneID { self?.masterConnected = connected }
        }
        host.onMismatch = { [weak self] in self?.store.reportMismatch(server: $0) }
        host.onEcho = { FrameMeter.shared.echo($0) }
        host.onNotice = { [weak self] in self?.notice = $0 }
    }

    /// Whether an input may not go to an agent's terminal. Only an agent that
    /// asks something is guarded, every other one takes what is typed.
    private func refuses(_ source: InputSource, pane: String) -> Bool {
        guard let row = store.rows.first(where: { $0.id == pane }), row.state == .needsYou else {
            return false
        }
        let verdict = store.answers.judge(
            pane, fingerprint: row.question?.fingerprint ?? "", source: source)
        Log.shared.info("terminal input to \(pane): \(verdict), \(source.description)")
        guard case let .refused(reason) = verdict else { return false }
        notice = "Nothing was sent to \(row.name), because \(reason)."
        return true
    }

    public var openRows: [AgentRow] {
        open.compactMap { id in store.rows.first { $0.id == id } }
    }

    private func prune(_ rows: [AgentRow]) {
        if let pending = pendingAnswer,
            rows.first(where: { $0.id == pending.row.id })?.question?.fingerprint
                != pending.row.question?.fingerprint
        {
            pendingAnswer = nil
            notice = "\(pending.row.name) has moved on, so nothing was sent."
        }
        guard store.phase == .live, !rows.isEmpty else { return }
        let alive = Set(rows.map(\.id))
        let kept = open.filter(alive.contains)
        if kept != open {
            open = kept
            pinned.formIntersection(alive)
            save()
        }
        pool.keep(only: Set(open).union([store.master?.paneID].compactMap { $0 }))
    }

    private func save() {
        defaults.set(open, forKey: "openAgents")
        defaults.set(Array(pinned), forKey: "pinnedAgents")
        pool.keep(only: Set(open).union([store.master?.paneID].compactMap { $0 }))
    }

    /// Opens beside master. It replaces the last unpinned one.
    public func select(_ id: String) {
        showsHistory = false
        paletteShown = false
        if !open.contains(id) {
            open.removeAll { !pinned.contains($0) }
            if open.count >= Self.maxOpen { open.removeFirst() }
            open.append(id)
            save()
        }
        focus(id)
    }

    public func toggle(_ id: String) { open.contains(id) ? dismiss(id) : select(id) }

    public func dismiss(_ id: String) {
        open.removeAll { $0 == id }
        pinned.remove(id)
        save()
        focusMaster()
    }

    public func togglePin(_ id: String) {
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        save()
    }

    public func selectNumber(_ number: Int) {
        if number == 1 { return focusMaster() }
        if let row = store.rows.first(where: { $0.number == number - 1 }) { select(row.id) }
    }

    public func selectNextWaiting() {
        if let row = store.waiting.first { select(row.id) }
    }

    public func focus(_ id: String) {
        // After the view that holds it exists.
        DispatchQueue.main.async { [pool] in
            guard let host = pool.existing(id) else { return }
            pool.clearFocus(except: id)
            host.focusSince = ProcessInfo.processInfo.systemUptime
            host.window?.makeFirstResponder(host.screen)
        }
    }

    public func focusMaster() {
        if let id = store.master?.paneID { focus(id) }
    }

    public func changeFont(by step: CGFloat) {
        Preferences.fontSize = step == 0 ? 13 : Preferences.fontSize + step
        pool.restyle()
        objectWillChange.send()
    }

    // MARK: Fixed content for tests and pictures.

    public func show(open: [String], pinned: Set<String> = []) {
        self.open = open
        self.pinned = pinned
    }
}
