import Combine
import Foundation
import OrchestratorCore

/// The orchestrator's conversation as it grows. Its transcript is read away from
/// the main thread, and only what was added since the last read.
@MainActor
public final class ConversationFeed: ObservableObject {
    @Published public private(set) var conversation = Conversation()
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
        store.$journal.sink { [weak self, weak store] journal in
            self?.senders = Conversation.Senders(journal: journal, master: store?.master?.paneID)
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
            repace()
            if isSeen { read() }
        }
    }

    private func repace() {
        guard isSeen else { return pace(15) }
        pace(state == .working || state == .blocked ? 0.5 : 3)
    }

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
        send("Answer \(row.name) with \(option) (\(question.options[option - 1])).")
        answered[row.id] = question.fingerprint
    }

    /// Other: the person writes the answer, addressed to the agent.
    public func answerInWords(_ row: AgentRow?) {
        putInMessage(row.map { "\($0.name): " } ?? "")
    }
}
