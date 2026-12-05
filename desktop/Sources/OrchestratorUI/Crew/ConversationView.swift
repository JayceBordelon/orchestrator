import OrchestratorCore
import SwiftUI

/// The orchestrator's conversation: what you said on the right, its answers on the
/// left, one quiet line while it works, and the questions that wait for you.
struct ConversationView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var feed: ConversationFeed
    var now: Date?
    @Environment(\.textScale) private var scale
    @Environment(\.crewGutter) private var gutter

    private var conversation: Conversation { feed.conversation }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18 * scale) {
                    ForEach(conversation.messages) { message in
                        // The finished reply takes the live one's place in the same frame,
                        // with no fade between: two texts crossing would be seen twice.
                        MessageView(message: message, from: reporter(message)).equatable().id(message.id)
                            .transition(.identity)
                    }
                    // What you sent shows at once, as on claude.ai, until the transcript has it.
                    EchoesView(model: model, store: store, live: feed.live, said: said)
                    // The reply while it is written, token by token.
                    LiveBlocksView(live: feed.live) { reader.scrollTo("end", anchor: .bottom) }
                    // What waits to go in, each with Send now, Edit and Remove.
                    QueuedView(model: model, store: store, live: feed.live)
                    if store.masterState == .working {
                        WorkingLine(work: conversation.work, since: store.masterWorkingSince ?? lastSaid, activity: store.masterActivity, now: now).id("working")
                    }
                    QuestionCards(model: model, store: store, feed: feed)
                    Color.clear.frame(height: 1).id("end")
                }
                // A question card fades in and rises a little, and fades out when it is
                // answered, and what is around it makes room. Only who asks starts it.
                .eased(Stage.Motion.panel, value: QuestionCards.asking(store))
                .padding(.top, 24 * scale)
                .padding(.bottom, 12)
                .frame(maxWidth: Crew.column)
                .probe("column")
                .padding(.horizontal, gutter)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .defaultScrollAnchor(.bottom)
            // Text that scrolls away fades under the title bar, it is never cut in half.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [Crew.maskClear, Crew.maskSolid], startPoint: .top, endPoint: .bottom).frame(height: Crew.topFade)
                    Crew.maskSolid
                }
            }
            .onChange(of: conversation.messages.last?.id) { reader.scrollTo("end", anchor: .bottom) }
            // The transcript is read after the view is there, and a lazy stack lays out
            // late: the window opens on what was said last, not somewhere above it.
            .onAppear { settle(reader) }
            .onChange(of: conversation.messages.isEmpty) { settle(reader) }
            .onChange(of: store.waiting.count) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: queueCount) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: store.masterState) { reader.scrollTo("end", anchor: .bottom) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversation with the orchestrator")
    }

    private func settle(_ reader: ScrollViewProxy) {
        for delay in [0.05, 0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { reader.scrollTo("end", anchor: .bottom) }
        }
    }

    private func reporter(_ message: Conversation.Message) -> String? {
        guard case let .reported(pane) = message.kind else { return nil }
        return store.rows.first { $0.id == pane }?.shownName ?? "An agent"
    }

    /// How many wait, here and in Claude's queue: a new one scrolls into sight.
    private var queueCount: Int { model.outbox.count + feed.live.waiting.count }

    /// What the person said lately, as the transcript has it.
    private var said: Set<String> {
        Set(conversation.messages.suffix(30).compactMap { $0.kind == .you || $0.kind == .command ? $0.text : nil })
    }

    /// When the last thing was said, where the work that follows began.
    private var lastSaid: Date? { conversation.messages.last?.date }
}

/// Sent, or on its way, and not yet in the transcript. One that waits in Claude's
/// queue is shown with the queue instead.
struct EchoesView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var live: LiveFeed
    let said: Set<String>

    var body: some View {
        ForEach(echoes, id: \.self) { encoded in
            let message = Outgoing(encoded)
            // A command it knows shows as the transcript will show it, so nothing jumps.
            if message.files.isEmpty, let run = SlashCommands.invocation(message.text), SlashCommands.find(run.name, in: model.catalog.commands) != nil {
                CommandRunView(text: message.text, pending: true)
            } else {
                YouPill(text: message.text, pictures: message.files)
            }
        }
    }

    private var echoes: [String] {
        let waits = Set(model.queued.map { Outgoing($0.encoded).text })
        return (model.echoes.map(\.text) + [model.sending].compactMap { $0 })
            .filter { !said.contains(Outgoing($0).text) && !waits.contains(Outgoing($0).text) }
    }
}

