import AppKit
import OrchestratorCore
import Combine
import SwiftUI

/// What every host on the stage needs from the window.
@MainActor
final class StageSettings: ObservableObject {
    @Published var surfaces = SolidSurfaces()
    @Published var scale: CGFloat
    @Published var isSeen = true
    /// How everything stands in this window.
    @Published var layout: WindowLayout?
    let now: Date?

    init(scale: CGFloat, now: Date?) {
        self.scale = scale
        self.now = now
    }
}

/// A view on the stage, with the window's settings around it.
struct Staged<Content: View>: View {
    @ObservedObject var settings: StageSettings
    /// Whose probes these are, in test runs.
    var name = ""
    /// Nobody's: it is not shown.
    static var behind: String { "behind" }
    let content: Content

    var body: some View {
        content
            .onPreferenceChange(ProbeKey.self) { frames in
                if name != Self.behind { Probes.hosts[name] = frames }
            }
            .environment(\.surfaces, settings.surfaces)
            .environment(\.textScale, settings.scale)
            .environment(\.isSeen, settings.isSeen)
            .environment(\.layout, settings.layout)
            .ignoresSafeArea()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    /// It only holds others and draws nothing itself.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
}

/// One agent's card: a host that is laid out for the card's width, in a frame
/// that opens and closes around it. Its glass is drawn by the world.
private final class CardHost: NSView {
    /// Two, one shown. Words cross over by which of them is.
    private let hosts: [NSHostingView<Staged<AgentCard>>]
    private var shown = 0
    /// SwiftUI adds a view for a line of text that comes, and AppKit keeps something
    /// of each view that was ever added, in the view it was added to and in those
    /// around it. So a card that had many changes is made anew, as a whole.
    private var changes = 0
    static let most: Int = {
        // A test run may ask for another, to see where AppKit keeps what it keeps.
        if TestRun.isOn, let wanted = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_RENEW_AFTER"].flatMap(Int.init) { return wanted }
        return 120
    }()
    var isWorn: Bool { changes > Self.most && way >= 1 }
    /// How far the one shown has come.
    private var way = 1.0
    var host: NSHostingView<Staged<AgentCard>> { hosts[shown] }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    init(_ card: Staged<AgentCard>) {
        hosts = [NSHostingView(rootView: card), NSHostingView(rootView: card)]
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        layer?.masksToBounds = true
        layer?.cornerRadius = Theme.Radius.card
        hosts.forEach(put)
        goes()
        fade()
    }

    private func put(_ host: NSHostingView<Staged<AgentCard>>) {
        host.sizingOptions = []
        // What is safe changes with the place in the window, and it would lay its text out
        // again for each frame of motion.
        host.safeAreaRegions = []
        host.wantsLayer = true
        addSubview(host)
    }

    /// The one that goes says no more where its text stands.
    private func goes() { hosts[1 - shown].rootView.name = Staged<AgentCard>.behind }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The one that is going has no clicks and no voice.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return host.hitTest(convert(point, from: superview)) ?? self
    }
    override func accessibilityChildren() -> [Any]? { [host] }

    func set(_ card: Staged<AgentCard>, crosses: Bool) {
        changes += 1
        guard crosses else {
            host.rootView = card
            return
        }
        // One that is still on its way is at its end first.
        shown = 1 - shown
        host.rootView = card
        goes()
        way = 0
        fade()
    }

    /// One step of the crossing. True while it is on its way.
    func cross(_ seconds: Double) -> Bool {
        guard way < 1 else { return false }
        way = min(1, way + seconds / Theme.Motion.settle)
        fade()
        return true
    }

    static let behind = NSUserInterfaceItemIdentifier("behind")

    private func fade() {
        for (index, host) in hosts.enumerated() {
            let identifier: NSUserInterfaceItemIdentifier? = index == shown ? nil : Self.behind
            if host.identifier != identifier { host.identifier = identifier }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let there = way * way * (3 - 2 * way)
        host.alphaValue = there
        hosts[1 - shown].alphaValue = 1 - there
        CATransaction.commit()
    }

    func sized(as other: CardHost) {
        for host in hosts { host.setFrameSize(other.host.frame.size) }
    }

    /// The content keeps the size it was laid out for while the card moves, so a
    /// frame of motion lays nothing out.
    func show(_ place: RowMotion.Place, content: NSSize, in row: CGFloat) {
        // One that is scrolled away is not moved for nothing.
        let isAway = place.frame.maxX < -40 || place.frame.minX > row + 40
        if isHidden != isAway { isHidden = isAway }
        if frame != place.frame { frame = place.frame }
        if abs(alphaValue - place.opacity) > 0.002 { alphaValue = place.opacity }
        for host in hosts where host.frame.size != content { host.setFrameSize(content) }
    }
}

/// How far each layer of a card's state shows. They fade on their own.
private struct CardLook: Equatable {
    var ask = 0.0, failed = 0.0, done = 0.0, selected = 0.0

