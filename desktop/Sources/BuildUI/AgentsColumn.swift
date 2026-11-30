import AppKit
import BuildCore
import SwiftUI

/// Who works for master, who waits on the user, and what each one does.
struct AgentsColumn: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?

    /// While the pointer is over the column the rows it shows are kept, so
    /// nothing moves under it. Words of state still change.
    private var shown: [AgentRow] { calm.held ?? store.rows }
    private var active: [AgentRow] { shown.filter { $0.state != .done } }
    private var done: [AgentRow] { shown.filter { $0.state == .done } }
    @StateObject private var calm = Calm()
    @State private var height: CGFloat = 800
    @Environment(\.accessibilityReduceMotion) private var still

    /// Keeps the rows while the pointer rests or moves here, and lets go a
    /// moment after it stopped, so a question can not stay hidden.
    @MainActor
    final class Calm: ObservableObject {
        @Published private(set) var held: [AgentRow]?
        private var release: Task<Void, Never>?
        static let patience: Double = 6

        func pointer(_ rows: [AgentRow]) {
            if held == nil { held = rows }
            release?.cancel()
            release = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.patience))
                if !Task.isCancelled { self?.held = nil }
            }
        }

        func left() {
            release?.cancel()
            held = nil
        }
    }

    var body: some View {
        Group {
            if store.rows.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.unit) {
                        ForEach(active) { row in
                            if row.state == .needsYou {
                                NeedsYouCard(
                                    model: model, store: store, row: row, now: now, height: height)
                                    // A question is there at once.
                                    .transaction { $0.animation = nil }
                                    .transition(.identity)
                            } else {
                                AgentRowView(model: model, row: row, now: now)
                                    .transition(.eased)
                            }
                        }
                        if !done.isEmpty { doneSection.transition(.eased) }
                    }
                    .animation(
                        still || now != nil ? nil : .smooth(duration: Theme.Motion.card),
                        value: shown.map(\.id) + done.map(\.id))
                    .padding(.horizontal, 1.5 * Theme.unit)
                    .padding(.bottom, 1.5 * Theme.unit)
                }
                .port("@column")
                .onContinuousHover { phase in
                    switch phase {
                    case .active: calm.pointer(store.rows)
                    case .ended: calm.left()
                    }
                }
                .background(
                    GeometryReader { proxy in
                        Theme.clear.onAppear { height = proxy.size.height }
                            .onChange(of: proxy.size.height) { height = proxy.size.height }
                    })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Rows scroll under the glass of the header.
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    private var header: some View {
        Flow {
            Fit("Agents", .title)
        } trailing: {
            Fit(summary(RowState.allCases), .small, color: Theme.muted)
        }
        .padding(.horizontal, 2 * Theme.unit)
        .padding(.top, Theme.unit)
        .frame(minHeight: 5 * Theme.unit)
        .fixedSize(horizontal: false, vertical: true)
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
            Fit("Ask master for work. The agents it starts appear here.", color: Theme.muted)
                .multilineTextAlignment(.center)
        }
        .padding(2 * Theme.unit)
        .modifier(Card())
        .padding(2 * Theme.unit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Closed it is one line. Open it has one line for each, with its result.
    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { model.doneExpanded.toggle() } label: {
                HStack(spacing: Theme.unit) {
                    Image(systemName: "chevron.right").font(TextStyle.hint.font(1))
                        .rotationEffect(.degrees(model.doneExpanded ? 90 : 0))
                        .foregroundStyle(Theme.muted)
                    Fit(
                        model.doneExpanded
                            ? "\(done.count) done"
                            : "\(done.count) done: " + done.map(\.name).joined(separator: ", "),
                        color: Theme.muted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
                .frame(minHeight: 4.5 * Theme.unit)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Card(kind: .done))
                .ports(model.doneExpanded ? [] : done.map(\.id))
            }
            .buttonStyle(.plain)
            if model.doneExpanded {
                ForEach(done) { row in DoneLine(model: model, row: row) }
            }
        }
    }
}

/// A finished agent: its name and its result.
private struct DoneLine: View {
    @ObservedObject var model: AppModel
    let row: AgentRow

    var body: some View {
        Button { model.toggle(row.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Flow { Fit(row.name, .title) } trailing: { StateLabel(state: .done) }
                Fit(row.activity.isEmpty ? row.task : row.activity, color: Theme.muted)
            }
            .padding(.horizontal, 1.5 * Theme.unit)
            .padding(.vertical, Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(Card(kind: .done, selected: model.open.contains(row.id)))
            .port(row.id)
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
                RowHead(row: row, now: now)
                if !row.task.isEmpty { Fit(row.task) }
                if !row.activity.isEmpty {
                    Fit(row.activity, color: Theme.muted).modifier(HeldHeight())
                }
                // The key hint goes before a word of the place does.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.unit) {
                        Fit(row.place, .small, color: Theme.muted, whole: true)
                        Spacer(minLength: 0)
                        if row.number < 9 { Fit("⌘\(row.number + 1)", .small, color: Theme.muted, whole: true) }
                    }
                    Fit(row.place, .small, color: Theme.muted)
                }
            }
            .padding(1.5 * Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(Card(kind: row.state == .working ? .working : .plain, selected: model.open.contains(row.id)))
            .port(row.id)
            .probe("row", group: row.number)
        }
        .buttonStyle(.plain)
        .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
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
    var height: CGFloat = 800
    @State private var textHeight: CGFloat = 0
    @State private var seenAll: String?

