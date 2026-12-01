import AppKit
import BuildCore
import SwiftUI

/// What a card says. The card around it stays, this changes.
struct AgentCardText: View {
    let row: AgentRow
    var now: Date?
    /// Of the card around it, which decides what there is room for.
    let width: CGFloat
    let scale: CGFloat

    private var showsTask: Bool { width >= Stage.withTask * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Fit(row.name, .title)
            HStack(alignment: .firstTextBaseline, spacing: Theme.unit / 2) {
                StateLabel(state: row.state, hasSymbol: width >= Stage.withSymbol * scale)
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
        // The whole question, with its own line breaks.
        case .needsYou: row.question?.text.filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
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
    let width: CGFloat
    let scale: CGFloat

    /// The width at which no state and no name breaks inside a word. Names that
    /// are one endless word break after all.
    static func leastWidth(_ rows: [AgentRow], scale: CGFloat) -> CGFloat {
        func wide(_ text: String, _ size: CGFloat) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size * scale, weight: .semibold)])
                .width
        }
        let states = RowState.allCases.flatMap { $0.word.split(separator: " ") }.map { wide(String($0), 11.5) }
        let names = rows.flatMap { Fit.parts($0.name) }.map { wide($0, 13.5) }
        let longest = max(states.max() ?? 0, names.max() ?? 0)
        return min(max(Stage.narrowest, (longest + 2 * inset + 2).rounded(.up)), 180 * max(scale, 1))
    }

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
        AgentCardText(row: row, now: now, width: width, scale: scale).padding(Self.inset)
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
