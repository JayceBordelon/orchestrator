import AppKit
import BuildCore
import SwiftUI

/// What a card says. The card around it stays, this changes.
struct AgentCardText: View {
    let row: AgentRow
    /// Of the card around it, which decides what there is room for.
    let width: CGFloat
    let scale: CGFloat

    @Environment(\.mayEase) private var mayEase

    private var room: CGFloat {
        let inset = AgentCard.inset(width, scale)
        return width - inset.leading - inset.trailing
    }

    private var showsTask: Bool { width >= Stage.withTask * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Lines(text: row.name, style: .title, room: room)
            StateLabel(state: row.state, word: isNew ? "starting" : nil, room: room)
            if showsTask, !row.task.isEmpty { Lines(text: row.task, room: room).padding(.top, 2) }
            if !note.isEmpty { Lines(text: note, style: .small, color: Theme.muted, room: room) }
        }
        .animation(mayEase ? .easeInOut(duration: Theme.Motion.settle) : nil, value: row)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Nothing was asked of it yet.
    private var isNew: Bool { row.state == .working && row.prompt == nil && row.task.isEmpty && row.activity.isEmpty }

    private var note: String { Self.note(row, showsTask: showsTask) }

    static func note(_ row: AgentRow, showsTask: Bool) -> String {
        switch row.state {
        case .needsYou: row.question?.gist ?? ""
        case .done: row.activity.isEmpty ? (showsTask ? "" : row.task) : row.activity
        case .failed, .working, .idle: row.activity
        }
    }
}

/// An agent: one card in every state.
struct AgentCard: View {
    static func inset(_ width: CGFloat, _ scale: CGFloat) -> EdgeInsets {
        let side: CGFloat = width >= Stage.withTask * scale ? 17 : 12
        let top: CGFloat = side == 17 ? 14 : 13
        return EdgeInsets(top: top, leading: side, bottom: top, trailing: side)
    }


    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: AppModel
    let row: AgentRow
    var now: Date?
    let width: CGFloat
    let scale: CGFloat

    /// The width at which no state, no name and no word of a note breaks inside
    /// a word. Names that are one endless word break after all. Where every card
    /// has its place in the row, a long word of a note does not make it scroll.
    static func leastWidth(_ rows: [AgentRow], scale: CGFloat, inner: CGFloat) -> CGFloat {
        func wide(_ text: String, _ style: TextStyle) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: style.nsFont(scale)]).width
        }
        func card(_ text: CGFloat) -> CGFloat { min((text + 24).rounded(.up) + 1, 180 * max(scale, 1)) }
        let states = RowState.allCases.flatMap { $0.word.split(separator: " ") }.map { wide(String($0), .body) }
        let names = rows.flatMap { Fit.parts($0.name) }.map { wide($0, .title) }
        let base = max(Stage.narrowest, card(max(states.max() ?? 0, names.max() ?? 0)))
        let words = rows.flatMap { row in
            AgentCardText.note(row, showsTask: false).split(whereSeparator: \.isWhitespace).map { wide(String($0), .small) }
        }
        let needed = max(base, card(words.filter { $0 < 150 * scale }.max() ?? 0))
        let shared = Stage.cardWidth(count: rows.count, inner: inner, least: 0)
        return shared >= base ? max(base, min(needed, shared)) : needed
    }

    var body: some View {
        Button(action: act) {
            // More than the row gives it scrolls, it is never cut.
            ViewThatFits(in: .vertical) {
                text
                // It goes out softly at the foot, so one sees that there is more.
                ScrollView(.vertical, showsIndicators: false) { text.padding(.bottom, Theme.fade) }
                    .mask {
                        VStack(spacing: 0) {
                            Theme.black
                            LinearGradient(colors: [Theme.black, Theme.clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: Theme.fade)
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(row.state == .done ? Theme.doneInk(scheme == .dark) : 1)
            .contentShape(Rectangle())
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
        AgentCardText(row: row, width: width, scale: scale).padding(Self.inset(width, scale))
    }

    /// An agent is shown. One that asks is answered at the orchestrator.
    private func act() {
        if row.state == .needsYou { model.askAbout(row.id) } else { model.toggle(row.id) }
    }

    private var spoken: String {
        if row.state == .needsYou { return "\(row.name) needs you. Goes to your message." }
        let time = Clock.short((now ?? Date()).timeIntervalSince(row.since))
        return "\(row.name), \(row.state.word) for \(time). \(row.task) \(row.activity) \(row.place)"
    }
}
