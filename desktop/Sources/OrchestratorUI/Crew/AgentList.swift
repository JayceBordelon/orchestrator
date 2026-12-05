import AppKit
import OrchestratorCore
import SwiftUI

/// The agents beside the conversation, one row each. Who needs you is on top.
struct AgentList: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?
    @Environment(\.textScale) private var scale
    /// AppKit keeps a record in a scroll view's container of every drawing view SwiftUI
    /// puts there, one for each text that changed, and frees them only with the
    /// container. After this many changes the list gets a new scroll view, while the
    /// pointer is not on it and no button is down (the growth test, kept/desktop/growth).
    static let renewAfter = 300
    @State private var generation = 0
    @State private var changes = 0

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
                            .overlay(alignment: .bottomTrailing) {
                                if let windows = AppModel.agentWindows {
                                    AgentWindowButton(windows: windows, row: row, hovered: model.hovered == row.id, scale: scale)
                                }
                            }
                            .contextMenu {
                                if let windows = AppModel.agentWindows, windows.canShow(row) {
                                    Button("Show Its Window") { windows.show(row.id) }
                                }
                                Button("Show What It Says") { model.select(row.id) }
                            }
                    }
                    if store.rows.isEmpty {
                        SwiftUI.Text("No agents yet. Ask the orchestrator for work and they show here.")
                            .font(Crew.small(scale)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 18).padding(.top, 6)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
            .id(generation)
            .onChange(of: store.rows) { renewWhenQuiet() }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    private func renewWhenQuiet() {
        changes += 1
        guard changes >= Self.renewAfter, model.hovered == nil, NSEvent.pressedMouseButtons == 0 else { return }
        changes = 0
        generation += 1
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
    @Environment(\.mayEase) private var mayEase

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    StateDot(state: row.state).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    SwiftUI.Text(row.shownName).font(Crew.font(14, scale, .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    if let model = row.model { ModelTag(name: model) }
                    Spacer(minLength: 4)
                    // Always the same views, only paused: a view put in and taken out on every
                    // change of state leaves a record in AppKit for good (the growth test).
                    TimelineView(.animation(minimumInterval: 1, paused: !(row.state == .working && now == nil))) { context in
                        label(now ?? context.date)
                    }
                }
                let sentence = Gist.of(row)
                SwiftUI.Text(sentence).font(Crew.small(scale)).foregroundStyle(row.state == .done ? Theme.muted : Theme.text.opacity(0.82))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 15)
                    .frame(height: sentence.isEmpty ? 0 : nil, alignment: .top)
                    .opacity(sentence.isEmpty ? 0 : 1)
                    .accessibilityHidden(sentence.isEmpty)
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
            guard needs, !TestRun.isOn, mayEase else { return }
            withAnimation(Stage.Motion.ease(Stage.Motion.panel)) { pulse = true }
            withAnimation(Stage.Motion.ease(Stage.Motion.wash)?.delay(Stage.Motion.panel)) { pulse = false }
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
            let time = timed ? Clock.live(max(now.timeIntervalSince(row.since), 0)) : nil
            word = time.map { "\(live) \($0)" } ?? live
        }
        guard let progress = row.progress, progress.total > 0, row.state != .done else { return word }
        return "\(word) \(progress.words)"
    }
}

/// The state as a dot, a ring, or the turning glyph while it works. One set of views
/// for every state, only their opacity changes: a view put in and taken out for each
/// change leaves a record in AppKit's parent view that is never freed.
struct StateDot: View {
    let state: RowState

    var body: some View {
        let ring = state == .done || state == .idle || state == .ended
        let working = state == .working
        ZStack {
            Circle().fill(Theme.color(state)).opacity(!ring && !working ? 1 : 0)
            Circle().strokeBorder(Theme.color(state), lineWidth: Crew.ring).opacity(ring ? 1 : 0)
            Spinner(compact: true, active: working).opacity(working ? 1 : 0)
        }
        // One state crosses into the next, its color with it.
        .eased(Stage.Motion.quick, value: state)
        .frame(width: Crew.dot, height: Crew.dot)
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
                    .frame(width: Self.width(done: done, total: total, room: proxy.size.width))
                    // It eases to its new length, and its color crosses with the state.
                    .eased(Stage.Motion.panel, value: Share(done: done, total: total))
                    .eased(Stage.Motion.quick, value: state)
            }
        }
        .frame(height: 3)
        .accessibilityLabel("\(done) of \(total) done")
    }

    private struct Share: Equatable { let done, total: Int }

    /// How long the filled part is in the room there is. It never shrinks below a
    /// stub once something is done.
    static func width(done: Int, total: Int, room: CGFloat) -> CGFloat {
        max(total > 0 ? room * CGFloat(min(done, total)) / CGFloat(total) : 0, done > 0 ? 3 : 0)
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

/// On an agent's row: brings the window of that agent forward, or opens it again after
/// it was closed. Quiet until the row is under the pointer, and lit while the window is open.
struct AgentWindowButton: View {
    @ObservedObject var windows: AgentWindows
    let row: AgentRow
    let hovered: Bool
    let scale: CGFloat

    var body: some View {
        let isOpen = windows.site(pane: row.id) != nil
        let shows = windows.canShow(row) && (hovered || isOpen)
        Button { windows.show(row.id) } label: {
            Image(systemName: "macwindow").font(Crew.font(11, scale, .medium))
                .foregroundStyle(isOpen ? Theme.accent : Theme.muted)
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: Stage.Radius.tag, style: .continuous).fill(Theme.panel.opacity(hovered ? 0.9 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 8).padding(.bottom, 6)
        .opacity(shows ? 1 : 0)
        .allowsHitTesting(shows)
        .accessibilityHidden(!shows)
        .eased(Stage.Motion.quick, value: shows)
        .help(isOpen ? "Bring \(row.shownName)'s window forward" : "Open \(row.shownName)'s window")
        .accessibilityLabel(isOpen ? "Bring \(row.shownName)'s window forward" : "Open \(row.shownName)'s window")
    }
}
