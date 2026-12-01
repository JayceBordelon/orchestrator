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
    @Environment(\.mayEase) private var mayEase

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
                    // One list, so a card keeps its glass while its state
                    // changes. AppKit never gives back what adding one cost.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            switch item {
                            case let .agent(row):
                                AgentCard(model: model, row: row, now: now, isFolded: isFolded(row))
                            case .doneHeader:
                                DoneHeader(model: model, done: done)
                            }
                        }
                    }
                    .animation(
                        mayEase && now == nil ? .smooth(duration: Theme.Motion.card) : nil,
                        value: items.map(\.id))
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

    /// What the column lists: what is going on, then the line over what is
    /// done, then what is done.
    private enum Item: Identifiable {
        case agent(AgentRow)
        case doneHeader

        var id: String {
            switch self {
            case let .agent(row): row.id
            case .doneHeader: "@done"
            }
        }
    }

    private var items: [Item] { active.map(Item.agent) + [.doneHeader] + done.map(Item.agent) }

    private func isFolded(_ row: AgentRow) -> Bool { row.state == .done && !model.doneExpanded }
}

/// Takes no room and shows nothing, but stays in place.
private struct Folded: ViewModifier {
    let isFolded: Bool

    func body(content: Content) -> some View {
        content
            .padding(.bottom, isFolded ? 0 : Theme.unit)
            .frame(height: isFolded ? 0 : nil, alignment: .top)
            .clipped()
            .opacity(isFolded ? 0 : 1)
            .allowsHitTesting(!isFolded)
            .accessibilityHidden(isFolded)
    }
}

/// One line for all that is done. A click shows each of them.
private struct DoneHeader: View {
    @ObservedObject var model: AppModel
    let done: [AgentRow]

    var body: some View {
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
        .modifier(Folded(isFolded: done.isEmpty))
    }
}

/// An agent: one card in every state. What it says changes, the card stays.
struct AgentCard: View {
    @ObservedObject var model: AppModel
    let row: AgentRow
    var now: Date?
    var isFolded = false

    var body: some View {
        Button(action: act) {
            VStack(alignment: .leading, spacing: 4) {
                RowHead(row: row, now: now)
                switch row.state {
                case .needsYou: asked
                case .done: Fit(row.activity.isEmpty ? row.task : row.activity, color: Theme.muted)
                case .failed, .working, .idle: goingOn
                }
            }
            .padding(1.5 * Theme.unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(Card(kind: kind, selected: model.open.contains(row.id)))
            .ports(isFolded ? [] : [row.id])
            .probe(isFolded ? "folded" : "row", group: row.number)
        }
        .buttonStyle(.plain)
        .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
        .contextMenu { Button("Show terminal") { model.select(row.id) } }
        .modifier(Folded(isFolded: isFolded))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(spoken)
        .accessibilityAction(.default, act)
    }

    /// An agent is shown. One that asks is answered at master, never here.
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

    @ViewBuilder private var asked: some View {
        if !row.task.isEmpty { Fit(row.task, color: Theme.muted) }
        Fit(row.place, .small, color: Theme.muted)
    }

    @ViewBuilder private var goingOn: some View {
        if !row.task.isEmpty { Crossing(text: row.task) }
        if !row.activity.isEmpty {
            Crossing(text: row.activity, color: Theme.muted).modifier(HeldHeight())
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

    private var spoken: String {
        if row.state == .needsYou { return "\(row.name) needs you. Goes to master's input." }
        let time = Clock.short((now ?? Date()).timeIntervalSince(row.since))
        return "\(row.name), \(row.state.word) for \(time). \(row.task) \(row.activity) \(row.place)"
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
