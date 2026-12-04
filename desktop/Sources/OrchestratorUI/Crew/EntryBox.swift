import OrchestratorCore
import SwiftUI

/// The only input: docked under the conversation, as wide as its column. It grows
/// to six lines. Return sends, Shift Return breaks the line. Dropped or pasted files
/// and pictures sit above the text as chips and go with the message.
struct EntryBox: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    /// Alone in an empty window, larger and with nothing around it.
    var alone = false
    @Environment(\.textScale) private var scale
    @Environment(\.crewGutter) private var gutter
    @State private var textHeight: CGFloat = 20

    private var line: CGFloat { 22.5 * scale }
    private var fieldHeight: CGFloat { min(max(textHeight, line), line * CGFloat(Crew.entryLines)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let said = told {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SwiftUI.Text(said).font(Crew.small(scale)).foregroundStyle(Theme.color(.needsYou))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss") {
                        store.dismissAnswerProblem()
                        model.notice = nil
                    }
                    .buttonStyle(.plain).font(Crew.small(scale)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 6)
                .transition(.opacity)
            }
            ForEach(model.passed.prefix(2)) { passed in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SwiftUI.Text(Gist.short(passed.sentence, most: 200)).font(Crew.small(scale))
                        .foregroundStyle(passed.stays ? Theme.color(.needsYou) : Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss") { model.dismissPassed(passed.id) }.buttonStyle(.plain).font(Crew.small(scale)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 6)
                .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.attachments.isEmpty { AttachmentChips(model: model).transition(.opacity) }
                    MessageField(model: model, height: $textHeight, scale: scale, placeholder: placeholder)
                        .frame(height: fieldHeight)
                }
                .padding(.vertical, alone ? 16 : 12)
                .padding(.leading, alone ? 20 : 16)
                Button { model.sendMessage() } label: {
                    Image(systemName: "arrow.up")
                        .font(Crew.font(14, scale, .bold))
                        .foregroundStyle(model.canSend ? Crew.onAccent : Theme.muted)
                        .frame(width: 30 * scale, height: 30 * scale)
                        .background(Circle().fill(model.canSend ? Theme.accent : Theme.text.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .probe("send")
                .allowsHitTesting(model.canSend)
                .accessibilityLabel("Send")
                .accessibilityRespondsToUserInteraction(model.canSend)
                .padding(.trailing, alone ? 12 : 9)
                .padding(.bottom, alone ? 11 : 8)
            }
            .background(RoundedRectangle(cornerRadius: alone ? Crew.Radius.alone : Crew.Radius.entry, style: .continuous).fill(Crew.card))
            .overlay(RoundedRectangle(cornerRadius: alone ? Crew.Radius.alone : Crew.Radius.entry, style: .continuous).strokeBorder(Theme.line, lineWidth: Crew.hair))
            .shadow(color: Theme.black.opacity(alone ? 0.06 : 0.04), radius: alone ? 14 : 8, y: alone ? 4 : 2)
        }
        // A chip, a word above the box: each fades in where the box makes room, and out.
        // What he types never starts it.
        .eased(Stage.Motion.panel, value: model.attachments)
        .eased(Stage.Motion.panel, value: told)
        .eased(Stage.Motion.panel, value: model.passed.prefix(2).map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message to the orchestrator")
    }

    private var told: String? { store.answerProblem ?? model.notice }

    private var placeholder: String {
        if store.location.isWatched { return "Only watching. Write to the orchestrator where it runs now." }
        guard store.master != nil, store.phase == .live else { return "Message" }
        if store.masterState == .blocked { return "Answer above, or write what it should do" }
        if alone { return "What should get done?" }
        // In the rail there is no room for the longer one, and the queue says it anyway.
        return store.masterState == .working && gutter >= 28 ? "Message, it sends when the orchestrator is free" : "Message"
    }
}
