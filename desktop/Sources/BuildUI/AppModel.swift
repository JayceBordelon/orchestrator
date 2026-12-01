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
    /// Whether anyone can see the window.
    @Published public var isSeen = true

    /// An agent opened for typing, because master can not be used.
    @Published public private(set) var emergency: String?
    private var hintShown = false
    @Published public var notice: String?
    @Published public var masterConnected = false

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
        store.$masterState.sink { [weak self] in self?.strands.masterWorks = $0 == .working }.store(in: &bag)
        store.onTraffic = { [weak self] entries in
            guard let self else { return }
            let failed = Set(self.store.rows.filter { $0.state == .failed }.map(\.id))
            for entry in entries where entry.kind == .answered {
                let name = self.store.rows.first { $0.id == entry.paneID }?.name ?? entry.paneID
                self.passed.insert(Self.passedAnswer(entry, name: name), at: 0)
            }
            for entry in entries {
                if let pulse = Traffic.pulse(entry, master: self.store.master?.paneID, failed: failed) {
                    self.strands.send(pulse)
                }
            }
        }
    }

    private func configure(_ host: TerminalHost) {
        let pane = host.paneID
        if pane != store.master?.paneID {
            host.imageToMaster = { [weak self] in self?.putToMaster(image: $0) }
            host.toMaster = { [weak self] in self?.typedElsewhere($0) }
            host.writable = { [weak self] in self?.emergency == pane && self?.masterIsOut == true }
            host.scrolls = { [weak self] in
                self?.store.rows.first { $0.id == pane }?.state != .needsYou
            }
        }
        host.onState = { [weak self] connected in
            if pane == self?.store.master?.paneID { self?.masterConnected = connected }
        }
        host.onMismatch = { [weak self] in self?.store.reportMismatch(server: $0) }
        host.onEcho = { FrameMeter.shared.echo($0) }
        host.onNotice = { [weak self] in self?.notice = $0 }
    }

    // MARK: Search

    @Published public private(set) var searching: String?
    @Published public private(set) var searchText: String?
    var searchName: String {
        guard let searching, searching != store.master?.paneID else { return "master" }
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
        focusMaster()
    }

    /// Answers master passed on since the app looked, newest first. Each stays
    /// until the person dismissed it.
    @Published public private(set) var passed: [PassedAnswer] = []

    public struct PassedAnswer: Identifiable, Equatable {
        public let id: UInt64
        public let pane: String
        public let sentence: String
    }

    static func passedAnswer(_ entry: JournalEntry, name: String) -> PassedAnswer {
        let parts = (entry.text ?? "").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let option = parts.first.map(String.init) ?? "?"
        let question = parts.count > 1 ? Question.detect(screen: String(parts[1])) : nil
        var sentence = "Master answered \(name) with \(option)"
        if let question, let number = Int(option), question.options.indices.contains(number - 1) {
            sentence += ", \(question.options[number - 1])"
        }
        sentence += "."
        if let asked = question?.text.last(where: { !$0.isEmpty }) { sentence += " It asked: \(asked)" }
        return PassedAnswer(id: entry.seq, pane: entry.paneID, sentence: sentence)
    }

    public func dismissPassed(_ id: UInt64) { passed.removeAll { $0.id == id } }

    // MARK: Master is the one place to type

    /// Whether master can not be talked to: it is gone, or asks something
    /// itself.
    public var masterIsOut: Bool { store.master == nil || store.masterState == .blocked }

    private func typedElsewhere(_ text: String) {
        if !hintShown {
            hintShown = true
            notice = "Agents are for seeing. What you type goes to master."
        }
        putToMaster(text)
    }

    /// Puts text in master's input and leaves it to the person to send it.
    /// Never while master asks something, because there a key is an answer.
    public func putToMaster(_ text: String) {
        focusMaster()
        guard !text.isEmpty else { return }
        guard let id = store.master?.paneID, let host = pool.existing(id) else {
            notice = "Master is not there, so nothing was typed."
            return
        }
        guard store.masterState != .blocked else {
            notice = "Master asks something itself. Answer that first, then type."
            return
        }
        host.paste(text)
    }

    private func putToMaster(image: Data) {
        focusMaster()
        guard store.masterState != .blocked, let id = store.master?.paneID, let host = pool.existing(id) else {
            notice = "Master can not take the picture now, so it was not pasted."
            return
        }
        host.paste(image: image)
    }

    /// A card that needs the person leads to master's input.
    public func askAbout(_ id: String) {
        guard let row = store.rows.first(where: { $0.id == id }) else { return focusMaster() }
        putToMaster("\(row.name): ")
    }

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
        if let row = store.waiting.first { askAbout(row.id) }
    }

    public func focus(_ id: String) {
        // After the view that holds it exists.
        DispatchQueue.main.async { [pool] in
            guard let host = pool.existing(id) else { return }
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
