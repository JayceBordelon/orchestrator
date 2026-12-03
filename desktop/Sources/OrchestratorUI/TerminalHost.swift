import AppKit
import OrchestratorCore
import SwiftTerm
import SwiftUI

/// Where the preferences of the app live, so tests can use their own.
public enum Preferences {
    nonisolated(unsafe) public static var defaults = UserDefaults.standard

    /// One size for all text. The terminal's own gives way where it must.
    static var fontSize: CGFloat { (14 * textScale * 2).rounded() / 2 }

    /// Light on strands when agents talk, and around what works.
    static var lights: Bool {
        get { defaults.object(forKey: "lights") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "lights") }
    }

    /// The Dock's badge, off unless it is wanted.
    static var badge: Bool {
        get { defaults.bool(forKey: "badge") }
        set { defaults.set(newValue, forKey: "badge") }
    }

    /// The longest line of text the orchestrator's pane gives its program.
    static let maxColumns = 110

    /// The size of all text, 1 is the design's own.
    static var textScale: CGFloat {
        get {
            let scale = defaults.double(forKey: "textScale")
            return scale == 0 ? 1 : min(max(scale, 0.8), 2)
        }
        set { defaults.set(Double(min(max(newValue, 0.8), 2)), forKey: "textScale") }
    }

    static func terminalFont(_ size: CGFloat = fontSize) -> NSFont {
        if let name = defaults.string(forKey: "terminalFontName"), let font = NSFont(name: name, size: size) {
            return font
        }
        return NSFont.userFixedPitchFont(ofSize: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// SwiftTerm as a pure screen: the server owns the terminal, so whatever the
/// screen would answer to its own frames must not reach the program.
final class ScreenView: TerminalView {
    var feeding = false
    var onPasteText: ((String) -> Void)?
    var onPasteImage: ((Data) -> Void)?
    var onFocus: (() -> Void)?

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        // Answers of the emulation. Keys come through the delegate.
    }

    override func paste(_ sender: Any) {
        let board = NSPasteboard.general
        if let text = board.string(forType: .string) {
            onPasteText?(text)
        } else if let picture = Self.picture(on: board) {
            onPasteImage?(picture)
        }
    }

    static func picture(on board: NSPasteboard) -> Data? {
        if let png = board.data(forType: .png) { return png }
        return board.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
    }

    var cellHeight: CGFloat { bounds.height > 0 ? cellSize.height : 0 }
    /// The height of text in its row, without the room over it.
    var textHeight: CGFloat { (font.ascender - font.descender + font.leading).rounded(.up) }

    // Selection and links only, and only from the host below.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One live terminal: the screen, its stream and what the mouse does.
@MainActor
public final class TerminalHost: NSView, TerminalViewDelegate {
    public let paneID: String
    let screen: ScreenView
    private let location: RuntimeLocation
    private var stream: TerminalStream?
    private var mouseCaptured = false
    private var scrollRest: CGFloat = 0
    private var mouseButtonDown = false
    private(set) var connected = false
    /// Only for the test hooks.
    static var live: [TerminalHost] { pool.allObjects }
    private static let pool = NSHashTable<TerminalHost>.weakObjects()

    var onState: ((Bool) -> Void)?
    var onEnded: ((String?) -> Void)?
    var onMismatch: ((UInt32) -> Void)?
    var onFocus: (() -> Void)?
    /// A click in a pane that takes no keys is over.
    var onReleased: (() -> Void)?
    var onNotice: ((String) -> Void)?
    static let clipboardMost = 100 * 1024
    private static var lastBell = -1.0
    /// Tests have their own.
    var pasteboard = NSPasteboard.general
    var beep: () -> Void = { NSSound.beep() }
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Time from a key to the first frame after it, for the latency test.
    var onEcho: ((TimeInterval) -> Void)?
    private var keySent: CFAbsoluteTime?
    /// Panes are for seeing. What is typed into one goes to the message bar.
    var toMessage: ((String) -> Void)?
    var imageToMessage: ((Data) -> Void)?
    /// Whether keys reach the program itself.
    var writable: () -> Bool = { false }
    /// Whether the program's own input line has a use now.
    var keepsInput: () -> Bool = { false }
    /// Whether scrolling would reach a question, where a wheel is a key.
    var scrolls: () -> Bool = { true }
    private let isMaster: Bool
    /// What the person said, drawn by the app over rows the screen leaves empty.
    private var said: [SaidView] = []

    public init(paneID: String, location: RuntimeLocation, isMaster: Bool = false, metal: Bool = true) {
        self.isMaster = isMaster
        writable = { isMaster }
        self.paneID = paneID
        self.location = location
        screen = ScreenView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        wantsLayer = true
        screen.terminalDelegate = self
        screen.autoresizingMask = []
        // It draws when its text changed, not because its pane moved.
        screen.layerContentsRedrawPolicy = .onSetNeedsDisplay
        screen.optionAsMetaKey = true
        screen.allowMouseReporting = false
        screen.changeScrollback(0)
        // Where there is hardly room its screen keeps its size, so the program is not
        // resized, and does not lie over what stands above it.
        clipsToBounds = true
        addSubview(screen)
        registerForDraggedTypes([.fileURL, .string])
        applyTheme()
        if metal {
            // CoreText is the fallback, so a Mac without Metal still works.
            do { try screen.setUseMetal(true) } catch { Log.shared.error("metal: \(error)") }
        }
        screen.onPasteText = { [weak self] in self?.paste($0) }
        screen.onPasteImage = { [weak self] in self?.paste(image: $0) }
        Self.pool.add(self)
        setAccessibilityElement(false)
        screen.setAccessibilityLabel("Terminal of \(paneID)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Connection

    func connect() {
        guard stream == nil else { return }
        let stream = TerminalStream(location: location, target: paneID, size: gridSize(), keepsInput: isMaster) {
            [weak self] events in
            // One hop for a batch, so a flood can not queue a million blocks.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(events) } }
        }
        self.stream = stream
        stream.start()
    }

    /// Why nothing comes from the program any more. Nil while it does.
    private(set) var ended: String?

    /// The person wants it here again.
    func takeBack() {
        guard stream == nil else { return }
        ended = nil
        connect()
    }

    func disconnect() {
        stream?.close()
        stream = nil
    }

    func handle(_ events: [TerminalStream.Event]) {
        // Once for a batch, however many frames are in it.
        var isNew = false
        // The master's host is kept out of sight, and no one sees what it would find:
        // looking walks every cell of the screen, 5 to 10 times a second while it works.
        // Out of a window it only notes that a look is owed.
        defer {
            if isNew {
                if window != nil { showSaid() } else { owesLook = true }
            }
        }
        for event in events {
            switch event {
            case .connected:
                connected = true
                ended = nil
                onEnded?(nil)
                onState?(true)
            case .disconnected:
                connected = false
                onState?(false)
            case let .ended(reason):
                connected = false
                stream?.close()
                stream = nil
                ended = Text.clean(reason ?? "It ended.")
                onState?(false)
                onEnded?(ended)
            case let .frame(_, data):
                feed(data)
                isNew = true
                if let sent = keySent {
                    keySent = nil
                    onEcho?(CFAbsoluteTimeGetCurrent() - sent)
                }
            case let .keyboard(flags, _):
                // The screen encodes keys, so it has to know the mode.
                feed(Data("\u{1b}[=\(flags);1u".utf8))
            case let .mouse(captured):
                mouseCaptured = captured
            case .bell:
                // Only the orchestrator's, and not more than one a second.
                let now = CACurrentMediaTime()
                if isMaster, !location.isWatched, now - Self.lastBell >= 1 {
                    Self.lastBell = now
                    beep()
                }
            case let .clipboard(base64):
                // Where it runs now has already done it.
                if location.isWatched { continue }
                // An agent could put a command there that is pasted elsewhere.
                guard isMaster, base64.utf8.count <= Self.clipboardMost / 3 * 4 + 4 else { continue }
                if let data = Data(base64Encoded: base64), data.count <= Self.clipboardMost,
                    let text = String(data: data, encoding: .utf8)
                {
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                }
            case let .notice(text): onNotice?(Text.clean(text))
            case let .versionMismatch(server): onMismatch?(server)
            }
        }
    }

    func show(_ data: Data) {
        feed(data)
        showSaid()
    }

    private func feed(_ data: Data) {
        screen.feeding = true
        data.withUnsafeBytes { raw in
            screen.feed(byteArray: ArraySlice(raw.bindMemory(to: UInt8.self)))
        }
        screen.feeding = false
    }

    /// Down to the last row with anything on it, or the cursor.
    var usedHeight: CGFloat {
        let terminal = screen.getTerminal()
        let last = (0..<terminal.rows).last { !isBlank($0) } ?? 0
        let rows = max(last, terminal.getCursorLocation().y) + 1
        return bounds.height - screen.frame.maxY + CGFloat(rows) * screen.cellHeight + screen.frame.minY
    }

    /// The ground of what the person said is a plain grey. A diff, a quote or a
    /// menu on a color of its own is something a program says.
    static func isSaidGround(_ color: Attribute.Color) -> Bool {
        switch color {
        case let .ansi256(code): return code >= 232
        case let .trueColor(red, green, blue): return max(red, green, blue) - min(red, green, blue) <= 8
        default: return false
        }
    }

    /// How often it looked, for tests.
    private(set) var looks = 0
    private var isCaretHidden = false

    private func showCaret() {
        let ink = Theme.terminalTextNS.usingColorSpace(.sRGB) ?? Theme.terminalTextNS
        screen.caretColor = isCaretHidden ? ink.withAlphaComponent(0) : ink
    }

    /// For tests.
    var saidTexts: [String] { said.map(\.text) }

    /// Finds the person's own lines on the screen and draws them as what they
    /// are. A selection shows the rows as they came.
    /// Output came while no window held it.
    private var owesLook = false

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, owesLook { showSaid() }
    }

    func showSaid() {
        owesLook = false
        looks += 1
        let terminal = screen.getTerminal()
        let found = isMaster && screen.getSelection()?.isEmpty != false
            ? SaidLines.find(rows: terminal.rows, isWrapped: { terminal.getLine(row: $0)?.isWrapped ?? false }) { row, column in
                guard let line = terminal.getLine(row: row), column < terminal.cols else { return nil }
                let cell = line[column]
                // The second half of a wide character has no text of its own.
                let isHalf = cell.width == 0
                let character = terminal.getCharacter(for: cell)
                // Nothing in the last column of a row that goes on is where a wide character
                // did not fit (139).
                let isPad = character == "\0" && column == terminal.cols - 1
                return (isHalf || isPad ? "" : character == "\0" ? " " : String(character), Self.isSaidGround(cell.attribute.bg))
            }.map { item in
                // Drawn again and larger than the screen has it.
                SaidLines.Item(rows: item.rows, text: Masked.seen(item.text))
            }.filter { item in
                // One that is taller than its rows would lie over others.
                SaidView.size(of: item.text, font: fontSize, width: screen.frame.width).height
                    <= CGFloat(item.rows.count) * screen.cellHeight + 2 * SaidView.top + 1
            } : []
        let idle = isMaster && !keepsInput() && screen.getSelection()?.isEmpty != false
            ? IdleInput.find(rows: terminal.rows, isShort: {
                // The mark alone, with what may stand before it.
                terminal.getLine(row: $0).map { $0.getTrimmedLength() <= 8 } ?? false
            }) { terminal.getLine(row: $0)?.translateToString(trimRight: true).trimmingCharacters(in: .whitespaces) ?? "" } : []
        screen.hiddenRows = idle.union(found.flatMap { Array($0.rows) })
        let hidesCaret = idle.contains(terminal.getCursorLocation().y)
        if hidesCaret != isCaretHidden {
            isCaretHidden = hidesCaret
            showCaret()
        }
        let height = screen.frame.height > 0 ? screen.cellHeight : 0
        while said.count > found.count { said.removeLast().removeFromSuperview() }
        while said.count < found.count {
            let view = SaidView()
            addSubview(view)
            said.append(view)
        }
        for (view, item) in zip(said, found) {
            view.text = item.text
            view.fontSize = fontSize
            var size = view.fitting(screen.frame.width)
            let isBelowBlank = isBlank(item.rows.upperBound + 1)
            // Between two lines it has only the room over the text of the next.
            let spare = height - screen.textHeight
            if !isBelowBlank { size.height = min(size.height, CGFloat(item.rows.count) * height + spare - 2) }
            // Text stands at the foot of its row. With room under it, it is closer
            // to what answers it.
            let near: CGFloat = isBelowBlank ? Theme.Terminal.near : 0
            let middle = screen.frame.maxY - CGFloat(item.rows.lowerBound + item.rows.upperBound + 1) / 2 * height
                - spare / 2 - near
            view.frame = NSRect(
                x: screen.frame.minX, y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
        }
    }

    private func isBlank(_ row: Int) -> Bool {
        let terminal = screen.getTerminal()
        guard row < terminal.rows, let line = terminal.getLine(row: row) else { return false }
        return line.getTrimmedLength() == 0
    }

    /// The one gate of all input of this terminal.
    private func mayInput() -> Bool { writable() }

    /// What a person typed, without keys that would do something.
    static func plain(_ data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\u{1b}") else { return "" }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .control
        }))
    }

    private func type(_ data: Data) {
        guard mayInput() else { return toMessage?(Self.plain(data)) ?? () }
        guard stream != nil else { return onNotice?(TerminalStream.dropped) ?? () }
        keySent = CFAbsoluteTimeGetCurrent()
        screen.selectNone()
        stream?.input(data)
    }

    /// As one bracketed paste. The server turns it into whatever the program
    /// asked for, and text can not end the bracket early.
    func paste(_ text: String) {
        guard mayInput() else { return toMessage?(text) ?? () }
        guard stream != nil else { return onNotice?(TerminalStream.dropped) ?? () }
        stream?.input(Self.bracketed(text))
    }

    /// A single key from the message bar, such as Escape.
    func send(key: String) {
        guard stream != nil else { return onNotice?(TerminalStream.dropped) ?? () }
        stream?.input(Data(key.utf8), waits: false)
    }

    /// Puts an image where the focus is, if that is master.
    func paste(image: Data) {
        guard mayInput() else { return imageToMessage?(image) ?? () }
        guard stream != nil else { return onNotice?(TerminalStream.dropped) ?? () }
        stream?.send(.clipboardImage(ext: "png", image))
    }

    static func bracketed(_ text: String) -> Data {
        let clean = text.replacingOccurrences(of: "\u{1b}", with: "")
        return Data("\u{1b}[200~\(clean)\u{1b}[201~".utf8)
    }

    // MARK: Looks

    func applyTheme() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // The panel under it is the background, so the glass is one piece.
            screen.nativeBackgroundColor = (Theme.terminalNS.usingColorSpace(.sRGB) ?? Theme.terminalNS)
                .withAlphaComponent(SolidSurfaces().isSolid ? 1 : 0)
            screen.nativeForegroundColor = Theme.terminalTextNS.usingColorSpace(.sRGB) ?? Theme.terminalTextNS
            screen.cellBackgroundOpacity = SolidSurfaces().isSolid ? 1 : 0.82
            showCaret()
            screen.installColors(
                Theme.ansi(dark: dark).map {
                    SwiftTerm.Color(
                        red: UInt16($0 >> 16 & 0xFF) * 257, green: UInt16($0 >> 8 & 0xFF) * 257,
                        blue: UInt16($0 & 0xFF) * 257)
                })
        }
        // The server scrolls, so the screen has nothing to show a bar for.
        for view in screen.subviews where view is NSScroller { view.isHidden = true }
        screen.needsDisplay = true
        let font = Preferences.terminalFont(fontSize)
        if screen.font != font { screen.font = font }
        let natural = font.ascender - font.descender + font.leading
        let spacing = (Theme.Terminal.line * font.pointSize / Theme.Terminal.size - 0.5) / natural
        if abs(screen.lineSpacing - spacing) > 0.001 { screen.lineSpacing = spacing }
        screen.headInk = Theme.goldNS
        screen.headCharacters = ["⏺", "●"]
        said.forEach { $0.needsDisplay = true }
        needsLayout = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    static let inset: CGFloat = 23

    /// Where its text stands, as the window's layout says. Without one it fills
    /// its view.
    struct Place: Equatable { var left: CGFloat, width: CGFloat, top: CGFloat, bottom: CGFloat, font: CGFloat }
    var place: Place? {
        didSet {
            guard place != oldValue else { return }
            if place?.font != oldValue?.font { applyTheme() }
            needsLayout = true
        }
    }
    /// The program's own cells, where it is only watched: all of it is shown, in
    /// smaller text where it has more than fits.
    var watched: (columns: Int, rows: Int)? {
        didSet {
            guard watched?.columns != oldValue?.columns || watched?.rows != oldValue?.rows else { return }
            needsLayout = true
        }
    }
    private var fontSize: CGFloat {
        let size = place?.font ?? Preferences.fontSize
        guard let watched, watched.columns > 1, watched.rows > 1, bounds.width > 40 else { return size }
        let cell = Self.cell(size)
        let across = (place?.width ?? bounds.width - 2 * Self.inset) / (CGFloat(watched.columns) * cell.width)
        let along = (bounds.height - (place?.bottom ?? 17) - (place?.top ?? 8)) / (CGFloat(watched.rows) * cell.height)
        return max(6, (size * min(1, across, along) * 4).rounded(.down) / 4)
    }

    /// One cell of the terminal font, rounded to whole pixels.
    static func cell(_ font: CGFloat, pixels: CGFloat = 2) -> CGSize {
        CGSize(width: (font * 0.60205 * pixels).rounded() / pixels, height: (font * 23 / 14).rounded())
    }

    public override func layout() {
        super.layout()
        if let watched {
            if abs(screen.font.pointSize - fontSize) > 0.01 { applyTheme() }
            let cell = screen.cellSize, wide = CGFloat(watched.columns) * cell.width, tall = CGFloat(watched.rows) * cell.height
            let frame = NSRect(x: max(0, (bounds.width - wide) / 2), y: place?.bottom ?? 17, width: wide + 2, height: tall + 1)
            if screen.frame != frame { screen.frame = frame }
            return
        }
        // The header above has its own space, so the top needs less.
        // Prose is read in lines of a sane length, on any screen.
        let room = bounds.width - 2 * Self.inset
        let most = isMaster ? CGFloat(Preferences.maxColumns) * cellWidth + 2 : room
        let frame = NSRect(
            x: place?.left ?? Self.inset, y: place?.bottom ?? 17, width: place.map { min($0.width + 2, bounds.width - $0.left) } ?? min(room, most),
            height: bounds.height - (place?.bottom ?? 17) - (place?.top ?? 8))
        guard frame.width > 20, frame.height > 20, screen.frame != frame else { return }
        screen.frame = frame
        showSaid()
    }

    private var cellWidth: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: screen.font]).width
    }

    /// Where each row is in the window, for the contrast check on frames.
    func rowRects() -> [(row: Int, rect: CGRect)] {
        guard let content = window?.contentView else { return [] }
        let terminal = screen.getTerminal()
        let height = screen.frame.height / CGFloat(max(terminal.rows, 1))
        let width = screen.frame.width / CGFloat(max(terminal.cols, 1))
        return (0..<terminal.rows).compactMap { row in
            // Letters and digits only: rules and padding are not text to read.
            guard let line = terminal.getLine(row: row) else { return nil }
            let columns = (0..<min(line.getTrimmedLength(), terminal.cols)).filter {
                line[$0].getCharacter().isLetter || line[$0].getCharacter().isNumber
            }
            guard columns.count > 3, let end = columns.last.map({ $0 + 1 }) else { return nil }
            let rect = CGRect(
                x: screen.frame.minX, y: screen.frame.maxY - CGFloat(row + 1) * height,
                width: CGFloat(end) * width, height: height)
            let inContent = convert(rect, to: content)
            return (row, CGRect(
                x: inContent.minX, y: content.isFlipped ? inContent.minY : content.bounds.height - inContent.maxY,
                width: rect.width, height: rect.height))
        }
    }

    private func gridSize() -> TerminalSize {
        let terminal = screen.getTerminal()
        let scale = window?.backingScaleFactor ?? 2
        let width = screen.frame.width / CGFloat(max(terminal.cols, 1)) * scale
        let height = screen.frame.height / CGFloat(max(terminal.rows, 1)) * scale
        return TerminalSize(
            cols: UInt16(clamping: max(terminal.cols, 2)), rows: UInt16(clamping: max(terminal.rows, 2)),
            cellWidth: UInt32(max(width, 1)), cellHeight: UInt32(max(height, 1)))
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    // MARK: Mouse

    // Every mouse event comes here first. The program gets it when it asked
    // for the mouse, otherwise it selects text. Option always selects.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private func cell(_ event: NSEvent) -> (column: UInt16, row: UInt16) {
        let point = screen.convert(event.locationInWindow, from: nil)
        let terminal = screen.getTerminal()
        let column = Int(point.x / screen.bounds.width * CGFloat(terminal.cols))
        let row = Int((screen.bounds.height - point.y) / screen.bounds.height * CGFloat(terminal.rows))
        return (
            UInt16(clamping: min(max(column, 0), terminal.cols - 1)),
            UInt16(clamping: min(max(row, 0), terminal.rows - 1))
        )
    }

    private func modifiers(_ event: NSEvent) -> UInt8 {
        var value: UInt8 = 0
        if event.modifierFlags.contains(.shift) { value |= 1 }
        if event.modifierFlags.contains(.control) { value |= 2 }
        if event.modifierFlags.contains(.option) { value |= 4 }
        return value
    }

    private func report(_ action: MouseAction, _ event: NSEvent) {
        guard mayInput() else { return }
        let (column, row) = cell(event)
        stream?.send(.mouse(action, column: column, row: row, modifiers: modifiers(event)))
    }

    private func reports(_ event: NSEvent) -> Bool {
        mayInput() && mouseCaptured && !event.modifierFlags.contains(.option)
            && !event.modifierFlags.contains(.command)
    }

    public override func mouseDown(with event: NSEvent) {
        // A click that only brings the window forward does nothing else.
        window?.makeFirstResponder(screen)
        onFocus?()
        if reports(event) {
            mouseButtonDown = true
            report(.down(.left), event)
        } else {
            screen.mouseDown(with: event)
            showSaid()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        mouseButtonDown ? report(.drag(.left), event) : screen.mouseDragged(with: event)
        showSaid()
    }

    public override func mouseUp(with event: NSEvent) {
        if mouseButtonDown {
            mouseButtonDown = false
            report(.up(.left), event)
        } else {
            screen.mouseUp(with: event)
        }
        if !mayInput() { onReleased?() }
    }

    public override func rightMouseDown(with event: NSEvent) {
        if reports(event) { report(.down(.right), event) } else { super.rightMouseDown(with: event) }
    }

    public override func rightMouseUp(with event: NSEvent) {
        if reports(event) { report(.up(.right), event) } else { super.rightMouseUp(with: event) }
    }

    public override func scrollWheel(with event: NSEvent) {
        let terminal = screen.getTerminal()
        let line = screen.bounds.height / CGFloat(max(terminal.rows, 1))
        scrollRest += event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY / max(line, 1) : event.scrollingDeltaY
        let lines = Int(scrollRest)
        guard lines != 0 else { return }
        scrollRest -= CGFloat(lines)
        guard mayInput() || scrolls() else { return }
        screen.selectNone()
        let (column, row) = cell(event)
        stream?.send(.scroll(
            up: lines > 0, lines: UInt16(clamping: abs(lines)), column: column, row: row,
            modifiers: modifiers(event)))
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyText), keyEquivalent: "").target = self
        if mayInput() { menu.addItem(withTitle: "Paste", action: #selector(pasteText), keyEquivalent: "").target = self }
        return menu
    }

    @objc func copyText() { screen.copy(self) }

    /// Whether there was something selected to copy.
    func copySelection() -> Bool {
        guard let text = screen.getSelection(), !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }
    @objc func pasteText() { screen.paste(self) }

    // MARK: Files dropped on it

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            paste(urls.map { Self.quoted($0.isFileURL ? $0.path : $0.absoluteString) }
                .joined(separator: " ") + " ")
            return true
        }
        if let text = board.string(forType: .string) {
            paste(text)
            return true
        }
        return false
    }

    static func quoted(_ path: String) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+@%,:="))
        if path.unicodeScalars.allSatisfy(plain.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: TerminalViewDelegate

    public nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            guard newCols > 1, newRows > 1 else { return }
            stream?.resize(gridSize())
        }
    }

    public nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            guard !screen.feeding else { return }
            type(Data(data))
        }
    }

    public nonisolated func scrolled(source: TerminalView, position: Double) {}
    public nonisolated func bell(source: TerminalView) {}
    public nonisolated func clipboardCopy(source: TerminalView, content: Data) {}
    public nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    public nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    public nonisolated func requestOpenLink(
        source: TerminalView, link: String, params: [String: String]
    ) {
        // What a program prints may name any scheme. Only pages and mail open.
        guard let url = URL(string: link), ["https", "http", "mailto"].contains(url.scheme?.lowercased())
        else { return }
        MainActor.assumeIsolated { openLink(url) }
    }
}

