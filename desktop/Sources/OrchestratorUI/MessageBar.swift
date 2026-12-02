import AppKit
import OrchestratorCore
import SwiftUI

/// The one place to type. Glass directly on the window.
struct MessageBar: View {
    static let least: CGFloat = 53

    static func sendWidth(_ scale: CGFloat) -> CGFloat {
        ("Send" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15 * scale)]).width.rounded(.up) + 30
    }

    /// The height of Send and its place over the foot of the field, in the middle
    /// of one line of text.
    static func send(_ scale: CGFloat, tight: Bool) -> (height: CGFloat, foot: CGFloat) {
        let field = max(tight ? WindowLayout.field(scale) : least, 22.5 * scale + (tight ? 18 : 30))
        let height = min((tight ? 26 : 32.5) * max(scale, 1), field - 14)
        return (height, scale <= 1 && !tight ? 11 : (field - height) / 2)
    }

    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @Environment(\.textScale) private var scale
    @State private var textHeight: CGFloat = 18

    private var line: CGFloat { 22.5 * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !lines.isEmpty || !model.outbox.isEmpty, room >= 24 { above.modifier(Tall(limit: room)) }
            field
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Theme.clear
                .onAppear { model.onBarHeight(proxy.size.height, fieldHeight) }
                .onChange(of: [proxy.size.height, fieldHeight]) { model.onBarHeight(proxy.size.height, fieldHeight) }
        })
        // Without a least it is as tall as what is in it, and while the bar still
        // grows the host puts the middle of that in its own, so the field is under it.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message to the orchestrator")
    }

    @Environment(\.layout) private var layout

    /// What the field leaves for what stands over it.
    private var room: CGFloat { (layout?.barMost ?? 400) - fieldHeight }

    /// What waits for an answer, then what is queued. What has no room is a count.
    private var above: some View {
        let queued = model.outbox.prefix(3)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) {
                Fit($0.element, color: Theme.color(.needsYou)).modifier(Leading(size: 15, line: 22.5))
                    .padding(.bottom, $0.offset == lines.count - 1 ? 8 : 0)
            }
            ForEach(Array(queued.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                    Fit(text, .small, color: Theme.muted)
                    Spacer(minLength: 0)
                    Button("Edit") { model.editQueued(index) }.buttonStyle(GlassButton()).probe("edit")
                }
                .padding(.bottom, 9)
            }
            if model.outbox.count > queued.count {
                Fit("and \(model.outbox.count - queued.count) more queued", .small, color: Theme.muted).padding(.bottom, 9)
            }
        }
        .padding(.horizontal, 6)
    }

    private var isTight: Bool { layout?.isTight ?? false }
    /// Over and under the text.
    private var pad: CGFloat { isTight ? 9 : 15 }
    private var fieldHeight: CGFloat {
        let most = layout?.barMost ?? 400
        let least = min(isTight ? WindowLayout.field(scale) : Self.least, most)
        return max(least, min(min(max(textHeight, line), 150 * max(scale, 1)) + 2 * pad, most))
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 0) {
            MessageField(model: model, height: $textHeight, scale: scale, placeholder: placeholder)
                .padding(.leading, isTight ? 13 : 19).padding(.vertical, pad)
                .frame(height: fieldHeight)
            Button { model.sendMessage() } label: {
                Fit("Send", whole: true)
                    .frame(width: Self.sendWidth(scale), height: Self.send(scale, tight: isTight).height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .probe("send")
            .opacity(model.canSend ? 1 : 0.35)
            .allowsHitTesting(model.canSend)
            // Said so to VoiceOver too, without another look than the one above.
            .accessibilityRespondsToUserInteraction(model.canSend)
            .padding(.leading, isTight ? 10 : 18).padding(.trailing, isTight ? 7.5 : 11)
            .padding(.bottom, Self.send(scale, tight: isTight).foot)
        }
    }

    /// What waits for an answer, two at most and then a count, and what went
    /// wrong.
    private var lines: [String] {
        let waiting = store.waiting.map { row in
            let asked = row.question?.gist ?? ""
            return asked.isEmpty ? "\(row.shownName) is waiting for you" : "\(row.shownName): \(Self.inside(asked))"
        }
        let more = waiting.count > 2 ? ["and \(waiting.count - 2) more"] : []
        return Array(waiting.prefix(2)) + more + [store.answerProblem ?? model.notice].compactMap { $0 }
    }

    /// A sentence after a colon does not start large, but for a name.
    static func inside(_ text: String) -> String {
        guard text.dropFirst().first?.isLowercase == true else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    private var placeholder: String {
        if store.location.isWatched { return "Only watching. Write to the orchestrator where it runs now." }
        // Nothing is there yet, or any more, that could ask.
        guard store.master != nil, store.phase == .live else { return "Message" }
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
        view.setLine(22.5 * scale)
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

    /// How far a line's text is under its top.
    private var lift: CGFloat {
        guard let font else { return 0 }
        return max(0, (line - (font.ascender - font.descender + font.leading)) / 2)
    }

    private var line: CGFloat = 0

    func setLine(_ height: CGFloat) {
        guard height != line, let font else { return }
        line = height
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        defaultParagraphStyle = style
        let baseline = (height - (font.ascender - font.descender)) / 2
        typingAttributes = [.font: font, .foregroundColor: Theme.textNS, .paragraphStyle: style, .baselineOffset: baseline]
        textStorage?.setAttributes(typingAttributes, range: NSRange(location: 0, length: (string as NSString).length))
    }

    func report() {
        guard let container = textContainer, let manager = layoutManager else { return }
        manager.ensureLayout(for: container)
        onHeight(manager.usedRect(for: container).height.rounded(.up))
    }

    /// Files and pictures too, text without its looks.
    override func paste(_ sender: Any?) {
        if model?.put(from: .general) == true { return }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if model?.put(from: sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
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
            at: NSPoint(x: 0, y: lift), withAttributes: [.font: font, .foregroundColor: Theme.mutedNS])
    }
}
