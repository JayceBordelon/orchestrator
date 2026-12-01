import BuildCore
import SwiftUI

/// What a card says. The card around it stays, this changes.
struct AgentCardText: View {
    let row: AgentRow
    var now: Date?
    let showsTask: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Fit(row.name, .title)
            HStack(alignment: .firstTextBaseline, spacing: Theme.unit / 2) {
                StateLabel(state: row.state)
                Spacer(minLength: 0)
                if showsTask { Elapsed(since: row.since, now: now) }
            }
            if showsTask, !row.task.isEmpty { Crossing(text: row.task, color: Theme.muted) }
            if !note.isEmpty { Crossing(text: note, style: .small) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var note: String {
        switch row.state {
        case .needsYou: ""
        case .done: row.activity.isEmpty ? (showsTask ? "" : row.task) : row.activity
        case .failed, .working, .idle: row.activity
        }
    }
}

/// An agent: one card in every state.
struct AgentCard: View {
    static let inset: CGFloat = 12

    @ObservedObject var model: AppModel
    let row: AgentRow
    var now: Date?
    let showsTask: Bool

    var body: some View {
        Button(action: act) {
            // More than the row gives it scrolls, it is never cut.
            ViewThatFits(in: .vertical) {
                text
                ScrollView(.vertical, showsIndicators: false) { text }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(Card(kind: kind, selected: model.open.contains(row.id), hasGlass: false))
        }
        .buttonStyle(.plain)
        .help(row.task)
        .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
        .contextMenu { Button("Show terminal") { model.select(row.id) } }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(spoken)
        .accessibilityAction(.default, act)
    }

    private var text: some View {
        AgentCardText(row: row, now: now, showsTask: showsTask).padding(Self.inset)
    }

    /// An agent is shown. One that asks is answered at the orchestrator.
    private func act() {
        if row.state == .needsYou { model.askAbout(row.id) } else { model.toggle(row.id) }
    }

    private var kind: Card.Kind {
        switch row.state {
        case .needsYou: .needsYou
        case .working: .working
        case .done: .done
        case .failed, .idle: .plain
        }
    }

    private var spoken: String {
        if row.state == .needsYou { return "\(row.name) needs you. Goes to your message." }
        let time = Clock.short((now ?? Date()).timeIntervalSince(row.since))
        return "\(row.name), \(row.state.word) for \(time). \(row.task) \(row.activity) \(row.place)"
    }
}