    /// One step toward `want`. True while it is on its way.
    mutating func step(to want: CardLook, _ seconds: Double) -> Bool {
        let share = 1 - exp(-Theme.Motion.state * seconds)
        var moves = false
        for key in [\CardLook.ask, \.failed, \.done, \.selected] {
            let far = want[keyPath: key] - self[keyPath: key]
            self[keyPath: key] = abs(far) < 0.004 ? want[keyPath: key] : self[keyPath: key] + far * share
            moves = moves || self[keyPath: key] != want[keyPath: key]
        }
        return moves
    }
}

/// Everything in the window, placed from one model. Cards, the orchestrator and
/// the ends of the strands are set from the same numbers on the same step.
final class StageView: NSView {
    private let model: AppModel
    private let store: SessionStore
    let settings: StageSettings
    private var motion = RowMotion()
    /// The height of the open row.
    private var full: CGFloat = 0
    private var cards: [String: CardHost] = [:]
    private var rows: [AgentRow] = []
    /// Made anew after many cards were, see `renewRow`.
    private var rowView = StageView.newRow()
    /// Cards made anew into this row so far.
    private var renewedIn = 0
    /// How often the row itself was made anew, for tests.
    private(set) var rowRenewals = 0
    static let rowMost: Int = {
        if TestRun.isOn, let wanted = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_ROW_RENEW_AFTER"].flatMap(Int.init) { return wanted }
        return 300
    }()
    private let pane = FlippedView()
    private let world = WorldView()
    private var looks: [String: CardLook] = [:]
    private let paneHost: NSHostingView<Staged<OrchestratorPane>>
    private let barHost: NSHostingView<Staged<MessageBar>>
    private let strands: StrandView
    private let stripHost: NSHostingView<Staged<StripView>>
    private let leftCount: NSHostingView<Staged<EdgeCount>>
    private let rightCount: NSHostingView<Staged<EdgeCount>>
    /// What stands over the field comes and goes softly. The field itself is
    /// as tall as its text at once.
    private var above = Spring(0, pull: Theme.Motion.bar)
    private var barHeight: CGFloat { fieldHeight + CGFloat(above.value) }
    private var bag: Set<AnyCancellable> = []

    override var isFlipped: Bool { true }

