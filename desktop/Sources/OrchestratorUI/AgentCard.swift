import AppKit
import OrchestratorCore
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

    /// The small form has the name and the state.
    var hasNote = true

    private var showsTask: Bool { hasNote && width >= Stage.withTask * scale }

    /// The height of the card, with nothing when its own is asked for.
    var height: CGFloat?

    /// How many lines each text gets. The name and the state come first, then whose
    /// agent it is, what it says, then its task. Only whole lines are shown.
    private var shares: (name: CGFloat?, made: Int, task: Int, note: Int) {
        guard let height else { return (nil, hasNote ? .max : 0, showsTask ? .max : 0, .max) }
        let inset = AgentCard.inset(width, scale)
        let line = Lines.lineHeight(.body) * scale, small = Lines.lineHeight(.small) * scale
        func count(_ text: String, _ style: TextStyle) -> Int {
            text.isEmpty ? 0 : Lines.layout(text, style: style, scale: scale, room: room).lines.count
        }
        var left = height - inset.top - inset.bottom + 1
        left -= CGFloat(count(word, .body)) * line
        // A name has up to three lines before what it says has any.
        let name = max(min(left, 3 * line), line)
        let drawn = Lines.layout(row.shownName, style: .title, scale: scale, room: room, tall: name)
        left -= CGFloat(drawn.lines.count) * Lines.drawnHeight(drawn, .title, scale, name)
        let lines = Lines.layout(Self.made(row), style: .small, scale: scale, room: room).lines.count
        let made = hasNote && !Self.made(row).isEmpty && left >= CGFloat(lines) * small ? lines : 0
        left -= CGFloat(made) * small
        let note = max(0, min(count(self.note, .small), Int(left / small)))
        left -= CGFloat(note) * small + 2
        let task = showsTask ? max(0, min(count(row.task, .body), Int(left / line))) : 0
        return (name, made, task, note)
    }

    private var word: String { isNew ? "starting" : row.word }

    var body: some View {
        let shares = shares
        VStack(alignment: .leading, spacing: 0) {
            Lines(text: row.shownName, style: .title, room: room, tall: shares.name)
            StateLabel(state: row.state, word: word, room: room)
            if shares.made > 0, !Self.made(row).isEmpty { Lines(text: Self.made(row), style: .small, color: Theme.muted, room: room) }
            if shares.task > 0, !row.task.isEmpty { Lines(text: row.task, room: room, most: shares.task).padding(.top, 2) }
            if shares.note > 0, !note.isEmpty {
                Lines(text: note, style: .small, color: Theme.muted, room: room, most: shares.note)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// As tall as its texts are in whole, with the insets of a card.
    static func natural(_ row: AgentRow, width: CGFloat, scale: CGFloat, notes: Bool = true) -> CGFloat {
        let inset = AgentCard.inset(width, scale)
        let room = width - inset.leading - inset.trailing
        func tall(_ text: String, _ style: TextStyle) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let lines = Lines.layout(text, style: style, scale: scale, room: room).lines.count
            return CGFloat(lines) * Lines.lineHeight(style) * scale
        }
        let showsTask = width >= Stage.withTask * scale
        let task = notes && showsTask && !row.task.isEmpty ? tall(row.task, .body) + 2 : 0
        return inset.top + inset.bottom + min(tall(row.shownName, .title), 3 * Lines.lineHeight(.title) * scale) + tall(row.word, .body) + (notes ? tall(made(row), .small) : 0) + task
            + (notes ? tall(note(row, showsTask: showsTask), .small) : 0)
    }

    /// Nothing was asked of it yet.
    private var isNew: Bool { row.state == .working && row.prompt == nil && row.task.isEmpty && row.activity.isEmpty }

    private var note: String { hasNote ? Self.note(row, showsTask: showsTask) : "" }

    /// Whose agent it is, when another agent made it.
    static func made(_ row: AgentRow) -> String { row.parentName.map { "agent of \($0)" } ?? "" }

    static func note(_ row: AgentRow, showsTask: Bool) -> String {
        switch row.state {
        case .needsYou: row.question?.gist ?? ""
        case .done: row.activity.isEmpty ? (showsTask ? "" : row.task) : row.activity
        case .working:
            if let progress = row.progress, !progress.now.isEmpty {
                progress.still > 0 ? "\(progress.now). Not moved for \(progress.still) min." : progress.now
            } else if let progress = row.progress, progress.still > 0 {
                "Not moved for \(progress.still) min."
            } else {
                row.activity
            }
        case .failed, .idle, .ended: row.activity
        }
    }
}

/// An agent in one line: its state as a dot, and its name.
struct AgentChip: View {
    let row: AgentRow
    let width: CGFloat
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(Theme.color(row.state)).frame(width: 8, height: 8)
            Lines(text: row.shownName, style: .title, room: max(width - 34, 20), most: 1)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// How far an agent is, as a fine line at the foot of its card. It takes no height.
struct ProgressLine: View {
    let progress: AgentProgress
    let state: RowState
    let room: CGFloat

    var body: some View {
        let steps = progress.steps(most: max(Int(room / 6), 1))
        Group {
            if steps.isEmpty {
                GeometryReader { proxy in
                    Capsule().fill(Theme.button)
                    Capsule().fill(Theme.color(.done))
                        .frame(width: proxy.size.width * min(1, CGFloat(progress.done) / CGFloat(max(progress.total, 1))))
                }
            } else {
                HStack(spacing: 2) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in Capsule().fill(color(step)) }
                }
            }
        }
        .frame(width: max(room, 1), height: 3)
        .accessibilityHidden(true)
    }

    private func color(_ step: AgentProgress.Step) -> Color {
        switch step {
        case .done: Theme.color(.done)
        // Not done yet, so it is less than one that is.
        case .current: (state == .needsYou ? Theme.color(.needsYou) : Theme.color(.working)).opacity(0.45)
        case .blocked: Theme.color(.needsYou)
        case .open, .unknown: Theme.button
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
    /// Of the row, so only whole lines are shown.
    var height: CGFloat?
    var form = WindowLayout.Row.cards

    /// The width at which no state and no word of a note breaks inside
    /// a word. A name never sets it, it gets smaller or loses its middle.
    static func leastWidth(_ rows: [AgentRow], scale: CGFloat, notes: Bool) -> CGFloat {
        func wide(_ text: String, _ style: TextStyle) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: style.nsFont(scale)]).width
        }
        func card(_ text: CGFloat) -> CGFloat { min((text + 24).rounded(.up) + 1, 180 * max(scale, 1)) }
        let states = RowState.allCases.flatMap { $0.word.split(separator: " ") }.map { wide(String($0), .body) }
        let base = max(Stage.narrowest, card(states.max() ?? 0))
        guard notes else { return base }
        let words = rows.flatMap { row in
            Fit.parts(AgentCardText.note(row, showsTask: false)).map { wide($0 + "-", .small) }
        }
        return max(base, card(words.filter { $0 < 150 * scale }.max() ?? 0))
    }

    var body: some View {
        Button(action: act) {
            // What has no room is told by the last line and opens in full.
            Group {
                if form == .chips {
                    AgentChip(row: row, width: width, scale: scale)
                } else {
                    AgentCardText(row: row, width: width, scale: scale, hasNote: form == .cards, height: height)
                        .padding(Self.inset(width, scale))
                }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottom) {
                if form != .chips, let progress = row.progress, row.state != .done {
                    ProgressLine(progress: progress, state: row.state, room: width - Self.inset(width, scale).leading * 2)
                        .padding(.bottom, 6)
                }
            }
            .opacity(row.state == .done ? Theme.doneInk(scheme == .dark) : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(spoken)
        .accessibilityAction(.default, act)
    }

    /// In full, also what had no room.
    var hint: String {
        let time = Clock.short((now ?? Date()).timeIntervalSince(row.since))
        let parts: [String] = [row.shownName, "\(row.word) for \(time)", AgentCardText.made(row), row.task, AgentCardText.note(row, showsTask: true)]
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// An agent is shown. One that asks is answered at the orchestrator.
    private func act() {
        if row.state == .needsYou { model.askAbout(row.id) } else { model.toggle(row.id) }
    }

    var spoken: String {
        if row.state == .needsYou { return "\(row.shownName) needs you. Goes to your message." }
        let time = Clock.short((now ?? Date()).timeIntervalSince(row.since))
        return "\(row.shownName), \(row.word) for \(time). \(row.parentName.map { "An agent of \($0). " } ?? "")\(row.task) \(row.activity) \(row.place)"
    }
}
