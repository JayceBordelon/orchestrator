import OrchestratorCore
import SwiftUI

/// The orchestrator's own program, and over it whatever the person opened.
struct OrchestratorPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if model.bypass == .unset { BypassQuestion(model: model) }
                if !model.passed.isEmpty { passed }
                ZStack {
                    if let pane = store.master {
                        TerminalSurface(pool: model.pool, paneID: pane.paneID)
                            .accessibilityLabel("Orchestrator terminal")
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
    private var passed: some View {
        VStack(spacing: 0) {
            ForEach(model.passed) { answer in
                Banner(text: answer.sentence) { model.dismissPassed(answer.id) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(Tall(limit: 130))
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