    private struct HeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1.25 * Theme.unit) {
            RowHead(row: row, now: now)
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
            Flow {
                Fit(row.place, .small, color: Theme.muted)
            } trailing: {
                Button { model.toggle(row.id) } label: {
                    Fit(model.open.contains(row.id) ? "Hide terminal" : "Open terminal", .small,
                        color: Theme.color(.working))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(1.5 * Theme.unit)
        .modifier(Card(kind: .needsYou))
        .port(row.id)
        .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
        .probe("row", group: row.number)
        .background(CardVisibility(store: store, row: row))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name) needs you")
    }

    /// The whole question. Only one that is taller than the column scrolls,
    /// and then its answers wait until its end was on screen.
    @ViewBuilder private func text(_ question: Question) -> some View {
        let limit = max(height * 0.8, 120)
        let body = Text(question.text.joined(separator: "\n"))
            .font(TextStyle.mono.font(scale))
            .foregroundStyle(Theme.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { proxy in
                    Theme.clear.preference(key: HeightKey.self, value: proxy.size.height)
                })
        if textHeight <= limit {
            body.onPreferenceChange(HeightKey.self) { textHeight = $0 }
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 0) {
                    body
                    // Only the end of the text makes the answers live.
                    Theme.clear.frame(height: 1).onScrolledIntoView { seenAll = question.fingerprint }
                }
            }
            .frame(height: limit)
            .coordinateSpace(name: "question")
            .onPreferenceChange(HeightKey.self) { textHeight = $0 }
            if !canAnswer(question) {
                Fit("This question is longer than the column. Scroll to its end to answer.", .small,
                    color: Theme.color(.needsYou))
            }
        }
    }

    private func canAnswer(_ question: Question) -> Bool {
        question.canBeAnsweredHere
            && (textHeight <= max(height * 0.8, 120) || seenAll == question.fingerprint)
    }

    private func choice(_ index: Int, _ option: String, _ question: Question) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
            Fit("\(index + 1)", .small, color: Theme.muted, whole: true)
            Fit(option, color: canAnswer(question) ? Theme.text : Theme.muted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 1.25 * Theme.unit)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).fill(Theme.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).strokeBorder(Theme.white.opacity(0.18), lineWidth: Theme.Stroke.rim))
        .accessibilityHidden(true)
        .overlay {
            if canAnswer(question) {
              ChoiceArea(
                label: "Choice \(index + 1), \(option)", fingerprint: question.fingerprint,
                ask: { model.askAloud(row, option: index) }
            ) { source in
                Task { await store.answer(row, option: index, source: source) }
              }
            }
        }
    }
}

/// Name, state and time. They go under each other when they do not fit.
struct RowHead: View {
    let row: AgentRow
    var now: Date?

    var body: some View {
        HeadLayout(spacing: Theme.unit) {
            Fit(row.name, .title)
            StateLabel(state: row.state)
            Elapsed(since: row.since, now: now)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The first view may wrap, the others are whole, and the last one goes to the
/// end of the line. Measures and places with the same whole width, so a text
/// is never drawn taller than measured. Any number of views will do, because
/// an empty text is no view at all.
struct HeadLayout: Layout {
    var spacing: CGFloat

    private func sizes(_ width: CGFloat, _ subviews: Subviews) -> (one: Bool, sizes: [CGSize]) {
        var sizes = subviews.map { view -> CGSize in
            let size = view.sizeThatFits(.unspecified)
            return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        }
        let sum = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(sizes.count - 1, 0))
        if sum <= width || sizes.count < 2 { return (true, sizes) }
        let first = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        sizes[0] = CGSize(width: width, height: first.height.rounded(.up))
        return (false, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = (proposal.width ?? .infinity).rounded(.down)
        let (one, sizes) = sizes(width, subviews)
        let full = width.isFinite
            ? width : sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(sizes.count - 1, 0))
        if one { return CGSize(width: full, height: sizes.map(\.height).max() ?? 0) }
        return CGSize(
            width: full, height: sizes[0].height + 2 + (sizes.dropFirst().map(\.height).max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width.rounded(.down)
        let (one, sizes) = sizes(width, subviews)
        var x = bounds.minX
        let tallest = sizes.map(\.height).max() ?? 0
        for index in sizes.indices {
            let size = sizes[index]
            var at = CGPoint(x: x, y: bounds.minY)
            if one {
                at.y += (tallest - size.height) / 2
                if index == sizes.count - 1, index > 0 { at.x = bounds.minX + width - size.width }
                x += size.width + spacing
            } else if index > 0 {
                at.y += sizes[0].height + 2
                x += size.width + spacing
            }
            subviews[index].place(at: at, proposal: ProposedViewSize(size))
        }
    }
}

extension View {
    /// Runs once this is inside the visible part of its scroll area.
    func onScrolledIntoView(_ action: @escaping () -> Void) -> some View {
        background(
            GeometryReader { proxy in
                let bottom = proxy.frame(in: .named("question")).maxY
                Theme.clear
                    .onChange(of: bottom) { if bottom <= (proxy.bounds(of: .named("question"))?.height ?? -1) + 2 { action() } }
            })
    }
}

/// Tells the guard which question is drawn, and that it left or moved.
private struct CardVisibility: View {
    @ObservedObject var store: SessionStore
    let row: AgentRow

    var body: some View {
        GeometryReader { proxy in
            Theme.clear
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

/// How a card comes and goes: it clears up and takes its room.
private struct Easing: ViewModifier {
    let shown: Double
    func body(content: Content) -> some View {
        content.opacity(shown).blur(radius: (1 - shown) * Theme.unit)
    }
}

extension AnyTransition {
    static var eased: AnyTransition {
        .modifier(active: Easing(shown: 0), identity: Easing(shown: 1))
    }
}