/// Keeps hosts alive across SwiftUI updates and resizes.
@MainActor
public final class TerminalPool {
    private var hosts: [String: TerminalHost] = [:]
    private(set) var location: RuntimeLocation
    let metal: Bool
    var masterID: String?
    /// The cells of the programs, where they are only watched.
    var sizes: [String: (columns: Int, rows: Int)] = [:] {
        didSet {
            guard location.isWatched else { return }
            for (id, host) in hosts { host.watched = sizes[id] }
        }
    }
    /// What a host shows without a server, for pictures.
    var fixtures: [String: String]?
    var configure: ((TerminalHost) -> Void)?

    public init(location: RuntimeLocation, metal: Bool = true) {
        self.location = location
        self.metal = metal
    }

    func host(_ paneID: String) -> TerminalHost {
        if let host = hosts[paneID] { return host }
        let host = TerminalHost(
            paneID: paneID, location: location, isMaster: paneID == masterID, metal: metal)
        host.watched = location.isWatched ? sizes[paneID] : nil
        hosts[paneID] = host
        configure?(host)
        if let fixtures {
            host.show(Data((fixtures[paneID] ?? "").replacingOccurrences(of: "\n", with: "\r\n").utf8))
        } else {
            host.connect()
        }
        return host
    }

    /// A view that goes is updated once more, and must not make its terminal again.
    private var wanted: Set<String>?
    func isWanted(_ id: String) -> Bool { wanted?.contains(id) ?? true || id == masterID }

    func keep(only wanted: Set<String>) {
        self.wanted = wanted
        for (id, host) in hosts where !wanted.contains(id) {
            host.disconnect()
            host.removeFromSuperview()
            hosts[id] = nil
        }
    }


    func restyle() { hosts.values.forEach { $0.applyTheme() } }

    func existing(_ paneID: String) -> TerminalHost? { hosts[paneID] }

    public func closeAll() { keep(only: []) }

    /// The runtime is in another place, so no terminal of the last one counts.
    func move(to location: RuntimeLocation) {
        closeAll()
        sizes = [:]
        self.location = location
    }
}

struct TerminalSurface: NSViewRepresentable {
    let pool: TerminalPool
    let paneID: String

    /// A fresh container per place, so a host can move without being remade.
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard pool.isWanted(paneID) else { return }
        let host = pool.host(paneID)
        guard host.superview !== view else { return }
        view.subviews.forEach { $0.removeFromSuperview() }
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
    }
}