/// The messages that wait to go in, as Claude Code shows its queue: dimmed under
/// what was said, each with Send now, Edit and Remove, and why they wait under the last.
struct QueuedView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var live: LiveFeed
    @Environment(\.textScale) private var scale

    var body: some View {
        let all = model.queued
        ForEach(Array(all.enumerated()), id: \.element.id) { index, item in
            let message = Outgoing(item.encoded)
            VStack(alignment: .trailing, spacing: 4) {
                YouPill(text: message.text, pictures: message.files, queued: true)
                if item.place != .sending { actions(item, last: index == all.count - 1) }
                if index == all.count - 1 {
                    SwiftUI.Text(caption(many: all.count > 1)).font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contextMenu {
                if item.place != .sending {
                    if store.masterState == .working { Button("Send Now") { model.sendNow() } }
                    Button("Edit") { model.edit(item) }
                    Button("Remove") { model.remove(item) }
                }
            }
            .transition(.opacity)
            .probe("queued")
        }
        .eased(Stage.Motion.quick, value: all.map(\.id))
    }

    /// Send now sends all that waits, as in Claude Code, so it stands once, under the last.
    private func actions(_ item: Queued, last: Bool) -> some View {
        HStack(spacing: 12) {
            if last && store.masterState == .working {
                Button("Send now") { model.sendNow() }
                    .help("Interrupt and send what waits (ctrl+enter)")
                    .accessibilityLabel("Send now")
            }
            Button("Edit") { model.edit(item) }
                .help("Back to the message to edit (↑ takes all back)")
            Button("Remove") { model.remove(item) }
                .accessibilityLabel("Remove from the queue")
        }
        .buttonStyle(.plain)
        .font(Crew.tiny(scale))
        .foregroundStyle(Theme.muted)
    }

    /// Why they wait, said once under the last.
    private func caption(many: Bool) -> String {
        switch store.masterState {
        case .blocked: return "\(many ? "These send" : "Sends") once the question below is answered or dismissed"
        case .working where model.masterHosted: return "Queued, \(many ? "they go" : "it goes") in after the running step"
        default: return "\(many ? "These send" : "Sends") when the orchestrator is free"
        }
    }
}

/// The reply of the orchestrator as it is written. It looks as the finished reply
/// does and stands where it will, so the finished one takes its place and nothing moves.
/// Its view id is its own: text right after a tool result is block 0 of its message,
/// the same id the finished reply has, and two views with one id in the lazy stack
/// kept an old drawing, so a reply froze at its first words (Dec 3).
struct LiveBlocksView: View {
    @ObservedObject var live: LiveFeed
    var grew: () -> Void

    var body: some View {
        ForEach(live.blocks) { block in
            LiveText(text: block.text).frame(maxWidth: .infinity, alignment: .leading).id("live " + block.id)
                .transition(.identity)
        }
        .transaction { $0.animation = nil }
        .onChange(of: live.blocks.last?.text.count) { grew() }
    }
}

/// A text that changes many times a second, drawn in a hosting view of its own.
/// SwiftUI puts a new drawing view in for every change of a text and AppKit keeps a
/// record of each in the parent until the parent goes (ARCHITECTURE.md). Here the
/// parent is this block's own view, which goes when the finished reply comes.
struct LiveText: NSViewControllerRepresentable {
    let text: String
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var scheme

    private var content: AnyView {
        AnyView(MarkdownText(text: text).frame(maxWidth: .infinity, alignment: .leading).environment(\.textScale, scale).environment(\.colorScheme, scheme))
    }

    func makeNSViewController(context: Context) -> NSHostingController<AnyView> {
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = []
        return controller
    }

    func updateNSViewController(_ controller: NSHostingController<AnyView>, context: Context) {
        controller.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController controller: NSHostingController<AnyView>, context: Context) -> CGSize? {
        let width = proposal.width ?? Crew.column
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

struct MessageView: View, Equatable {
    let message: Conversation.Message
    /// The name of the agent that reported it, for a report.
    var from: String?
    @Environment(\.textScale) private var scale
    @State private var open = false
    @Environment(\.mayEase) private var mayEase

    static func == (a: MessageView, b: MessageView) -> Bool {
        a.message.id == b.message.id && a.message.text == b.message.text && a.message.pictures == b.message.pictures
            && a.message.output == b.message.output && a.from == b.from
    }

    var body: some View {
        switch message.kind {
        case .you: YouPill(text: message.text, pictures: message.pictures)
        case .command: CommandRunView(text: message.text, output: message.output)
        case .reply: MarkdownText(text: message.text).equatable().frame(maxWidth: .infinity, alignment: .leading)
        case .reported:
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(Stage.Motion.ease(Stage.Motion.quick, reduced: !mayEase)) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(Crew.font(9, 1, .semibold))
                        SwiftUI.Text("\(from ?? "An agent") reported").font(Crew.small(scale))
                    }
                    .foregroundStyle(Theme.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open { MarkdownText(text: message.text, color: Theme.muted).padding(.leading, 15) }
            }
        }
    }
}

/// What you said, a quiet pill on the right.
struct YouPill: View {
    let text: String
    var pictures: [String] = []
    var queued = false
    var caption: String?
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 4) {
                if !pictures.isEmpty { PictureStrip(pictures: pictures).opacity(queued ? 0.6 : 1) }
                if !text.isEmpty {
                    SwiftUI.Text(text).font(Crew.body(scale)).foregroundStyle(Theme.text).lineSpacing(3 * scale)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: Crew.Radius.pill, style: .continuous).fill(Crew.pill))
                        .opacity(queued ? 0.6 : 1)
                }
                if queued, let caption { SwiftUI.Text(caption).font(Crew.tiny(scale)).foregroundStyle(Theme.muted) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((queued ? "Queued: " : "You: ") + text + (pictures.isEmpty ? "" : pictures.count == 1 ? ", with 1 picture" : ", with \(pictures.count) pictures"))
    }
}

