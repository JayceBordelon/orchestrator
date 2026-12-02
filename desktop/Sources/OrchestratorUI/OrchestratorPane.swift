import OrchestratorCore
import SwiftUI

/// The orchestrator's own program, and over it whatever the person opened.
struct OrchestratorPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?
    @Environment(\.isSeen) private var isSeen
    @Environment(\.layout) private var layout
    @State private var showsRest = false
    @Environment(\.textScale) private var scale

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if model.bypass == .unset { BypassQuestion(model: model) }
                if !model.passed.isEmpty { passed.environment(\.isSeen, isSeen && !hasSheet && !model.paletteShown) }
                ZStack {
                    if let pane = store.master {
                        TerminalSurface(pool: model.pool, paneID: pane.paneID)
                            .accessibilityLabel("Orchestrator terminal")
                            // Its last picture, under what says that it is one.
                            .opacity(store.phase.isGone ? 0.3 : 1)
                        LostView(model: model, pane: pane.paneID)
                    }
                    PhaseView(store: store)
                }
            }
            // A sheet has the pane's glass to itself.
            .opacity(hasSheet ? 0 : 1)
            .accessibilityHidden(hasSheet)
            if hasSheet { sheet.transition(.opacity) }
        }
    }

    private var hasSheet: Bool { model.hasSheet }

    /// Over the orchestrator's pane only. The row and the bar stay.
    @ViewBuilder private var sheet: some View {
        Group {
            if model.searching != nil {
                SearchView(model: model)
            } else if model.showsHistory {
                HistoryView(model: model, store: store, now: now)
            } else if let row = model.openRows.last {
                DetailView(model: model, store: store, row: row, now: now)
            }
        }
    }

    /// What the orchestrator answered for the person, at once and until
    /// dismissed.
    /// What stays until it is closed is never among what scrolls.
    private var passed: some View {
        let held = model.held, rest = model.passed.filter { !$0.stays }, tall = layout?.pane.height ?? 400
        // Too low for both: the unknown one comes first, then the program, and the
        // orchestrator's own are one line until they are asked for.
        let isLow = layout.map { $0.bar.maxY + $0.edge < 400 } ?? false
        let isOne = isLow && !held.isEmpty && rest.count > 1 && !showsRest
        return VStack(spacing: 0) {
            if let first = held.first {
                Banner(
                    text: first.sentence, dismiss: { model.dismissPassed(first.id) }, stays: true,
                    most: isOne ? tall - 80 - 46 * max(scale, 1) : tall * 0.32, more: held.count - 1, isLow: isOne
                ).id(first.id)
            }
            if isOne {
                HStack(spacing: Theme.unit) {
                    ViewThatFits(in: .horizontal) {
                        Fit("\(rest.count) answers of the orchestrator", .small, color: Theme.muted, whole: true)
                        Fit("\(rest.count) answers", .small, color: Theme.muted, whole: true)
                    }
                    Spacer(minLength: 0)
                    Button("Show") { showsRest = true }.buttonStyle(GlassButton()).fixedSize()
                }
                .padding(.horizontal, 3 * Theme.unit).padding(.bottom, Theme.unit / 2)
                .accessibilityElement(children: .contain)
            } else if !rest.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rest) { answer in
                        Banner(text: answer.sentence, dismiss: { model.dismissPassed(answer.id) })
                    }
                }
                // The button of the first is over the fade, in the lowest pane too.
                .modifier(Tall(limit: held.isEmpty ? 130 * max(scale, 1) : min(70 * max(scale, 1), max(tall * 0.4, 80)), fades: true))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: rest.isEmpty) { if rest.isEmpty { showsRest = false } }
    }
}

/// Over a terminal that another client has now. What is under it stands still.
struct LostView: View {
    @ObservedObject var model: AppModel
    let pane: String

    var body: some View {
        if let why = model.lost[pane] {
            VStack(spacing: Theme.unit) {
                Fit(why.contains("taken over") ? "This terminal is open in another place, so it stands still here." : "This terminal ended here: \(why)")
                Button(why.contains("taken over") ? "Take it back" : "Connect again") { model.takeBack(pane) }.buttonStyle(GlassButton())
            }
            .padding(2 * Theme.unit)
            .frame(maxWidth: 420)
            .modifier(Card(overText: true))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Asked once, before any agent runs without permission questions.
struct BypassQuestion: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Flow {
            VStack(alignment: .leading, spacing: 2) {
                Fit("May agents run commands without asking you?", .title)
                Fit(
                    "They finish more on their own. Any of them can then run any command on this Mac, "
                        + "also ones that delete or send something.", color: Theme.muted)
            }
        } trailing: {
            HStack(spacing: Theme.unit) {
                Button("Ask me first") { model.setBypass(false) }.buttonStyle(GlassButton())
                Button("Let them run") { model.setBypass(true) }.buttonStyle(GlassButton())
            }
        }
        .padding(2 * Theme.unit)
        .modifier(Card())
        .padding(Theme.unit)
        .fixedSize(horizontal: false, vertical: true)
    }
}
