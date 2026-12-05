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

/// The keys of Claude Code's prompt. Enter sends, and queues while the orchestrator
/// works. Shift Enter, Option Enter, Ctrl J and a backslash before Enter break the
/// line. Ctrl Enter and Ctrl X Ctrl S send now. Esc stops the turn, twice it clears
/// what is written. Ctrl C stops, or clears. Up on the first line takes back what
/// waits, else it is what was sent.
final class MessageText: NSTextView {
    weak var model: AppModel?
    var onHeight: (CGFloat) -> Void = { _ in }
    var placeholder = "" { didSet { needsDisplay = true } }
    /// How far back in what was sent, 0 is what is being written.
    private var back = 0
    /// Ctrl X was pressed: the next key ends the chord.
    private var chord: Date?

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
        // The `/` menu takes the arrows, Tab, Return and Escape while it is open.
        if model.slash.open, chord == nil {
            switch event.keyCode {
            case Key.up where flags.isEmpty, Key.p where flags == .control: return model.moveSlash(-1)
            case Key.down where flags.isEmpty, Key.n where flags == .control: return model.moveSlash(1)
            case Key.tab where flags.isEmpty: return model.acceptSlash(run: false)
            case Key.returnKey where flags.isEmpty, Key.enter where flags.isEmpty: return model.acceptSlash(run: true)
            case Key.escape where flags.isEmpty: return model.closeSlash()
            default: break
            }
        }
        if let armed = chord {
            chord = nil
            if Date().timeIntervalSince(armed) < Self.chordTime {
                switch event.keyCode {
                case Key.s where flags == .control: return model.sendNow()
                case Key.returnKey where flags.isEmpty || flags == .control: return model.sendMessage()
                default: break
                }
            }
        }
        switch event.keyCode {
        case Key.returnKey where flags.isEmpty, Key.enter where flags.isEmpty:
            if endsInBackslash { return breakLine(droppingBackslash: true) }
            model.sendMessage()
        case Key.returnKey where flags == .control, Key.enter where flags == .control: model.sendNow()
        case Key.x where flags == .control: chord = Date()
        case Key.j where flags == .control: breakLine(droppingBackslash: false)
        case Key.c where flags == .control: model.controlC()
        case Key.escape where flags.isEmpty: model.escape()
        case Key.tab where flags == .shift: model.keyToOrchestrator("\u{1b}[Z")
        case Key.up where flags.isEmpty && onFirstLine && !model.queued.isEmpty: model.takeBackQueued()
        case Key.up where flags.isEmpty && selectedRange().location == 0: recall(1)
        case Key.down where flags.isEmpty && back > 0: recall(-1)
        default: super.keyDown(with: event)
        }
    }

    /// Long enough for the second key of Ctrl X Ctrl S.
    static let chordTime: TimeInterval = 2

    enum Key {
        static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53, tab: UInt16 = 48
        static let up: UInt16 = 126, down: UInt16 = 125
        static let s: UInt16 = 1, x: UInt16 = 7, c: UInt16 = 8, j: UInt16 = 38, n: UInt16 = 45, p: UInt16 = 35
    }

    /// The insertion point is on the first line, with nothing selected.
    private var onFirstLine: Bool {
        let range = selectedRange()
        guard range.length == 0 else { return false }
        return !(string as NSString).substring(to: min(range.location, (string as NSString).length)).contains("\n")
    }

    /// A backslash right before the insertion point, Claude Code's way to break a line.
    private var endsInBackslash: Bool {
        let range = selectedRange()
        guard range.length == 0, range.location > 0 else { return false }
        return (string as NSString).substring(with: NSRange(location: range.location - 1, length: 1)) == "\\"
    }

    private func breakLine(droppingBackslash: Bool) {
        let range = selectedRange()
        let replaced = droppingBackslash ? NSRange(location: range.location - 1, length: 1) : range
        insertText("\n", replacementRange: replaced)
    }

    private func recall(_ step: Int) {
        guard let model else { return }
        let wanted = min(max(back + step, 0), model.sent.count)
        guard wanted != back else { return }
        put(wanted == 0 ? "" : model.sent[model.sent.count - wanted], replacing: true)
        back = wanted
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    /// After "/name " the command's argument hint, dimmed, until an argument is written.
    private func drawArgumentHint() {
        guard let hint = model?.slash.hint, let font, let manager = layoutManager, let container = textContainer else { return }
        let length = (string as NSString).length
        guard length > 0 else { return }
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: length - 1, length: 1), actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let line = manager.lineFragmentRect(forGlyphAt: max(glyphs.location, 0), effectiveRange: nil)
        let origin = NSPoint(x: box.maxX + textContainerInset.width, y: line.minY + lift + textContainerInset.height)
        (hint as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: Theme.mutedNS])
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        drawArgumentHint()
        guard string.isEmpty, let font else { return }
        (placeholder as NSString).draw(
            at: NSPoint(x: 0, y: lift), withAttributes: [.font: font, .foregroundColor: Theme.mutedNS])
    }
}
