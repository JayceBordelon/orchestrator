import OrchestratorCore
import SwiftUI

/// The agents beside the conversation, one row each. Who needs you is on top.
struct AgentList: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SwiftUI.Text("AGENTS").font(Crew.font(11, scale, .semibold)).kerning(0.8).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                let waiting = store.waiting.count
                if waiting > 0 {
                    SwiftUI.Text("\(waiting) need\(waiting == 1 ? "s" : "") you").font(Crew.tiny(scale)).foregroundStyle(Theme.color(.needsYou))
                }
                SwiftUI.Text("\(store.rows.count)").font(Crew.font(11, scale, .semibold)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.text.opacity(0.07)))
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 8)
            .accessibilityElement(children: .combine)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(AgentList.ordered(store.rows)) { row in
                        AgentRowView(row: row, selected: model.open.contains(row.id), now: now) { model.toggle(row.id) }
                            .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
                    }
                    if store.rows.isEmpty {
                        SwiftUI.Text("No agents yet. Ask the orchestrator for work and they show here.")
                            .font(Crew.small(scale)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 18).padding(.top, 6)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    /// Who needs you first, then the rest as the store has them.
    static func ordered(_ rows: [AgentRow]) -> [AgentRow] {
        rows.filter { $0.state == .needsYou } + rows.filter { $0.state != .needsYou }
    }
}

struct AgentRowView: View {
    let row: AgentRow
    var selected = false
    var now: Date?
    let action: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hover = false
    @State private var pulse = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if row.state == .working {
                        Spinner(compact: true).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    } else {
                        StateDot(state: row.state).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    }
                    SwiftUI.Text(row.shownName).font(Crew.font(14, scale, .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    if let model = row.model { ModelTag(name: model) }
                    Spacer(minLength: 4)
                    if row.state == .working, now == nil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in label(context.date) }
                    } else {
                        label(now ?? Date())
                    }
                }
                let sentence = Gist.of(row)
                if !sentence.isEmpty {
                    SwiftUI.Text(sentence).font(Crew.small(scale)).foregroundStyle(row.state == .done ? Theme.muted : Theme.text.opacity(0.82))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 15)
                }
                if let progress = row.progress, progress.total > 0 {
                    ProgressBar(done: progress.done, total: progress.total, state: row.state).padding(.leading, 15).padding(.top, 2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous)
                    .fill(selected ? Theme.selected : (hover ? Theme.hover : .clear)))
            .background(
                RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous)
                    .fill(Theme.color(.needsYou).opacity(pulse ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .probe("row")
        .onHover { hover = $0 }
        // Who comes to need you lights once.
        .onChange(of: row.state == .needsYou) { _, needs in
            guard needs, !TestRun.isOn else { return }
            withAnimation(.easeOut(duration: Crew.Motion.rise)) { pulse = true }
            withAnimation(.easeIn(duration: Crew.Motion.fade).delay(0.35)) { pulse = false }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.shownName), \(row.model.map { "\($0), " } ?? "")\(row.state.word). \(Gist.of(row))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Claude Code's own word while it works ("Gestating…"), as one word with its dots.
    static func liveWord(_ row: AgentRow) -> String? {
        guard row.state == .working else { return nil }
        return row.live ?? (row.activity.hasSuffix("…") && !row.activity.contains(" ") ? row.activity : nil)
    }

    /// The state on the right. Where it does not fit, it says less rather than
    /// pushing the row out of the sidebar: first without its time, then the state alone.
    private func label(_ now: Date) -> some View {
        let color = row.state == .needsYou ? Theme.color(.needsYou) : row.state == .working ? Theme.accent : Theme.muted
        return ViewThatFits(in: .horizontal) {
            ForEach(Array([words(now), words(now, timed: false), row.state.word].enumerated()), id: \.offset) { _, text in
                SwiftUI.Text(text).font(Crew.tiny(scale)).foregroundStyle(color).lineLimit(1).fixedSize()
            }
        }
    }

    private func words(_ now: Date, timed: Bool = true) -> String {
        var word = row.state.word
        if row.state == .working {
            let live = Self.liveWord(row) ?? "working"
            word = timed ? "\(live) \(Clock.short(max(now.timeIntervalSince(row.since), 0)))" : live
        }
        guard let progress = row.progress, progress.total > 0, row.state != .done else { return word }
        return "\(word) \(progress.words)"
    }
}

struct StateDot: View {
    let state: RowState

    var body: some View {
        ZStack {
            if state == .done || state == .idle || state == .ended {
                Circle().strokeBorder(Theme.color(state), lineWidth: Crew.ring)
            } else {
                Circle().fill(Theme.color(state))
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

/// How far an agent says it is, as a thin bar.
struct ProgressBar: View {
    let done: Int
    let total: Int
    let state: RowState

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.text.opacity(0.09))
                Capsule().fill(state == .done ? Theme.color(.done) : (state == .needsYou ? Theme.color(.needsYou) : Theme.accent))
                    .frame(width: max(total > 0 ? proxy.size.width * CGFloat(min(done, total)) / CGFloat(total) : 0, done > 0 ? 3 : 0))
            }
        }
        .frame(height: 3)
        .accessibilityLabel("\(done) of \(total) done")
    }
}

/// In a narrow window the agents are chips over the conversation.
struct AgentChips: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @Environment(\.textScale) private var scale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AgentList.ordered(store.rows)) { row in
                    Button { model.toggle(row.id) } label: {
                        HStack(spacing: 6) {
                            StateDot(state: row.state)
                            SwiftUI.Text(row.shownName.count > 24 ? row.shownName.prefix(23) + "…" : row.shownName)
                                .font(Crew.font(13, scale, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                            if let progress = row.progress, progress.total > 0, row.state != .done {
                                SwiftUI.Text(progress.words).font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule().fill(model.open.contains(row.id) ? Theme.selected
                            : row.state == .needsYou ? Theme.color(.needsYou).opacity(0.14) : Theme.text.opacity(0.06)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(row.shownName), \(row.state.word)")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }
}
