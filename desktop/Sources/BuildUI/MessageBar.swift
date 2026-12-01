import AppKit
import BuildCore
import SwiftUI

/// The one place to type. Glass directly on the window.
struct MessageBar: View {
    static let least: CGFloat = 51

    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @Environment(\.textScale) private var scale
    @State private var textHeight: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.unit) {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { Fit($0.element, color: Theme.color(.needsYou)) }
                }
                .modifier(Tall(limit: 90))
            }
            ForEach(Array(model.outbox.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                    Fit(text, .small, color: Theme.muted)
                    Spacer(minLength: 0)
                    Button("Edit") { model.editQueued(index) }.buttonStyle(GlassButton())
                }
            }
            HStack(alignment: .bottom, spacing: Theme.unit) {
                MessageField(model: model, height: $textHeight, scale: scale, placeholder: placeholder)
                    .frame(height: min(max(textHeight, 22), 150))
                Button { model.toggleTerminalKeys() } label: {
                    Image(systemName: model.wantsTerminal ? "keyboard.fill" : "keyboard")
                        .font(TextStyle.field.font(scale))
                        .foregroundStyle(model.wantsTerminal ? Theme.accent : Theme.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Keys to the terminal, for menus and pickers (⌥⌘T)")
                .accessibilityLabel("Keys to the terminal")
                .accessibilityAddTraits(model.wantsTerminal ? .isSelected : [])
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Panel { Theme.clear })
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Theme.clear
                .onAppear { model.onBarHeight(proxy.size.height) }
                .onChange(of: proxy.size.height) { model.onBarHeight(proxy.size.height) }
        })
        .frame(maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message to the orchestrator")
    }

    /// What waits for an answer, two at most and then a count, and what went
    /// wrong.
    private var lines: [String] {
        let waiting = store.waiting.map { row in
            let asked = row.question?.gist ?? ""
            return asked.isEmpty ? "\(row.name) is waiting for you" : "\(row.name): \(asked)"
        }
        let more = waiting.count > 2 ? ["and \(waiting.count - 2) more"] : []
        return Array(waiting.prefix(2)) + more + [store.answerProblem ?? model.notice].compactMap { $0 }
    }

    private var placeholder: String {
        if model.wantsTerminal { return "Keys go to the terminal, ⌥⌘T brings them back" }
        if model.keysGoToTerminal { return "The orchestrator asks something, keys go to its terminal" }
        return store.waiting.isEmpty ? "Message" : "Answer"
    }
}

/// AppKit's own text view, for input methods, undo and dictation.
private struct MessageField: NSViewRepresentable {
    let model: AppModel
    @Binding var height: CGFloat
    let scale: CGFloat
    let placeholder: String

    func makeNSView(context: Context) -> NSScrollView {
        let view = MessageText()
        view.model = model
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = .zero
        view.setAccessibilityLabel("Message to the orchestrator")
        view.onHeight = { found in DispatchQueue.main.async { height = found } }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        model.messageText = view
        view.string = model.draft
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? MessageText else { return }
        view.font = .systemFont(ofSize: 15 * scale)
        view.textColor = Theme.textNS
        view.insertionPointColor = Theme.textNS
        view.placeholder = placeholder
        view.report()
    }
}

/// Enter sends, Shift Enter breaks the line, Up at the start is what was sent.
final class MessageText: NSTextView {
    weak var model: AppModel?
    var onHeight: (CGFloat) -> Void = { _ in }
    var placeholder = "" { didSet { needsDisplay = true } }
    /// How far back in what was sent, 0 is what is being written.
    private var back = 0

    override func didChangeText() {
        super.didChangeText()
        model?.draft = string
        back = 0
        report()
    }

    func report() {
        guard let container = textContainer, let manager = layoutManager else { return }
        manager.ensureLayout(for: container)
        onHeight(manager.usedRect(for: container).height.rounded(.up))
    }

    /// With nothing selected here, what is selected in a pane.
    override func copy(_ sender: Any?) {
        if selectedRange().length > 0 { return super.copy(sender) }
        model?.copyFromPanes()
    }

    /// Replaces or adds text as if it was typed, so undo takes it back.
    func put(_ text: String, replacing: Bool = false) {
        let range = replacing ? NSRange(location: 0, length: (string as NSString).length) : selectedRange()
        insertText(text, replacementRange: range)
    }

    override func keyDown(with event: NSEvent) {
        // An input method has its own use for Enter and the arrows.
        guard !hasMarkedText(), let model else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        switch event.keyCode {
        case 36 where flags.isEmpty, 76 where flags.isEmpty: model.sendMessage()
        case 53 where flags.isEmpty: model.escape()
        case 48 where flags == .shift: model.keyToOrchestrator("\u{1b}[Z")
        case 126 where flags.isEmpty && selectedRange().location == 0: recall(1)
        case 125 where flags.isEmpty && back > 0: recall(-1)
        default: super.keyDown(with: event)
        }
    }

    private func recall(_ step: Int) {
        guard let model else { return }
        let wanted = min(max(back + step, 0), model.sent.count)
        guard wanted != back else { return }
        put(wanted == 0 ? "" : model.sent[model.sent.count - wanted], replacing: true)
        back = wanted
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        guard string.isEmpty, let font else { return }
        (placeholder as NSString).draw(
            at: .zero, withAttributes: [.font: font, .foregroundColor: Theme.mutedNS.withAlphaComponent(0.7)])
    }
}
