import Combine
import Foundation
import OrchestratorCore

/// The orchestrator's conversation as it grows. Its transcript is read away from
/// the main thread, and only what was added since the last read.
@MainActor
public final class ConversationFeed: ObservableObject {
    @Published public private(set) var conversation = Conversation() {
        didSet { live.said = LiveReply.said(conversation.messages.suffix(60).map { $0 }) }
    }
    /// The reply while it is written. Its own object, so a token redraws only it.
    public let live = LiveFeed()
    private var tail: ConversationTail?
    private let queue = DispatchQueue(label: "conversation", qos: .userInitiated)
    private var senders = Conversation.Senders()
    private var reading = false
    private var again = false
    private var timer: Timer?
    private var bag: Set<AnyCancellable> = []

    public init() {}

    /// Follows the transcript the store names, and reads it at the pace the
    /// orchestrator works at.
    func follow(_ store: SessionStore) {
        store.$masterTranscript.removeDuplicates().sink { [weak self] url in self?.open(url) }.store(in: &bag)
        // Each orchestrator's stream host writes a file of its own.
        store.$location.map(\.directory).combineLatest(store.$scope).map { $0.appendingPathComponent($1.liveFile) }
            .removeDuplicates().sink { [weak self] file in self?.live.follow(file) }.store(in: &bag)
        // A turn that ended is in the transcript now: read it, so the finished reply
        // takes the live one's place at once.
        live.onTurnEnded = { [weak self] in self?.read() }
        // Both, so a journal that comes before the master is known is read again.
        store.$journal.combineLatest(store.$master.map { $0?.paneID }.removeDuplicates()).sink { [weak self] journal, master in
            self?.senders = Conversation.Senders(journal: journal, master: master)
        }.store(in: &bag)
        store.$masterState.removeDuplicates().sink { [weak self] state in
            self?.state = state
            self?.repace()
            self?.read()
        }.store(in: &bag)
    }

    private var state: AgentState = .unknown

    /// Unseen, the transcript is read every 15 s, and at once when the window shows.
    var isSeen = true {
        didSet {
            guard isSeen != oldValue else { return }
            live.isSeen = isSeen
            repace()
            if isSeen { read() }
        }
    }

    private func repace() {
        guard isSeen else { return pace(15) }
        pace(state == .working || state == .blocked ? 0.5 : 3)
    }

    /// Another agent sent this, not the person.
    public func fromAgent(_ text: String) -> Bool { senders.sender(of: text) != nil }

    private func pace(_ seconds: TimeInterval) {
        guard timer?.timeInterval != seconds else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    func open(_ url: URL?) {
        guard tail?.url != url else { return }
        tail = url.map(ConversationTail.init)
        conversation = Conversation()
        read()
    }

    /// Fixed content, for tests and pictures.
    public func show(_ conversation: Conversation) {
        timer?.invalidate()
        timer = nil
        tail = nil
        self.conversation = conversation
    }

    func read() {
        guard let tail else { return }
        guard !reading else {
            again = true
            return
        }
        reading = true
        let senders = senders
        queue.async { [weak self] in
            let changed = tail.read(senders: senders)
            let now = tail.conversation
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reading = false
                    if changed, self.tail === tail { self.conversation = now }
                    if self.again {
                        self.again = false
                        self.read()
                    }
                }
            }
        }
    }
}

/// The orchestrator's reply while it is written, from its stream host. Tokens come
/// many times a second, the view is told at most every 33 ms.
@MainActor
public final class LiveFeed: ObservableObject {
    public static let file = "master-live.jsonl"
    @Published public private(set) var blocks: [LiveReply.Block] = []
    /// The person's messages that wait in Claude's queue, from the stream host.
    @Published public private(set) var waiting: [LiveReply.Waiting] = []
    /// The orchestrator runs in the stream host, which keeps Claude Code's queue.
    @Published public private(set) var hosted = false
    var onTurnEnded: (() -> Void)?
    /// What the conversation has, by id: those are not live any more.
    var said: Set<String> = [] {
        didSet {
            guard said != oldValue else { return }
            tail?.drop(said)
            publish()
        }
    }
    var isSeen = true {
        didSet { if isSeen && !oldValue { publish() } }
    }
    private var tail: LiveTail?
    private var reply = LiveReply()
    private var turnsEnded = 0
    private var scheduled = false
    private var lastPublish = Date.distantPast
    static let interval: TimeInterval = 1.0 / 30

    public init() {}

