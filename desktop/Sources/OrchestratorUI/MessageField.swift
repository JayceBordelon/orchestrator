import AppKit
import OrchestratorCore
import SwiftUI

/// AppKit's own text view, for input methods, undo and dictation.
struct MessageField: NSViewRepresentable {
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
        view.registerForDraggedTypes(view.readablePasteboardTypes)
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

    /// Files, pictures, videos and promised files can be dropped here, not only text.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.fileURL, .png, .tiff]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if AppModel.takes(sender.draggingPasteboard) { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if AppModel.takes(sender.draggingPasteboard) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if AppModel.takes(sender.draggingPasteboard), model?.takeDrop(sender.draggingPasteboard) == true { return true }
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
