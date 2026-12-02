import OrchestratorCore
import SwiftUI

/// The measures of the conversation and its crew.
enum Crew {
    /// The reading column.
    static let column: CGFloat = 720
    static let sidebar: CGFloat = 300
    static let sidebarLeast: CGFloat = 280
    static let sidebarMost: CGFloat = 320
    /// Under this the sidebar is a row of chips.
    static let narrow: CGFloat = 900
    /// The title bar, with room for the window's buttons.
    static let bar: CGFloat = 46
    static let lights: CGFloat = 78
    static let entryLines = 6

    static func body(_ scale: CGFloat) -> Font { .system(size: 15 * scale) }
    static func small(_ scale: CGFloat) -> Font { .system(size: 13 * scale) }
    static func tiny(_ scale: CGFloat) -> Font { .system(size: 11 * scale, weight: .medium) }

    /// The ground of the window and of the sidebar beside it.
    static let ground = Color(nsColor: Theme.dynamic(0xF3F8F7, 0x0B2226))
    static let side = Color(nsColor: Theme.dynamic(0xE8F1EF, 0x0E2A2F))
    static let pill = Color(nsColor: Theme.dynamic(0xDCEBE8, 0x16393E))
    static let card = Color(nsColor: Theme.dynamic(0xFFFFFF, 0x102D32))
    /// Text on the accent, dark where the accent is light.
    static let onAccent = Color(nsColor: Theme.dynamic(0xFFFFFF, 0x062024))
}

/// The orchestrator's conversation: what you said on the right, its answers on the
/// left, one quiet line while it works, and the questions that wait for you.
struct ConversationView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var feed: ConversationFeed
    var now: Date?
    @Environment(\.textScale) private var scale

    private var conversation: Conversation { feed.conversation }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18 * scale) {
                    ForEach(conversation.messages) { message in
                        MessageView(message: message, store: store).id(message.id)
                    }
                    ForEach(Array(model.outbox.enumerated()), id: \.offset) { _, text in
                        YouPill(text: text, queued: true)
                    }
                    if store.masterState == .working {
                        WorkingLine(work: conversation.work, since: lastSaid, now: now).id("working")
                    }
                    QuestionCards(model: model, store: store, feed: feed)
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.top, 24 * scale)
                .padding(.bottom, 12)
                .frame(maxWidth: Crew.column)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .defaultScrollAnchor(.bottom)
            .onChange(of: conversation.messages.last?.id) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: store.waiting.count) { reader.scrollTo("end", anchor: .bottom) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversation with the orchestrator")
    }

    /// When the last thing was said, where the work that follows began.
    private var lastSaid: Date? { conversation.messages.last?.date }
}

struct MessageView: View {
    let message: Conversation.Message
    @ObservedObject var store: SessionStore
    @Environment(\.textScale) private var scale
    @State private var open = false

    var body: some View {
        switch message.kind {
        case .you: YouPill(text: message.text)
        case .reply: MarkdownText(text: message.text).frame(maxWidth: .infinity, alignment: .leading)
        case let .reported(pane):
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.easeOut(duration: Theme.Motion.quick)) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        SwiftUI.Text("\(name(pane)) reported").font(Crew.small(scale))
                    }
                    .foregroundStyle(Theme.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open { MarkdownText(text: message.text, color: Theme.muted).padding(.leading, 15) }
            }
        }
    }

    private func name(_ pane: String) -> String {
        store.rows.first { $0.id == pane }?.shownName ?? "An agent"
    }
}

/// What you said, a quiet pill on the right.
struct YouPill: View {
    let text: String
    var queued = false
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 4) {
                SwiftUI.Text(text).font(Crew.body(scale)).foregroundStyle(Theme.text).lineSpacing(3 * scale)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Crew.pill))
                    .opacity(queued ? 0.6 : 1)
                if queued { SwiftUI.Text("Sends when the orchestrator is free").font(Crew.tiny(scale)).foregroundStyle(Theme.muted) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(queued ? "Queued: \(text)" : "You: \(text)")
    }
}