    func follow(_ url: URL) {
        guard tail?.url != url else { return }
        tail?.stop()
        reply = LiveReply()
        waiting = []
        hosted = false
        let tail = LiveTail(url: url) { [weak self] reply in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(reply) } }
        }
        self.tail = tail
        tail.start()
        publish()
    }

    /// Fixed content, for tests and pictures.
    public func show(_ blocks: [LiveReply.Block], waiting: [LiveReply.Waiting] = [], hosted: Bool = false) {
        tail?.stop()
        tail = nil
        self.blocks = blocks
        self.waiting = waiting
        self.hosted = hosted
    }

    private func take(_ new: LiveReply) {
        reply = new
        // Few and rare, they are told at once.
        if waiting != new.waiting { waiting = new.waiting }
        if hosted != new.hosted { hosted = new.hosted }
        if new.turnsEnded != turnsEnded {
            turnsEnded = new.turnsEnded
            onTurnEnded?()
        }
        guard !scheduled else { return }
        let wait = Self.interval - Date().timeIntervalSince(lastPublish)
        guard wait > 0 else { return publish() }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.publish()
            }
        }
    }

    private func publish() {
        guard isSeen, tail != nil else { return }
        lastPublish = Date()
        let now = reply.pending(besides: said)
        if blocks != now { blocks = now }
    }
}

/// Answers the person gives on a question card.
extension AppModel {
    /// The id of the orchestrator's question as its card shows it. The card reads the
    /// transcript first and the screen after, so this must too: the two sources name the
    /// same question with different ids, and comparing across them refuses every answer.
    var shownMasterQuestion: String? {
        if let ask = shownMasterAsk { return ask.id }
        return store.masterQuestion?.fingerprint
    }

    /// The part of the orchestrator's own ask that its screen shows now. One ask can hold
    /// several questions: after the first is answered the screen moves to the next, and the
    /// card must follow it. Nil when the screen shows none of them (the review at the end),
    /// then the card reads the screen.
    var shownMasterAsk: (id: String, part: Conversation.Asked.Part)? {
        guard let asked = feed.conversation.asked, let now = asked.current(screen: store.masterQuestion?.text),
            !now.part.options.isEmpty
        else { return nil }
        return now
    }

    /// The orchestrator's own question takes the keys of its menu on its own terminal,
    /// as a person at it would press them: a digit where the menu is numbered, the
    /// arrows and Return where it is not. Only while the question is still the one shown.
    public func answerMaster(_ option: Int, shown: String) {
        guard store.masterState == .blocked, let id = store.master?.paneID else {
            notice = "The orchestrator does not ask any more, so nothing was sent."
            return
        }
        if let now = shownMasterQuestion, now != shown {
            notice = "The question changed, so nothing was sent. Look at it again."
            return
        }
        let keys = store.masterQuestion?.keys(for: option) ?? [String(option)]
        let host = pool.host(id)
        for key in keys { host.send(key: key) }
        answered[id] = shown
        checkTaken(pane: id, shown: shown)
    }

    /// Escape on the orchestrator's own question: it is put away, nothing is chosen,
    /// and what waits in the queue can go.
    public func dismissMasterQuestion() {
        guard store.masterState == .blocked, let id = store.master?.paneID else { return }
        let shown = shownMasterQuestion ?? ""
        pool.host(id).send(key: "\u{1b}")
        answered[id] = shown
        checkTaken(pane: id, shown: shown)
    }

    /// "Answer sent" is said only while it is true. When the same question still
    /// stands a moment later, the keys did not reach it: the card comes back.
    private func checkTaken(pane: String, shown: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.answered[pane] == shown, self.store.masterState == .blocked,
                self.shownMasterQuestion == shown
            else { return }
            self.answered[pane] = nil
            self.notice = "The orchestrator did not take that answer. Pick again, or dismiss the question."
        }
    }

    /// An agent's question goes through the orchestrator, which passes the answer
    /// on with the runtime's answer API. The agent itself takes no keys.
    public func answerAgent(_ row: AgentRow, option: Int) {
        guard let question = row.question, question.options.indices.contains(option - 1) else { return }
        let text = "Answer \(row.name) with \(option) (\(question.options[option - 1]))."
        queuedAnswers[text] = (row.id, question.fingerprint)
        send(text)
        answered[row.id] = question.fingerprint
    }

    /// Other: the person writes the answer, addressed to the agent.
    public func answerInWords(_ row: AgentRow?) {
        putInMessage(row.map { "\($0.name): " } ?? "")
    }
}