/// One quiet line while the orchestrator works. A click shows what it did.
struct WorkingLine: View {
    let work: Conversation.Work?
    let since: Date?
    /// Claude Code's own word for it, as "Gestating…".
    var activity: String?
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var open = false
    @Environment(\.mayEase) private var mayEase

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Stage.Motion.ease(Stage.Motion.quick, reduced: !mayEase)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Spinner()
                    if let now {
                        SwiftUI.Text(words(now)).font(Crew.font(14, scale, .medium))
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { SwiftUI.Text(words($0.date)).font(Crew.font(14, scale, .medium)) }
                    }
                    if !(work?.steps.isEmpty ?? true) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(Crew.font(9, 1, .semibold))
                    }
                }
                // As Claude Code shows it: the turning glyph and its word, in its color.
                .foregroundStyle(Theme.accent)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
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
        let word = activity ?? "Working…"
        // From when it turned to working, which the store saw, before what the transcript says.
        guard let began = since ?? work?.began else { return word }
        return "\(word) (\(Clock.short(max(now.timeIntervalSince(began), 0))))"
    }
}

/// The glyph that turns while the orchestrator works, the way Claude Code's does:
/// it grows and shrinks through its shapes. It rests for reduced motion.
struct Spinner: View {
    /// The shapes it grows through, each drawn once and only faded: a glyph that changed
    /// its text 8 times a second made AppKit keep a record of every frame (28,800 an hour).
    static let shapes = ["✢", "✳", "✶", "✻", "✽"]
    /// In the place of a state dot: as large as the dot, whatever the text size.
    var compact = false
    var size: CGFloat = 13
    /// Paused, it shows its fullest shape and draws nothing more.
    var active = true
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.textScale) private var scale
    /// Nobody sees the window: it turns no frame.
    @Environment(\.isSeen) private var isSeen
    @State private var turning = false

    private var moves: Bool { active && !still && !TestRun.isOn && isSeen }

    var body: some View {
        ZStack {
            ForEach(Array(Self.shapes.enumerated()), id: \.offset) { index, shape in
                glyph(shape).opacity(opacity(index))
            }
        }
        // Core Animation turns and breathes it, SwiftUI draws nothing per frame.
        .rotationEffect(.degrees(turning ? 180 : 0))
        .scaleEffect(turning ? 1 : 0.82)
        .frame(width: compact ? Crew.dot : (size + 1) * scale, height: compact ? Crew.dot : nil)
        .onAppear { turning = moves }
        .onChange(of: moves) { _, now in turning = now }
        .animation(moves ? .easeInOut(duration: Crew.Motion.spin).repeatForever(autoreverses: true) : .default, value: turning)
        .accessibilityHidden(true)
    }

    /// Paused, only the fullest shape shows. Turning, the shapes cross into each other.
    private func opacity(_ index: Int) -> Double {
        guard moves else { return index == 3 ? 1 : 0 }
        let lead = turning ? Self.shapes.count - 1 : 0
        return index == lead ? 1 : (abs(index - lead) == 1 ? 0.25 : 0)
    }

    private func glyph(_ shape: String) -> some View {
        SwiftUI.Text(shape).font(compact ? Crew.font(10, 1, .bold) : Crew.font(size, scale, .semibold)).foregroundStyle(Theme.accent)
            .fixedSize()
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
                withAnimation(.easeInOut(duration: Crew.Motion.breath).repeatForever(autoreverses: true)) { up = true }
            }
            .accessibilityHidden(true)
    }
}