/// One quiet line while the orchestrator works. A click shows what it did.
struct WorkingLine: View {
    let work: Conversation.Work?
    let since: Date?
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: Theme.Motion.quick)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Breath()
                    if let now {
                        SwiftUI.Text(words(now)).font(Crew.small(scale))
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { SwiftUI.Text(words($0.date)).font(Crew.small(scale)) }
                    }
                    if !(work?.steps.isEmpty ?? true) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                }
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Theme.text.opacity(0.05)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("The orchestrator is working")
            if open, let steps = work?.steps {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.suffix(40).enumerated()), id: \.offset) { _, step in
                        SwiftUI.Text(step).font(Crew.small(scale)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.leading, 14)
            }
        }
    }

    private func words(_ now: Date) -> String {
        guard let began = work?.began ?? since else { return "working" }
        return "working · \(Clock.short(now.timeIntervalSince(began)))"
    }
}

/// A dot that breathes while something works. It rests for reduced motion.
struct Breath: View {
    var color = Theme.color(.working)
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var up = false

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .opacity(still || TestRun.isOn ? 1 : (up ? 1 : 0.35))
            .onAppear {
                guard !still, !TestRun.isOn else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { up = true }
            }
            .accessibilityHidden(true)
    }
}

/// The questions that wait for the person, the orchestrator's own first.
struct QuestionCards: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var feed: ConversationFeed

    var body: some View {
        if store.masterState == .blocked {
            if let asked = feed.conversation.asked, !asked.options.isEmpty {
                QuestionCard(who: "The orchestrator", model: nil, gist: asked.question, options: asked.options,
                    sent: model.answered[store.master?.paneID ?? ""] == asked.id,
                    answer: { model.answerMaster($0, shown: asked.id) }, other: { model.answerInWords(nil) })
            } else if let question = store.masterQuestion {
                QuestionCard(who: "The orchestrator", model: nil, gist: question.gist, options: question.options,
                    sent: model.answered[store.master?.paneID ?? ""] == question.fingerprint,
                    answer: { model.answerMaster($0, shown: question.fingerprint) }, other: { model.answerInWords(nil) })
            }
        }
        ForEach(store.waiting) { row in
            QuestionCard(who: row.shownName, model: row.model, gist: Gist.clean(row.question?.gist ?? "", most: 240).nonEmpty ?? "\(row.shownName) is waiting for you.",
                options: row.question?.options ?? [],
                sent: row.question.map { model.answered[row.id] == $0.fingerprint } ?? false,
                answer: { model.answerAgent(row, option: $0) }, other: { model.answerInWords(row) })
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// A question as a native card: one button for each option, and Other.
struct QuestionCard: View {
    let who: String
    let model: String?
    let gist: String
    let options: [String]
    var sent = false
    let answer: (Int) -> Void
    let other: () -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            HStack(spacing: 8) {
                Circle().fill(Theme.color(.needsYou)).frame(width: 7, height: 7)
                SwiftUI.Text("\(who) asks").font(.system(size: 13 * scale, weight: .semibold)).foregroundStyle(Theme.color(.needsYou))
                if let model { ModelTag(name: model) }
            }
            SwiftUI.Text(gist).font(.system(size: 15 * scale, weight: .medium)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if sent {
                SwiftUI.Text("Answer sent").font(Crew.small(scale)).foregroundStyle(Theme.muted)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Crew.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.color(.needsYou).opacity(0.45), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(who) asks: \(gist)")
    }
}

extension QuestionCard {
    @ViewBuilder var buttons: some View {
        ForEach(Array(options.prefix(9).enumerated()), id: \.offset) { index, option in
            Button { answer(index + 1) } label: { SwiftUI.Text(Gist.short(option, most: 60)).fixedSize(horizontal: false, vertical: true) }
                .buttonStyle(ChoiceButton(primary: index == 0))
                .accessibilityLabel("Answer \(option)")
        }
        Button("Other…", action: other).buttonStyle(ChoiceButton(primary: false, quiet: true))
    }
}

struct ChoiceButton: ButtonStyle {
    var primary: Bool
    var quiet = false
    @Environment(\.textScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5 * scale, weight: primary ? .semibold : .regular))
            .foregroundStyle(primary ? Crew.onAccent : (quiet ? Theme.muted : Theme.text))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(primary ? Theme.accent : Theme.text.opacity(quiet ? 0.04 : 0.08)))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// The model of an agent, small and quiet beside its name.
struct ModelTag: View {
    let name: String
    @Environment(\.textScale) private var scale

    var body: some View {
        SwiftUI.Text(name).font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(Theme.text.opacity(0.06)))
            .accessibilityLabel("model \(name)")
    }
}
