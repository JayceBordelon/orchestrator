import AppKit
import BuildCore
import SwiftUI

/// Who works for master, who waits on the user, and what each one does.
struct AgentsColumn: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?

    private var waiting: [AgentRow] { store.waiting }
    private var active: [AgentRow] {
        store.rows.filter { $0.state != .needsYou && $0.state != .done }
    }
    private var done: [AgentRow] { store.rows.filter { $0.state == .done } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if store.rows.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(waiting) { row in
                            NeedsYouCard(model: model, store: store, row: row, now: now)
                                .padding(.horizontal, Theme.unit)
                                .padding(.top, Theme.unit)
                        }
                        if !waiting.isEmpty { Spacer().frame(height: Theme.unit) }
                        ForEach(active) { row in
                            AgentRowView(model: model, row: row, now: now)
                            Hairline().padding(.leading, 2 * Theme.unit)
                        }
                        if !done.isEmpty { doneSection }
                    }
                }
                // Rows do not move while the pointer is over them.
                .onHover { store.frozen = $0 }
            }
        }
        .background(Theme.window)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    private var header: some View {
        HStack(spacing: Theme.unit) {
            Text("Agents").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            // The short form counts only what is in motion or waits.
            ViewThatFits(in: .horizontal) {
                Text(summary(RowState.allCases))
                Text(summary([.needsYou, .failed, .working]))
                Text("\(store.rows.count)")
            }
            .font(.rowSmall).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .padding(.horizontal, 2 * Theme.unit)
        .frame(height: 5 * Theme.unit)
    }

    private func summary(_ states: [RowState]) -> String {
        states.compactMap { state in
            let count = store.count(state)
            return count == 0 ? nil : "\(count) \(state.word)"
        }.joined(separator: ", ")
    }

    private var empty: some View {
        VStack(spacing: Theme.unit) {
            Text("No agents yet").font(.rowTitle).foregroundStyle(Theme.text)
            Text("Ask master for work. The agents it starts appear here.")
                .font(.rowText).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .padding(3 * Theme.unit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.doneExpanded.toggle()
            } label: {
                HStack(spacing: Theme.unit) {
                    Image(systemName: model.doneExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 10)
                    Text("\(done.count) done").font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 2 * Theme.unit)
                .frame(height: 4 * Theme.unit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(done) { row in
                if model.doneExpanded {
                    AgentRowView(model: model, row: row, now: now)
                } else {
                    DoneLine(model: model, row: row)
                }
                Hairline().padding(.leading, 2 * Theme.unit)
            }
        }
    }
}

/// A finished agent on one line: its name and its result.
private struct DoneLine: View {
    @ObservedObject var model: AppModel
    let row: AgentRow
    @State private var hovered = false

    var body: some View {
        Button { model.toggle(row.id) } label: {
            HStack(spacing: Theme.unit) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 10))
                    .foregroundStyle(Theme.color(.done))
                Text(row.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).layoutPriority(1)
                Text(row.activity).font(.rowText).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2 * Theme.unit)
            .frame(height: 4 * Theme.unit)
            .background(
                model.open.contains(row.id) ? Theme.selected : hovered ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(row.name), done. \(row.activity)")
    }
}

struct AgentRowView: View {
    @ObservedObject var model: AppModel
    let row: AgentRow
    var now: Date?
    @State private var hovered = false

    var body: some View {
        Button { model.toggle(row.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Theme.unit) {
                    Text(row.name).font(.rowTitle).foregroundStyle(Theme.text).lineLimit(1)
                    StateLabel(state: row.state)
                    Spacer(minLength: 0)
                    Elapsed(since: row.since, now: now)
                }
                if !row.task.isEmpty {
                    Text(row.task).font(.rowText).foregroundStyle(Theme.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !row.activity.isEmpty {
                    Text(row.activity).font(.rowText).foregroundStyle(Theme.muted).lineLimit(1)
                }
                HStack(spacing: Theme.unit) {
                    Text(row.place).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if row.number < 9 { Text("⌘\(row.number + 1)") }
                }
                .font(.rowSmall).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 2 * Theme.unit)
            .padding(.vertical, 1.5 * Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                model.open.contains(row.id) ? Theme.selected : hovered ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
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

    var body: some View {
        if let now {
            label(now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        }
    }

    private func label(_ now: Date) -> some View {
        Text(Clock.short(now.timeIntervalSince(since)))
            .font(.rowSmall.monospacedDigit()).foregroundStyle(Theme.muted).fixedSize()
    }
}

/// A question with its exact text. Only a click here or a key in the agent's
/// own terminal answers it.
struct NeedsYouCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    let row: AgentRow
    var now: Date?
    @State private var textHeight: CGFloat = 0

    static let maxTextHeight: CGFloat = 240

    private struct HeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.unit) {
            HStack(spacing: Theme.unit) {
                Text(row.name).font(.rowTitle).foregroundStyle(Theme.text).lineLimit(1)
                StateLabel(state: .needsYou)
                Spacer(minLength: 0)
                Elapsed(since: row.since, now: now)
            }
            if let question = row.question {
                if !question.text.isEmpty {
                    // Cut text must look cut: what is agreed to has to be read.
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(question.text.joined(separator: "\n"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(GeometryReader { proxy in
                                Color.clear.preference(
                                    key: HeightKey.self, value: proxy.size.height)
                            })
                    }
                    .frame(height: min(max(textHeight, 16), Self.maxTextHeight))
                    .onPreferenceChange(HeightKey.self) { textHeight = $0 }
                    if textHeight > Self.maxTextHeight {
                        Text("There is more above the answers. Scroll to read all of it.")
                            .font(.rowSmall).foregroundStyle(Theme.color(.needsYou))
                    }
                }
                VStack(spacing: 4) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                            Text("\(index + 1)").font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Theme.muted)
                            Text(option).font(.rowText).foregroundStyle(Theme.text)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Theme.unit)
                        .padding(.vertical, 6)
                        .background(Theme.button)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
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
            } else {
                Text("Open it to read the question.").font(.rowText).foregroundStyle(Theme.muted)
            }
            HStack {
                Text(row.place).font(.rowSmall).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button(model.open.contains(row.id) ? "Hide terminal" : "Open terminal") {
                    model.toggle(row.id)
                }
                .buttonStyle(.link).font(.rowSmall)
            }
        }
        .padding(1.5 * Theme.unit)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.color(.needsYou), lineWidth: 1))
        .background(CardVisibility(store: store, row: row))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name) needs you")
    }
}

/// Tells the guard which question is drawn, and that it left.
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
