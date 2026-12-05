import OrchestratorCore
import SwiftUI

extension JournalEntry.Kind {
    var sentence: String {
        switch self {
        case .spawned: "was started"
        case .prompted: "got a new task"
        case .asked: "asked you"
        case .answered: "was answered"
        case .read: "was read"
        case .working: "went to work"
        case .finished: "finished"
        case .closed: "closed"
        case .progress: "moved on"
        case .attached: "was opened by another client"
        case .stands: "stands still"
        case .started: "started"
        case .awake: "Staying awake"
        case .server: "The runtime itself"
        case .edited: "wrote a file"
        case .ide: "asked for its window"
        case .other: "did something this app does not know"
        }
    }

    var color: Color {
        switch self {
        case .asked: Theme.color(.needsYou)
        case .finished: Theme.color(.done)
        case .working, .prompted: Theme.color(.working)
        case .answered, .read, .spawned, .closed, .progress, .started, .attached, .stands, .awake, .server, .edited, .ide, .other: Theme.muted
        }
    }
}

extension JournalEntry {
    /// The kind in words, its own name where a newer runtime has one the app does not know.
    var sentence: String { kind == .other ? kindName.flatMap { $0.isEmpty ? nil : Masked.seen($0) } ?? kind.sentence : kind.sentence }

    /// What it says is the news itself, so it is there whole.
    var isTold: Bool { kind == .awake || kind == .server || kind == .other }
}

/// One step, readable as a sentence.
struct StepLine: View {
    let entry: JournalEntry
    let name: String?
    var now: Date?
    /// What was asked is there in full.
    var isWhole = false
    @Environment(\.textScale) private var scale

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1.5 * Theme.unit) {
            Text(Self.time.string(from: entry.date))
                .font(TextStyle.small.font(scale).monospacedDigit()).foregroundStyle(Theme.muted)
            Circle().fill(entry.kind.color).frame(width: 6, height: 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Fit([name, entry.sentence].compactMap { $0 }.joined(separator: " "))
                if entry.isTold, let text = entry.text.map(Masked.seen) {
                    Fit(OrchestratorCore.Text.clean(text.replacingOccurrences(of: "\n", with: " ")), color: Theme.muted)
                        .textSelection(.enabled)
                }
                if let text = entry.text.map(Masked.seen), [.prompted, .spawned, .progress, .stands].contains(entry.kind) {
                    if isWhole {
                        ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) {
                            Fit(OrchestratorCore.Text.clean(String($0.element)), color: Theme.muted)
                        }
                        .textSelection(.enabled)
                    } else {
                        Fit(OrchestratorCore.Text.sentence(text), color: Theme.muted)
                    }
                }
                // What was answered for the person: who asked, what, and what was sent.
                if entry.kind == .answered || entry.kind == .attached, entry.text != nil {
                    Fit(AppModel.told(entry, name: name ?? entry.name ?? "an agent").sentence, color: Theme.muted)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The session as a story: what master decided, in order, and what came of it.
struct HistoryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?
    /// Only what one agent did and was told, with nothing to close.
    var only: String?

    private var shown: [JournalEntry] {
        let master = store.master?.paneID
        return Self.story(store.journal.filter { entry in
            only.map { entry.paneID == $0 || entry.fromPaneID == $0 } ?? (entry.paneID != master)
        })
    }

    /// Opening an agent and giving it its task is one decision, so it is one
    /// line. Going to work after a prompt is not news.
    static func story(_ journal: [JournalEntry]) -> [JournalEntry] {
        var told: [JournalEntry] = []
        var opened: [String: Int] = [:]
        for entry in journal {
            switch entry.kind {
            case .spawned:
                opened[entry.paneID] = told.count
                told.append(entry)
            case .prompted:
                if let index = opened.removeValue(forKey: entry.paneID) {
                    told[index].name = entry.name
                    told[index].text = entry.text
                } else {
                    told.append(entry)
                }
            // What an agent wrote is in the editor. There are far too many for a story.
            case .working, .read, .started, .edited, .ide: continue
            case .asked, .answered, .finished, .closed, .progress, .attached, .stands, .awake, .server, .other: told.append(entry)
            }
        }
        return told
    }

    /// Nobody's, where it is of the Mac itself.
    private func name(_ entry: JournalEntry) -> String? {
        if entry.paneID.isEmpty { return entry.name.map(Masked.seen) }
        if let name = entry.name { return Masked.seen(name) }
        if let row = store.rows.first(where: { $0.id == entry.paneID }) { return row.shownName }
        return store.journal.last { $0.paneID == entry.paneID && $0.name != nil }?.name.map(Masked.seen) ?? entry.paneID
    }

    var body: some View {
        VStack(spacing: 0) {
            if only == nil {
            HStack {
                Spacer()
                CloseButton("Close history") { model.showsHistory = false }
            }
            .padding(.horizontal, Theme.unit)
            .frame(minHeight: 5 * Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
            }
            if !store.hasHistory {
                message("This runtime keeps no history yet. It starts with the next version.")
            } else if shown.isEmpty {
                message("Nothing has happened yet.")
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.unit) {
                        ForEach(shown) { entry in
                            Button { model.select(entry.paneID) } label: {
                                StepLine(entry: entry, name: only == entry.paneID ? nil : name(entry), now: now, isWhole: only != nil)
                                    .padding(1.25 * Theme.unit).modifier(Card())
                            }
                            .buttonStyle(.plain)
                            .id(entry.seq)
                            .disabled(only != nil || !store.rows.contains { $0.id == entry.paneID })
                        }
                    }
                    .padding(2 * Theme.unit).padding(.bottom, FootFade.height / 2).padding(.top, Theme.unit)
                }
                .defaultScrollAnchor(.bottom)
                .modifier(FootFade(top: Theme.fade))
                // A lazy list only guesses the height of what it did not draw, so the
                // newest step is brought into sight whole, also when one comes.
                .task {
                    // Once now, and once after the first layout has measured what it drew.
                    for _ in 0..<2 {
                        if let last = shown.last { proxy.scrollTo(last.seq, anchor: .bottom) }
                        try? await Task.sleep(for: .milliseconds(30))
                    }
                }
                .onChange(of: shown.last?.seq) { if let last = shown.last { proxy.scrollTo(last.seq, anchor: .bottom) } }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History of this session")
    }

    private func message(_ text: String) -> some View {
        Fit(text, color: Theme.muted)
            .multilineTextAlignment(.center).padding(2 * Theme.unit).modifier(Card()).padding(2 * Theme.unit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