/// The questions that wait for the person, the orchestrator's own first.
struct QuestionCards: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var feed: ConversationFeed

    /// Who asks, in order: a card comes and goes when this changes.
    static func asking(_ store: SessionStore) -> [String] {
        (store.masterState == .blocked ? ["master"] : []) + store.waiting.map(\.id)
    }

    var body: some View {
        if store.masterState == .blocked {
            if let ask = model.shownMasterAsk {
                QuestionCard(who: "The orchestrator", model: nil, gist: ask.part.question, options: ask.part.options,
                    sent: model.answered[store.master?.paneID ?? ""] == ask.id,
                    answer: { model.answerMaster($0, shown: ask.id) }, other: { model.answerInWords(nil) },
                    dismiss: { model.dismissMasterQuestion() })
                    .transition(QuestionCard.comes)
            } else if let question = store.masterQuestion {
                QuestionCard(who: "The orchestrator", model: nil, gist: question.gist, options: question.options,
                    sent: model.answered[store.master?.paneID ?? ""] == question.fingerprint,
                    answer: { model.answerMaster($0, shown: question.fingerprint) }, other: { model.answerInWords(nil) },
                    dismiss: { model.dismissMasterQuestion() })
                    .transition(QuestionCard.comes)
            } else {
                QuestionCard(who: "The orchestrator", model: nil, gist: "The orchestrator is waiting on a question of its own.", options: [],
                    sent: model.answered[store.master?.paneID ?? ""] == "",
                    answer: { _ in }, other: { model.answerInWords(nil) },
                    dismiss: { model.dismissMasterQuestion() })
                    .transition(QuestionCard.comes)
            }
        }
        ForEach(store.waiting) { row in
            QuestionCard(who: row.shownName, model: row.model, gist: Gist.clean(row.question?.gist ?? "", most: 240).nonEmpty ?? "\(row.shownName) is waiting for you.",
                options: row.question?.options ?? [],
                sent: row.question.map { model.answered[row.id] == $0.fingerprint } ?? false,
                answer: { model.answerAgent(row, option: $0) }, other: { model.answerInWords(row) })
            .transition(QuestionCard.comes)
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
    /// Puts the question away without an answer, for the orchestrator's own.
    var dismiss: (() -> Void)?
    @Environment(\.textScale) private var scale

    /// How a card comes and goes: a fade, and a rise of one unit.
    static let comes = AnyTransition.opacity.combined(with: .offset(y: Theme.unit))

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            HStack(spacing: 8) {
                Circle().fill(Theme.color(.needsYou)).frame(width: 7, height: 7)
                SwiftUI.Text("\(who) asks").font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.color(.needsYou))
                if let model { ModelTag(name: model) }
            }
            SwiftUI.Text(gist).font(Crew.font(15, scale, .medium)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if sent {
                SwiftUI.Text("Answer sent").font(Crew.small(scale)).foregroundStyle(Theme.muted)
                    .transition(.opacity)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
                .transition(.opacity)
            }
        }
        .eased(Stage.Motion.quick, value: sent)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Crew.Radius.card, style: .continuous).fill(Crew.card))
        .overlay(RoundedRectangle(cornerRadius: Crew.Radius.card, style: .continuous).strokeBorder(Theme.color(.needsYou).opacity(0.45), lineWidth: Crew.hair))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(who) asks: \(gist)")
        .probe("question")
    }
}

extension QuestionCard {
    /// The options to show, each with its own number. Claude Code's own last rows,
    /// "Type something." and "Chat about this", are what Other and the entry box are,
    /// so they are not shown as answers (Dec 2).
    static func choices(_ options: [String]) -> [(number: Int, text: String)] {
        let own = ["type something", "chat about this"]
        return options.prefix(9).enumerated().map { (number: $0.offset + 1, text: $0.element) }
            .filter { option in !own.contains { option.text.lowercased().hasPrefix($0) } }
    }

    @ViewBuilder var buttons: some View {
        ForEach(Self.choices(options), id: \.number) { choice in
            Button { answer(choice.number) } label: { SwiftUI.Text(Gist.short(choice.text, most: 60)).fixedSize(horizontal: false, vertical: true) }
                .buttonStyle(ChoiceButton(primary: choice.number == 1))
                .accessibilityLabel("Answer \(choice.text)")
        }
        Button("Other…", action: other).buttonStyle(ChoiceButton(primary: false, quiet: true))
        if let dismiss {
            // The way out of a question whose options keep it open, as Esc in Claude Code.
            Button("Dismiss  Esc", action: dismiss).buttonStyle(ChoiceButton(primary: false, quiet: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Dismiss the question without an answer")
        }
    }
}

struct ChoiceButton: ButtonStyle {
    var primary: Bool
    var quiet = false
    @Environment(\.textScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Crew.font(13.5, scale, primary ? .semibold : .regular))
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