    init(model: AppModel, settings: StageSettings) {
        self.model = model
        self.settings = settings
        store = model.store
        paneHost = NSHostingView(
            rootView: Staged(settings: settings, name: "pane", content: OrchestratorPane(model: model, store: model.store, now: settings.now)))
        barHost = NSHostingView(
            rootView: Staged(settings: settings, name: "bar", content: MessageBar(model: model, store: model.store)))
        strands = StrandView(field: model.strands)
        stripHost = NSHostingView(rootView: Staged(settings: settings, content: StripView()))
        leftCount = NSHostingView(rootView: Staged(settings: settings, content: EdgeCount()))
        rightCount = NSHostingView(rootView: Staged(settings: settings, content: EdgeCount()))
        super.init(frame: .zero)
        isShown = { [weak self] in self?.window?.occlusionState.contains(.visible) ?? false }
        wantsLayer = true
        pane.wantsLayer = true
        paneMask.backgroundColor = Theme.maskNS.cgColor
        paneMask.cornerRadius = Theme.Radius.panel
        pane.layer?.mask = paneMask
        
        for host in [paneHost, barHost] as [NSView] { host.autoresizingMask = [] }
        paneHost.wantsLayer = true
        paneHost.sizingOptions = []
        paneHost.safeAreaRegions = []
        barHost.safeAreaRegions = []
        barHost.sizingOptions = []
        pane.addSubview(paneHost)
        for view in [world, rowView, stripHost, pane, barHost, strands, leftCount, rightCount] as [NSView] { addSubview(view) }
        setAccessibilityChildrenInNavigationOrder([rowView, stripHost, pane, barHost])
        // The time in a card's hint and in what VoiceOver says goes on by itself.
        let minute = Timer(timeInterval: 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.minutePassed() }
        }
        minute.tolerance = 10
        RunLoop.main.add(minute, forMode: .common)
        model.strands.moveStage = { [weak self] in self?.move($0) ?? false }
        model.onBarHeight = { [weak self] in self?.setBarHeight($0, field: $1) }
        model.onSendChange = { [weak self] in self?.place() }
        store.$rows.sink { [weak self] in self?.show($0) }.store(in: &bag)
        settings.$scale.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.measure() }
        }.store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: What is shown

    private var stage: Stage {
        Stage(size: bounds.size, room: motion.room, rowHeight: CGFloat(motion.height.value), barHeight: barHeight)
    }
    private var layoutNow: WindowLayout? { settings.layout }
    private var form: WindowLayout.Row { layoutNow?.row ?? .cards }
    private var inner: CGFloat { max(bounds.width - 2 * (layoutNow?.edge ?? 19), 1) }
    /// Nothing moves where no one sees it, it is at its end at once.
    var isShown: () -> Bool = { false }
    private var canMove: Bool { isShown() && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func show(_ found: [AgentRow]) {
        let before = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
        rows = found.sorted { $0.number < $1.number }
        for row in rows where before[row.id] != row || cards[row.id] == nil { show(row) }
        heights = heights.filter { key, _ in rows.contains { $0.id == key } }
        rowView.setAccessibilityChildrenInNavigationOrder(rows.compactMap { cards[$0.id] })
        measure()
    }

    /// The height texts are laid out for. A row that grows gets each line when it
    /// has room for it, one that gets lower loses them at once, so no line is ever
    /// drawn under a card's border (B66).
    private var textHeight: CGFloat = 0

    /// The height the cards are laid out for now, natural before the row has one.
    private var laidHeight: CGFloat? { textHeight > 0 ? textHeight : full > 0 ? full : nil }

    private func layHeight() {
        guard full > 0 else { return }
        let drawn = CGFloat(motion.height.value)
        // By 7 pt, so a card is made anew a few times on its way, not on every frame.
        let step = 7 * max(settings.scale, 1)
        let wanted = canMove && drawn < full - 0.5 ? max((drawn / step).rounded(.down) * step, step) : full
        guard wanted != textHeight else { return }
        textHeight = wanted
        rows.forEach(show)
        for id in motion.items.map(\.id) where !rows.contains(where: { $0.id == id }) {
            if let row = cards[id]?.host.rootView.content.row { show(row) }
        }
    }

    /// The width texts are laid out for. A card that gets wider gets its text
    /// for that when it is, and one that gets narrower at once, so no letter is
    /// ever outside its card.
    private var textWidth: CGFloat = 0

    private func layText() {
        // Those that still leave take their room too.
        let there = Set(motion.items.map(\.id)).union(rows.map(\.id)).count
        let room = Stage.cardWidth(count: there, inner: inner, least: cardWidth)
        let isThere = motion.isAtRest && abs(CGFloat(motion.width.value) - cardWidth) < 0.5
        let isMoving = canMove && textWidth > 0 && !isThere
        // On the way a card may get narrower than both, while others push in.
        let wanted = isMoving ? min(cardWidth, room, textWidth, motion.narrowestAhead(inner: inner)) : cardWidth
        guard wanted != textWidth else { return }
        textWidth = wanted
        rows.forEach(show)
        // Those that leave get narrower with the rest (B64).
        for id in motion.items.map(\.id) where !rows.contains(where: { $0.id == id }) {
            if let row = cards[id]?.host.rootView.content.row { show(row) }
        }
    }

    /// A card that had many changes, as new, in its place. Not under the pointer.
    private func renew(_ id: String) {
        guard let old = cards[id], old.isWorn, model.hovered != id else { return }
        let fresh = CardHost(old.host.rootView)
        fresh.frame = old.frame
        fresh.alphaValue = old.alphaValue
        fresh.isHidden = old.isHidden
        fresh.toolTip = old.toolTip
        fresh.sized(as: old)
        cards[id] = fresh
        rowView.replaceSubview(old, with: fresh)
        fresh.layoutSubtreeIfNeeded()
        rowView.setAccessibilityChildrenInNavigationOrder(rows.compactMap { cards[$0.id] })
        renewedIn += 1
        if renewedIn >= Self.rowMost, mayRenewRow { renewRow() }
    }

    private static func newRow() -> FlippedView {
        let row = FlippedView()
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.group)
        row.setAccessibilityLabel("Agents")
        return row
    }

    /// AppKit keeps something in a view of each view that was put into it, also after
    /// that one is gone. A card made anew leaves that in the row, so after many the row
    /// is made anew too, with the same cards in the same order and place.
    func renewRow() {
        let fresh = Self.newRow()
        fresh.frame = rowView.frame
        fresh.isHidden = rowView.isHidden
        for card in rowView.subviews { fresh.addSubview(card) }
        replaceSubview(rowView, with: fresh)
        rowView = fresh
        renewedIn = 0
        rowRenewals += 1
        rowView.setAccessibilityChildrenInNavigationOrder(rows.compactMap { cards[$0.id] })
        setAccessibilityChildrenInNavigationOrder([rowView, stripHost, pane, barHost])
    }

    /// Only where nobody can see or feel it: nothing moves, no button is down, no
    /// scroll goes on, and neither the keys nor VoiceOver are on something in the row.
    /// Else at the next card that is made anew.
    var mayRenewRow: Bool { rowWaitsFor == nil }

    /// What the row waits for before it may be made anew, nil when for nothing.
    var rowWaitsFor: String? {
        if !motion.isAtRest { return "motion" }
        if NSEvent.pressedMouseButtons != 0 { return "a button" }
        if Date().timeIntervalSince(lastScroll) <= 1 { return "a scroll" }
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: rowView) { return "the keys" }
        if let focused = NSApp.accessibilityFocusedUIElement as? NSView, focused.isDescendant(of: rowView) { return "VoiceOver" }
        return nil
    }

    private var lastScroll = Date.distantPast

    /// The cards as they stand in the row, for tests.
    var rowCards: [NSView] { rowView.subviews }

    /// Nothing is made anew where no one sees it.
    func minutePassed() {
        guard isShown() else { return }
        rows.forEach(show)
    }

    /// How often a card was made anew, for tests.
    private(set) var shows = 0

    private func show(_ row: AgentRow) {
        shows += 1
        let card = AgentCard(model: model, row: row, now: settings.now, width: textWidth > 0 ? textWidth : cardWidth, scale: settings.scale,
            height: laidHeight, form: form)
        let staged = Staged(settings: settings, name: row.id, content: card)
        if let host = cards[row.id] {
            host.set(staged, crosses: canMove && host.host.rootView.content.row != row)
            renew(row.id)
        } else {
            let host = CardHost(staged)
            cards[row.id] = host
            rowView.addSubview(host)
        }
        // In AppKit too, where a name on the card may have lost its middle.
        let hint = card.hint, spoken = card.spoken
        if let host = cards[row.id]?.host {
            if host.toolTip != hint { host.toolTip = hint }
            if host.accessibilityLabel() != spoken { host.setAccessibilityLabel(spoken) }
        }
    }

    private func wantedLook(_ row: AgentRow) -> CardLook {
        CardLook(
            ask: row.state == .needsYou ? 1 : 0, failed: row.state == .failed ? 1 : 0, done: row.state == .done ? 1 : 0,
            selected: model.open.contains(row.id) ? 1 : 0)
    }

    private var cardWidth: CGFloat { layoutNow.map { $0.cardWidth > 0 ? $0.cardWidth : Stage.widest } ?? Stage.widest }

    private var waiting: [AgentRow] { rows.filter { $0.state == .needsYou } }

    /// Of each row's texts, so one that changes does not measure all.
    private var heights: [String: (row: AgentRow, of: [String: CGFloat])] = [:]

    /// How tall and wide the texts of a form are, in cards of a width.
    private func need(_ form: WindowLayout.Row, _ width: CGFloat) -> CGSize {
        let scale = settings.scale
        switch form {
        case .cards, .small:
            let least = AgentCard.leastWidth(rows, scale: scale, notes: form == .cards)
            guard width < 9000 else { return CGSize(width: least, height: 0) }
            let tall = rows.map { row -> CGFloat in
                let key = "\(width) \(scale) \(form == .cards)"
                if let known = heights[row.id], known.row == row, let height = known.of[key] { return height }
                let height = AgentCardText.natural(row, width: width, scale: scale, notes: form == .cards)
                var known = heights[row.id].flatMap { $0.row == row && $0.of.count < 24 ? $0 : nil } ?? (row: row, of: [:])
                known.of[key] = height
                heights[row.id] = known
                return height
            }.max() ?? 0
            let most = Stage.tallest * max(scale, 1)
            return CGSize(
                width: least, height: form == .cards ? max(min(tall.rounded(), most), Stage.lowest * max(scale, 1)) : min(tall.rounded(), most))
        case .chips:
            let font = TextStyle.title.nsFont(scale)
            let wide = rows.map { ($0.shownName as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            return CGSize(width: min(wide + 34, 260 * max(scale, 1)).rounded(.up), height: max(WindowLayout.targets, (18 * scale + 12).rounded()))
        case .strip, .none: return .zero
        }
    }

    /// How everything stands, from the window, the agents and the message.
    private func measure() {
        guard bounds.width > 1 else { return }
        let found = WindowLayout(
            size: bounds.size, agents: rows.count, asks: waiting.count, scale: settings.scale,
            font: Preferences.fontSize, bar: fieldHeight + CGFloat(above.target), after: layoutNow,
            columns: Preferences.maxColumns, pixels: window?.backingScaleFactor ?? 2, need: need)
        let before = layoutNow
        if found != before { settings.layout = found }
        layText()
        let wasFull = full
        if !rows.isEmpty { full = found.rowFrame.height }
        if full != wasFull || before?.row != found.row { rows.forEach(show) }
        // Who asks stands first where not all are in sight.
        let order = found.asksAreFirst
            ? waiting + rows.filter { $0.state != .needsYou } : rows
        let isSeen = found.row != .strip && found.row != .none
        motion.follow(
            order.map(\.id), inner: inner, height: full, least: found.scrolls ? found.cardWidth : Stage.narrowest, animated: canMove,
            width: isSeen ? found.cardWidth : nil,
            room: Stage.Room(edge: found.edge, chrome: found.chrome, over: found.over, under: found.under, gap: found.gap), isSeen: isSeen)
        // Now that the row knows where it goes, for the narrowest on the way.
        layText()
        for row in rows where looks[row.id] == nil || !canMove { looks[row.id] = wantedLook(row) }
        if !canMove { barLook = wantedBar }
        showStrip(found)
        placeProgram(found)
        keepPane()
        if canMove { model.strands.wake() } else { motion.settle() }
        place()
    }

    /// A window that is made smaller at once is too small for what stood in it. The
    /// orchestrator has its least on the way too, and what stands around it goes as
    /// far as that takes.
    private var keptFor = CGSize.zero
    private var isResizing = false

    private func keepPane() {
        guard let layout = layoutNow, canMove, bounds.width > 1 else { return }
        // Only for that. What comes and goes in a window pushes softly, as it always did.
        if bounds.size != keptFor {
            isResizing = keptFor != .zero
            keptFor = bounds.size
        }
        guard isResizing else { return }
        if motion.isAtRest, above.isAtRest { isResizing = false }
        guard stage.orchestrator.height < layout.leastPane - 0.5 else { return }
        let (motionWas, aboveWas) = (motion, above)
        func height(after part: Double) -> CGFloat {
            motion = motionWas
            above = aboveWas
            motion.skip(part)
            above.value += (above.target - above.value) * part
            above.speed *= 1 - part
            return stage.orchestrator.height
        }
        // Where it has less at rest, that is its least, and it eases into it.
        let least = min(layout.leastPane, height(after: 1))
        guard height(after: 0) < least - 0.5 else { return }
        var (low, high) = (0.0, 1.0)
        for _ in 0..<10 {
            let middle = (low + high) / 2
            if height(after: middle) < least { low = middle } else { high = middle }
        }
        _ = height(after: high)
    }

    /// One line in place of the row, where there is no room for more.
    private func showStrip(_ layout: WindowLayout) {
        let asks = waiting.first
        let strip = StripView(
            name: asks?.shownName, others: rows.count - (asks == nil ? 0 : 1), working: rows.count { $0.state == .working }
        ) { [weak self] in
            guard let self else { return }
            if let asks { self.model.askAbout(asks.id) } else { self.model.paletteShown = true }
        }
        if stripHost.rootView.content != strip { stripHost.rootView = Staged(settings: settings, content: strip) }
        let names = rows.map { "\($0.shownName), \($0.state.word)" }.joined(separator: "\n")
        if stripHost.toolTip != names {
            stripHost.toolTip = names
            stripHost.setAccessibilityLabel(names)
        }
        let shows = layout.row == .strip && !rows.isEmpty
        stripHost.isHidden = !shows
        rowView.isHidden = layout.row == .strip || layout.row == .none
    }

    /// Where the program's text stands in its pane, and how large it is.
    private func placeProgram(_ layout: WindowLayout) {
        guard let id = store.master?.paneID, let host = model.pool.existing(id) else { return }
        host.place = TerminalHost.Place(
            left: layout.text.minX - layout.pane.minX, width: layout.text.width, top: layout.padding * 27 / 44,
            bottom: layout.padding * 17 / 44, font: layout.fontSize)
    }

    /// The text the field had when its height was last told.
    private var draftOfField = ""

    private func setBarHeight(_ height: CGFloat, field: CGFloat) {
        guard abs(height - field - CGFloat(above.target)) > 0.2 || abs(field - fieldHeight) > 0.2 else { return }
        let typed = model.draft != draftOfField
        draftOfField = model.draft
        let shown = fieldHeight + CGFloat(above.value)
        let fieldMoved = abs(field - fieldHeight) > 0.2
        fieldHeight = field
        above.target = Double(max(height - field, 0))
        if !canMove || bounds.width <= 1 {
            above.value = above.target
            above.speed = 0
        } else if fieldMoved, !typed {
            // The field got another height without a word typed: the room for the
            // bar changed. The bar keeps its height and eases into the new one, what
            // stands over the field makes up the difference (B59).
            above.value = Double(shown - field)
        } else {
            // A word typed or pasted gives the field its height at once, so what is
            // over it has no more than that leaves, at once too. It is drawn for that
            // room already.
            let room = Double(max((layoutNow?.barMost ?? .infinity) - field, 0))
            if above.value > room {
                above.value = room
                above.speed = min(above.speed, 0)
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        measure()
    }

    // MARK: Motion

    private func move(_ step: Double) -> Bool {
        var fades = false
        for (id, host) in cards where host.cross(step) {
            fades = true
            renew(id)
        }
        for row in rows { fades = looks[row.id, default: CardLook()].step(to: wantedLook(row), step) || fades }
        fades = barLook.step(to: wantedBar, step) || fades
        // The world lives only while something else is drawn anyway.
        drifted += step
        if drifted > 0.1 {
            world.drift += drifted * Theme.Motion.drift
            drifted = 0
            world.draw()
        }
        let barMoves = !above.isAtRest
        above.step(step, close: 0.1)
        guard !motion.isAtRest || fades || barMoves || shownPanes.isEmpty else { return false }
        let wasMoving = !motion.isAtRest
        let moves = motion.advance(step) || fades || barMoves
        keepPane()
        // Now there is room for what the cards grew for.
        if wasMoving, motion.isAtRest, textWidth != cardWidth {
            measure()
            return true
        }
        place()
        return moves
    }

    private func place() {
        let there = Set(motion.items.map(\.id))
        for (id, host) in cards where !there.contains(id) {
            host.removeFromSuperview()
            cards[id] = nil
            looks[id] = nil
        }
        layHeight()
        let stage = stage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let row = stage.row, room = stage.orchestrator
        rowView.frame = row
        stripHost.frame = row
        var ends: [String: CGRect] = [:]
        for place in motion.places(inner: stage.inner, full: full) {
            let end = place.frame.offsetBy(dx: row.minX, dy: row.minY)
            ends[place.id] = end
            var seen = place
            seen.opacity *= shown(end, in: row)
            cards[place.id]?.show(seen, content: NSSize(width: textWidth, height: max(laidHeight ?? full, 1)), in: row.width)
        }
        placeCounts(row, ends)
        placePane(room)
        if barHost.frame != stage.bar { barHost.frame = stage.bar }
        // A line that comes is seen as far as there is room for it.
        barHost.layer?.masksToBounds = !above.isAtRest
        if strands.frame != bounds { strands.frame = bounds }
        if world.frame != bounds { world.frame = bounds }
        showWorld(room, row, ends)
        CATransaction.commit()
        model.strands.place(
            StrandSpace(orchestrator: room, row: row, over: stage.room.over, clear: clear(row), field: shownField),
            cards: rowView.isHidden ? [:] : ends,
            shown: ends.mapValues { shown($0, in: row) })
    }

    /// The bar's own light: the cursor in it, and something that waits.
    private var drifted = 0.0
    private var barLook = CardLook(selected: 1)
    private var wantedBar: CardLook { CardLook(ask: store.waiting.isEmpty ? 0 : 1, selected: 1) }

    /// Every pane of glass, where its content stands.
    private func showWorld(_ room: CGRect, _ row: CGRect, _ ends: [String: CGRect]) {
        let dark = world.isDark, solid = settings.surfaces.isSolid
        var panes: [PanePart] = []
        for place in motion.places(inner: stage.inner, full: full) where !rowView.isHidden && !place.id.hasPrefix(RowMotion.trace) {
            guard let frame = ends[place.id] else { continue }
            let look = looks[place.id] ?? CardLook()
            panes.append(PanePart(
                frame: frame, radius: form == .chips ? Theme.Radius.chip : Theme.Radius.card,
                look: Theme.Glass.card(
                    dark: dark, solid: solid, ask: look.ask, failed: look.failed, done: look.done,
                    selected: look.selected),
                opacity: place.opacity * shown(frame, in: row)))
        }
        if !stripHost.isHidden {
            panes.append(PanePart(
                frame: row, radius: Theme.Radius.chip,
                look: Theme.Glass.card(
                    dark: dark, solid: solid, ask: rows.contains { $0.state == .needsYou } ? 1 : 0, failed: 0, done: 0, selected: 0)))
        }
        panes.append(PanePart(frame: room, look: Theme.Glass.pane(dark: dark, solid: solid)))
        let field = shownField
        panes.append(PanePart(
            frame: field, look: Theme.Glass.bar(dark: dark, solid: solid, focus: barLook.selected, waits: barLook.ask)))
        var send = Theme.Glass.send(dark: dark, enabled: model.canSend)
        let tight = layoutNow?.isTight ?? false, found = MessageBar.send(settings.scale, tight: tight), off: CGFloat = tight ? 7.5 : 11
        send.frame = CGRect(x: field.maxX - off - sendWidth, y: field.maxY - found.foot - found.height, width: sendWidth, height: found.height)
        panes.append(send)
        shownPanes = panes
        world.show(panes, flat: solid)
    }

    /// Which sides of the row have more than it shows, and the room a count needs.
    private var overflow: (left: CGFloat, right: CGFloat) {
        let room = motion.scrollRoom(inner: stage.inner)
        guard room > 0 else { return (0, 0) }
        let at = min(max(motion.scroll, 0), room)
        return (at > 0.5 ? 56 : 0, at < room - 0.5 ? 56 : 0)
    }

    private func clear(_ row: CGRect) -> CGRect? {
        let over = overflow
        guard over != (0, 0) else { return nil }
        return CGRect(x: row.minX + over.left, y: row.minY, width: max(row.width - over.left - over.right, 1), height: row.height)
    }

    /// A card goes out softly, with its text and its glass, before it is cut.
    private func shown(_ card: CGRect, in row: CGRect) -> Double {
        guard let clear = clear(row) else { return 1 }
        let over = max(clear.minX - card.minX, card.maxX - clear.maxX, 0)
        return Double(max(0, 1 - over / 20))
    }

    private var sendWidth: CGFloat { MessageBar.sendWidth(settings.scale) }
    private var shownField: CGRect {
        let bar = stage.bar
        return CGRect(x: bar.minX, y: bar.maxY - fieldHeight, width: bar.width, height: fieldHeight)
    }
    private var fieldHeight = MessageBar.least
    private(set) var shownPanes: [PanePart] = []

    /// How many are out of sight on each side, and whether one of them waits. A
    /// click shows the nearest that waits, or the next ones.
    private func placeCounts(_ row: CGRect, _ ends: [String: CGRect]) {
        for (host, isLeft) in [(leftCount, true), (rightCount, false)] {
            let hidden = rowView.isHidden ? [] : rows.filter { item in
                guard let card = ends[item.id], shown(card, in: row) <= 0.5 else { return false }
                return (card.midX < row.midX) == isLeft
            }
            let count = EdgeCount(
                count: hidden.count, waits: hidden.contains { $0.state == .needsYou }, isLeft: isLeft
            ) { [weak self] in self?.reveal(hidden, isLeft: isLeft) }
            if host.rootView.content != count { host.rootView = Staged(settings: settings, content: count) }
            host.isHidden = hidden.isEmpty
            let place = CGRect(x: isLeft ? row.minX : row.maxX - 64, y: row.midY - 18, width: 64, height: 36)
            if host.frame != place { host.frame = place }
        }
    }

    private func reveal(_ hidden: [AgentRow], isLeft: Bool) {
        let wanted = hidden.first { $0.state == .needsYou } ?? (isLeft ? hidden.last : hidden.first)
        guard let wanted, let index = rows.firstIndex(where: { $0.id == wanted.id }) else { return }
        let before = rows[..<index].reduce(CGFloat(0)) { sum, _ in sum + cardWidth + Stage.cardGap(rows.count) }
        let middle = before + cardWidth / 2 - stage.inner / 2
        motion.scroll = min(max(middle, 0), motion.scrollRoom(inner: stage.inner))
        place()
        model.strands.wake()
    }

    /// The program in the pane gets its size once, when the row stands.
    private func placePane(_ room: CGRect) {
        let isFirst = pane.frame.isEmpty
        let isNewWidth = abs(paneRoom.width - room.width) > 0.5
        let isStill = motion.isAtRest && above.isAtRest
        paneRoom = room
        // While it moves no view gets another frame, AppKit would draw all that is
        // in it again. What shows of it and where it is are its layer's.
        let isSet = isStill || isFirst || isNewWidth
        let rest = isStill ? room : layoutNow?.pane ?? room
        if isSet {
            let tall = isStill ? room : room.union(rest)
            if pane.frame != tall { pane.frame = tall }
            if paneHost.frame.size != rest.size { paneHost.setFrameSize(rest.size) }
        }
        paneMask.frame = room.offsetBy(dx: -pane.frame.minX, dy: -pane.frame.minY)
        // It only goes up as far as its last line needs, so a screen with little
        // on it stays in sight.
        let over = paneHost.frame.height - room.height
        let used = model.hasSheet ? 0 : store.master.flatMap { model.pool.existing($0.paneID)?.usedHeight } ?? paneHost.frame.height
        let up = over > 0 ? min(over, max(0, used - room.height)) : over
        let wanted = NSPoint(x: room.minX - pane.frame.minX, y: room.minY - pane.frame.minY - up)
        if isSet, paneHost.frame.origin != wanted { paneHost.setFrameOrigin(wanted) }
        paneShift = wanted.y - paneHost.frame.minY
        paneHost.layer?.setAffineTransform(CGAffineTransform(translationX: 0, y: paneShift))
    }

    private var paneShift: CGFloat = 0

    /// What shows of the pane, and where that is.
    private let paneMask = CALayer()
    private var paneRoom = CGRect.zero

    // MARK: Scrolling a row that is too wide

    override func scrollWheel(with event: NSEvent) {
        let room = motion.scrollRoom(inner: stage.inner)
        let at = convert(event.locationInWindow, from: nil)
        guard room > 0, rowView.frame.contains(at) else { return super.scrollWheel(with: event) }
        lastScroll = Date()
        let moved = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        motion.scroll = min(max(motion.scroll - moved, 0), room)
        place()
        model.strands.wake()
    }

    // MARK: For tests

    /// Where everything stands, in this view.
    var frames: (row: CGRect, pane: CGRect, program: CGRect, bar: CGRect, cards: [String: CGRect]) {
        let placed = cards.mapValues { rowView.convert($0.frame, to: self) }
        return (rowView.frame, paneRoom, pane.convert(paneHost.frame, to: self).offsetBy(dx: 0, dy: paneShift), barHost.frame, placed)
    }

    /// Where the program and what shows of its pane are by their layers, which is
    /// what one sees.
    var layers: (program: CGRect, shown: CGRect) {
        guard let host = paneHost.layer, let around = layer else { return (.zero, .zero) }
        return (host.convert(host.bounds, to: around), paneMask.convert(paneMask.bounds, to: around))
    }

    func step(_ seconds: Double) -> Bool { move(seconds) }
    var textIsLaidOutFor: CGFloat { textWidth }
    /// For a run with a window: what can be clicked, and how far the row is scrolled.
    var cardViews: [String: NSView] { cards.mapValues { $0 as NSView } }
    var countViews: (left: NSView, right: NSView) { (leftCount, rightCount) }
    var hostViews: [String: NSView] { ["pane": paneHost, "bar": barHost] }
    var rowScroll: CGFloat { motion.scroll }
    var drift: Double { world.drift }
    var counts: (left: Int, right: Int) { (leftCount.rootView.content.count, rightCount.rootView.content.count) }
}

/// How many agents are out of sight at an edge of the row.
struct EdgeCount: View, Equatable {
    var count = 0
    var waits = false
    var isLeft = true
    var act: () -> Void = {}

    static func == (a: EdgeCount, b: EdgeCount) -> Bool {
        a.count == b.count && a.waits == b.waits && a.isLeft == b.isLeft
    }

    var body: some View {
        Button(action: act) {
            Fit("\(count)", .title, color: waits ? Theme.color(.needsYou) : Theme.muted, whole: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLeft ? .leading : .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) more agents \(isLeft ? "before" : "after")" + (waits ? ", one needs you" : ""))
    }
}

/// The whole row in one line: who asks, and how many there are.
struct StripView: View, Equatable {
    var name: String?
    var others = 0
    var working = 0
    var act: () -> Void = {}

    static func == (a: StripView, b: StripView) -> Bool { a.name == b.name && a.others == b.others && a.working == b.working }

    @Environment(\.textScale) private var scale

    private var rest: String {
        if name != nil { return others == 0 ? "" : "\(others) more" }
        return working == 0 ? (others == 1 ? "1 agent" : "\(others) agents") : "\(working) of \(others) working"
    }

    var body: some View {
        Button(action: act) {
            GeometryReader { proxy in
                HStack(spacing: Theme.unit) {
                    if let name {
                        Circle().fill(Theme.color(.needsYou)).frame(width: 7, height: 7)
                        Lines(
                            text: "\(name) needs you", style: .small, color: Theme.color(.needsYou),
                            room: max(proxy.size.width - 120 * scale, 60), most: 1)
                    }
                    Spacer(minLength: 0)
                    Fit(rest, .small, color: name == nil ? Theme.color(.working) : Theme.muted, whole: true)
                }
                .padding(.horizontal, 11)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name.map { "\($0) needs you. \(rest)" } ?? rest)
    }
}

struct StageHolder: NSViewRepresentable {
    let model: AppModel
    let settings: StageSettings

    func makeNSView(context: Context) -> StageView { StageView(model: model, settings: settings) }
    func updateNSView(_ view: StageView, context: Context) {}
}
