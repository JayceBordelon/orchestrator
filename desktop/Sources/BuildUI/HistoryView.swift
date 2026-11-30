import BuildCore
import SwiftUI

extension JournalEntry.Kind {
    var sentence: String {
        switch self {
        case .spawned: "was started by master"
        case .prompted: "got a new task"
        case .asked: "asked you"
        case .working: "went to work"
        case .finished: "finished"
        case .closed: "closed"
        case .other: "started"
        }
    }

    var color: Color {
        switch self {
        case .asked: Theme.color(.needsYou)
        case .finished: Theme.color(.done)
        case .working, .prompted: Theme.color(.working)
        case .spawned, .closed, .other: Theme.muted
        }
    }
}

/// One step, readable as a sentence.
struct StepLine: View {
    let entry: JournalEntry
    let name: String?
    var now: Date?

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1.5 * Theme.unit) {
            Text(Self.time.string(from: entry.date))
                .font(.rowSmall.monospacedDigit()).foregroundStyle(Theme.muted)
            Circle().fill(entry.kind.color).frame(width: 6, height: 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if let name {
                        SwiftUI.Text(name).font(.system(size: 12, weight: .semibold))
                    }
                    SwiftUI.Text(entry.kind.sentence).font(.rowText)
                }
                .foregroundStyle(Theme.text)
                if let text = entry.text, entry.kind == .prompted || entry.kind == .spawned {
                    SwiftUI.Text(BuildCore.Text.sentence(text, limit: 240))
                        .font(.rowText).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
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

    private var shown: [JournalEntry] {
        let master = store.master?.paneID
        return Self.story(store.journal.filter { $0.paneID != master })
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
            case .working, .other: continue
            case .asked, .finished, .closed: told.append(entry)
            }
        }
        return told
    }

    private func name(_ entry: JournalEntry) -> String {
        if let name = entry.name { return name }
        if let row = store.rows.first(where: { $0.id == entry.paneID }) { return row.name }
        return store.journal.last { $0.paneID == entry.paneID && $0.name != nil }?.name ?? entry.paneID
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.rowTitle).foregroundStyle(Theme.text)
                Spacer()
                Button("Done") { model.showsHistory = false }.controlSize(.small)
            }
            .padding(.horizontal, 2 * Theme.unit)
            .frame(height: 5 * Theme.unit)
            Hairline()
            if !store.hasHistory {
                message("This server keeps no history. It starts with the next version of the server.")
            } else if shown.isEmpty {
                message("Nothing has happened yet.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1.5 * Theme.unit) {
                        ForEach(shown) { entry in
                            Button { model.select(entry.paneID) } label: {
                                StepLine(entry: entry, name: name(entry), now: now)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!store.rows.contains { $0.id == entry.paneID })
                        }
                    }
                    .padding(2 * Theme.unit)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .background(Theme.window)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History of this session")
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.rowText).foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center).padding(3 * Theme.unit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
