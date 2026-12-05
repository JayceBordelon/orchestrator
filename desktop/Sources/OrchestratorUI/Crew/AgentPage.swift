import OrchestratorCore
import SwiftUI

/// One agent in place of the conversation: what it does, how far it is, what it
/// reported, and its terminal only behind a disclosure. Esc goes back.
struct AgentPage: View {
    @Environment(\.crewGutter) private var gutter
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    let row: AgentRow
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var showsTerminal = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22 * scale) {
                Button { model.dismiss(row.id) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(Crew.font(11, 1, .semibold))
                        SwiftUI.Text("Conversation").font(Crew.small(scale))
                    }
                    .foregroundStyle(Theme.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back to the conversation")

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        SwiftUI.Text(row.shownName).font(Crew.font(24, scale, .semibold)).foregroundStyle(Theme.text)
                        if let model = row.model { ModelTag(name: model) }
                    }
                    HStack(spacing: 7) {
                        StateDot(state: row.state)
                        SwiftUI.Text(stateLine).font(Crew.small(scale)).foregroundStyle(row.state == .needsYou ? Theme.color(.needsYou) : Theme.muted)
                        if row.state == .working {
                            Spacer(minLength: 12)
                            // As Escape in its own Claude Code. Escape here goes back.
                            Button { Task { await store.interrupt(row) } } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "stop.fill").font(Crew.font(8, scale, .bold))
                                    SwiftUI.Text("Stop").font(Crew.small(scale))
                                    SwiftUI.Text("⌘.").font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
                                }
                            }
                            .buttonStyle(ChoiceButton(primary: false, quiet: true))
                            .help("Stop \(row.shownName)'s turn (⌘.)")
                            .accessibilityLabel("Stop \(row.shownName)")
                            .probe("agent-stop")
                        }
                    }
                }

                let sentence = Gist.of(row)
                if !sentence.isEmpty {
                    SwiftUI.Text(sentence).font(Crew.font(17, scale)).foregroundStyle(Theme.text).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if row.state == .needsYou, let question = row.question {
                    QuestionCard(who: row.shownName, model: nil, gist: Gist.clean(question.gist, most: 240).nonEmpty ?? "It is waiting for you.",
                        options: question.options, sent: model.answered[row.id] == question.fingerprint,
                        answer: { model.answerAgent(row, option: $0) }, other: { model.answerInWords(row) })
                }

                if let progress = row.progress, progress.total > 0 {
                    section("Progress") {
                        HStack(spacing: 10) {
                            ProgressBar(done: progress.done, total: progress.total, state: row.state)
                            SwiftUI.Text("\(progress.done) of \(progress.total)").font(Crew.tiny(scale)).foregroundStyle(Theme.muted).fixedSize()
                        }
                        if !progress.assignments.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(progress.assignments.enumerated()), id: \.offset) { _, item in
                                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                                        Circle().fill(AgentPage.tone(item.state)).frame(width: 7, height: 7)
                                        SwiftUI.Text(Gist.clean(item.text, most: 160).nonEmpty ?? item.text).font(Crew.small(scale))
                                            .foregroundStyle(item.state == .done ? Theme.muted : Theme.text)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityValue(AgentPage.said(item.state))
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }

                if !row.task.isEmpty {
                    section("Its task") {
                        SwiftUI.Text(row.task).font(Crew.small(scale)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    }
                }

                let reports = AgentPage.reports(of: row.id, in: store.journal, master: store.master?.paneID)
                if !reports.isEmpty {
                    section("Recent reports") {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(reports, id: \.seq) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    SwiftUI.Text(Self.time(entry.date)).font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
                                    MarkdownText(text: Self.unnamed(Masked.seen(Text.clean(entry.text ?? "")), row.name))
                                }
                            }
                        }
                    }
                }

                DisclosureGroup(isExpanded: $showsTerminal) {
                    TerminalSurface(pool: model.pool, paneID: row.id)
                        .frame(height: 380)
                        .clipShape(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous))
                        .overlay { LostView(model: model, pane: row.id) }
                        .padding(.top, 8)
                } label: {
                    SwiftUI.Text("Show terminal").font(Crew.small(scale)).foregroundStyle(Theme.muted)
                }
                .tint(Theme.muted)
            }
            .padding(.top, 20 * scale).padding(.bottom, 28)
            .frame(maxWidth: Crew.column, alignment: .leading)
            .probe("page")
            .padding(.horizontal, gutter)
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.shownName), \(row.state.word)")
    }

    private var stateLine: String {
        var parts = [row.state.word.prefix(1).uppercased() + row.state.word.dropFirst()]
        if let now { parts.append("for \(Clock.short(now.timeIntervalSince(row.since)))") }
        if !row.place.isEmpty { parts.append("in \(row.repo ?? row.place)") }
        return parts.joined(separator: " ")
    }

    @ViewBuilder private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SwiftUI.Text(title.uppercased()).font(Crew.font(11, scale, .semibold)).kerning(0.8).foregroundStyle(Theme.muted)
            content()
        }
    }

    /// What the agent told the orchestrator, the newest first.
    static func reports(of pane: String, in journal: [JournalEntry], master: String?, most: Int = 5) -> [JournalEntry] {
        Array(journal.filter { $0.kind == .prompted && $0.paneID == master && $0.fromPaneID == pane && !($0.text ?? "").isEmpty }.suffix(most).reversed())
    }

    /// A report starts with who sent it, which the page already says.
    static func unnamed(_ text: String, _ name: String) -> String {
        guard text.lowercased().hasPrefix(name.lowercased() + ":") else { return text }
        let rest = text.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    static func tone(_ step: AgentProgress.Step) -> Color {
        switch step {
        case .done: Theme.color(.done)
        case .current: Theme.color(.working)
        case .blocked: Theme.color(.needsYou)
        case .open, .unknown: Theme.button
        }
    }

    static func said(_ step: AgentProgress.Step) -> String {
        switch step {
        case .done: "done"
        case .current: "now"
        case .blocked: "needs you"
        case .open, .unknown: "open"
        }
    }

    static func time(_ date: Date) -> String {
        let form = DateFormatter()
        form.timeStyle = .short
        form.dateStyle = Calendar.current.isDateInToday(date) ? .none : .medium
        return form.string(from: date)
    }
}
