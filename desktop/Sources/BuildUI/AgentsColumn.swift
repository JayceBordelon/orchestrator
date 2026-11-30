import AppKit
import BuildCore
import SwiftUI

/// Who works for master, who waits on the user, and what each one does.
struct AgentsColumn: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?

    private var active: [AgentRow] {
        store.rows.filter { $0.state != .needsYou && $0.state != .done }
    }
    private var done: [AgentRow] { store.rows.filter { $0.state == .done } }

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.rows.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.unit) {
                        ForEach(store.waiting) { row in
                            NeedsYouCard(model: model, store: store, row: row, now: now)
                        }
                        ForEach(active) { row in AgentRowView(model: model, row: row, now: now) }
                        if !done.isEmpty { doneSection }
                    }
                    .padding(.horizontal, 1.5 * Theme.unit)
                    .padding(.bottom, 1.5 * Theme.unit)
                }
                // Rows do not move while the pointer is over them.
                .onHover { store.frozen = $0 }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    private var header: some View {
        HStack(spacing: Theme.unit) {
            Fit("Agents", .title, lines: 1).layoutPriority(1)
            Spacer(minLength: Theme.unit)
            // The short form counts only what is in motion or waits.
            ViewThatFits(in: .horizontal) {
                count(RowState.allCases)
                count([.needsYou, .failed, .working])
                Fit("\(store.rows.count)", .small, color: Theme.muted, lines: 1, tip: summary(RowState.allCases))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 2 * Theme.unit)
        .frame(minHeight: 6 * Theme.unit)
    }

    private func count(_ states: [RowState]) -> some View {
        Fit(summary(states), .small, color: Theme.muted, lines: 1, tip: summary(RowState.allCases))
            .fixedSize()
    }

    private func summary(_ states: [RowState]) -> String {
        states.compactMap { state in
            let count = store.count(state)
            return count == 0 ? nil : "\(count) \(state.word)"
        }.joined(separator: ", ")
    }

    private var empty: some View {
        VStack(spacing: 1.5 * Theme.unit) {
            MarkView(height: 44)
            Fit("No agents yet", .title)
            Fit("Ask master for work. The agents it starts appear here.", color: Theme.muted, lines: 4)
                .multilineTextAlignment(.center)
        }
        .padding(3 * Theme.unit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Closed it is one line. Open it has one line for each, with its result.
    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { model.doneExpanded.toggle() } label: {
                HStack(spacing: Theme.unit) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(model.doneExpanded ? 90 : 0))
                        .foregroundStyle(Theme.muted)
                    Fit("\(done.count) done", .body, color: Theme.muted, lines: 1)
                        .layoutPriority(1)
                    if !model.doneExpanded {
                        Fit(done.map(\.name).joined(separator: ", "), .small, color: Theme.muted, lines: 1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 1.5 * Theme.unit)
                .frame(minHeight: 4 * Theme.unit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if model.doneExpanded {
                ForEach(done) { row in DoneLine(model: model, row: row) }
            }
        }
    }
}

/// The surface of a row: quiet, and only there for the pointer or selection.
private struct RowSurface: ViewModifier {
    let selected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Theme.selected : hovered ? Theme.hover : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onHover { hovered = $0 }
    }
}

/// A finished agent: its name and its result.
private struct DoneLine: View {
    @ObservedObject var model: AppModel
    let row: AgentRow

    var body: some View {
        Button { model.toggle(row.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.unit) {
                    Fit(row.name, .title, lines: 1)
                    StateLabel(state: .done).layoutPriority(1)
                    Spacer(minLength: 0)
                }
                Fit(row.activity.isEmpty ? row.task : row.activity, color: Theme.muted)
            }
            .padding(.horizontal, 1.5 * Theme.unit)
            .padding(.vertical, Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(RowSurface(selected: model.open.contains(row.id)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.name), done. \(row.activity)")
    }
}

struct AgentRowView: View {
    @ObservedObject var model: AppModel
    let row: AgentRow
    var now: Date?

    var body: some View {
        Button { model.toggle(row.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Theme.unit) {
                    Fit(row.name, .title, lines: 1)
                    StateLabel(state: row.state).layoutPriority(1)
                    Spacer(minLength: 0)
                    Elapsed(since: row.since, now: now).layoutPriority(1)
                }
                if !row.task.isEmpty { Fit(row.task, tip: row.prompt ?? row.task) }
                if !row.activity.isEmpty { Fit(row.activity, color: Theme.muted) }
                HStack(spacing: Theme.unit) {
                    if !row.place.isEmpty { Fit(row.place, .small, color: Theme.muted, lines: 1) }
                    Spacer(minLength: 0)
                    if row.number < 9 {
                        Fit("⌘\(row.number + 1)", .small, color: Theme.muted, lines: 1)
                            .fixedSize().layoutPriority(1)
                    }
                }
            }
            .padding(1.5 * Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(RowSurface(selected: model.open.contains(row.id)))
            .probe("row", group: row.number)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            "\(row.name), \(row.state.word) for \(Clock.short((now ?? Date()).timeIntervalSince(row.since))). "
                + "\(row.task) \(row.activity) \(row.place)")
        .accessibilityAction { model.toggle(row.id) }
    }
}

/// The time in a state. It ticks on its own, so rows do not have to.
struct Elapsed: View {
    let since: Date
    var now: Date?
    @Environment(\.textScale) private var scale

    var body: some View {
        if let now {
            label(now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        }
    }

    private func label(_ now: Date) -> some View {
        Text(Clock.short(now.timeIntervalSince(since)))
            .font(TextStyle.small.font(scale).monospacedDigit()).foregroundStyle(Theme.muted)
            .fixedSize().probe("time")
    }
}

/// A question with its exact text. Only a click here or a key in the agent's
/// own terminal answers it, and `AnswerGuard` judges both.
struct NeedsYouCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    let row: AgentRow
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var textHeight: CGFloat = 0

    static let maxTextHeight: CGFloat = 240

    private struct HeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1.25 * Theme.unit) {
            HStack(spacing: Theme.unit) {
                Fit(row.name, .title, lines: 1)
                StateLabel(state: .needsYou).layoutPriority(1)
                Spacer(minLength: 0)
                Elapsed(since: row.since, now: now).layoutPriority(1)
            }
            if let question = row.question {
                if !question.text.isEmpty { text(question) }
                VStack(spacing: 6) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                        choice(index, option, question)
                    }
                }
            } else {
                Fit("Open the terminal to read the question.", color: Theme.muted)
            }
            HStack(spacing: Theme.unit) {
                if !row.place.isEmpty { Fit(row.place, .small, color: Theme.muted, lines: 1) }
                Spacer(minLength: 0)
                Button { model.toggle(row.id) } label: {
                    Fit(model.open.contains(row.id) ? "Hide terminal" : "Open terminal", .small,
                        color: Theme.color(.working), lines: 1).fixedSize()
                }
                .buttonStyle(.plain).layoutPriority(1)
            }
        }
        .padding(1.5 * Theme.unit)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.color(.needsYou).opacity(0.08)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.color(.needsYou).opacity(0.7), lineWidth: 1))
        .probe("row", group: row.number)
        .background(CardVisibility(store: store, row: row))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name) needs you")
    }

    /// Cut text must look cut: what is agreed to has to be read.
    @ViewBuilder private func text(_ question: Question) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            Text(question.text.joined(separator: "\n"))
                .font(TextStyle.mono.font(scale))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: HeightKey.self, value: proxy.size.height)
                    })
        }
        .frame(height: min(max(textHeight, 16), Self.maxTextHeight))
        .onPreferenceChange(HeightKey.self) { textHeight = $0 }
        if textHeight > Self.maxTextHeight {
            Fit("There is more above the answers. Scroll to read all of it.", .small, color: Theme.color(.needsYou))
        }
    }

    private func choice(_ index: Int, _ option: String, _ question: Question) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
            Fit("\(index + 1)", .small, color: Theme.muted, lines: 1).fixedSize()
            // An answer is shown whole, whatever its length.
            Fit(option, lines: 20)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 1.25 * Theme.unit)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.button))
        .accessibilityHidden(true)
        .overlay(
            ChoiceArea(
                label: "Choice \(index + 1), \(option). Open the terminal to answer with a key.",
                fingerprint: question.fingerprint
            ) { source in
                Task { await store.answer(row, option: index, source: source) }
            })
    }
}

/// Tells the guard which question is drawn, and that it left or moved.
private struct CardVisibility: View {
    @ObservedObject var store: SessionStore
    let row: AgentRow

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { show() }
                .onChange(of: row.question?.fingerprint) { show() }
                .onChange(of: proxy.frame(in: .global)) {
                    store.answers.moved(row.id, at: ProcessInfo.processInfo.systemUptime)
                }
                .onDisappear { store.answers.hide(row.id) }
        }
    }

    private func show() {
        guard let question = row.question else { return store.answers.hide(row.id) }
        store.answers.show(
            row.id, fingerprint: question.fingerprint, at: ProcessInfo.processInfo.systemUptime)
    }
}
