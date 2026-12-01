import AppKit
import BuildCore
import Combine
import SwiftUI

/// What every host on the stage needs from the window.
@MainActor
final class StageSettings: ObservableObject {
    @Published var surfaces = SolidSurfaces()
    @Published var scale: CGFloat
    @Published var isSeen = true
    /// The room over the message field, for what waits and what is queued.
    @Published var above: CGFloat = 200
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
    let content: Content

    var body: some View {
        content
            .onPreferenceChange(ProbeKey.self) { frames in Probes.hosts[name] = frames }
            .environment(\.surfaces, settings.surfaces)
            .environment(\.textScale, settings.scale)
            .environment(\.isSeen, settings.isSeen)
            .environment(\.roomAbove, settings.above)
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
    let host: NSHostingView<Staged<AgentCard>>
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    init(_ card: Staged<AgentCard>) {
        host = NSHostingView(rootView: card)
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        layer?.masksToBounds = true
        layer?.cornerRadius = Theme.Radius.card
        host.sizingOptions = []
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The content keeps the size it was laid out for while the card moves, so a
    /// frame of motion lays nothing out.
    func show(_ place: RowMotion.Place, content: NSSize, in row: CGFloat) {
        // One that is scrolled away is not moved for nothing.
        let isAway = place.frame.maxX < -40 || place.frame.minX > row + 40
        guard !isAway || host.frame.size != content else { return }
        if frame != place.frame { frame = place.frame }
        if abs(alphaValue - place.opacity) > 0.002 { alphaValue = place.opacity }
        if host.frame.size != content { host.setFrameSize(content) }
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
    private let rowView = FlippedView()
    private let pane = FlippedView()
    private let world = WorldView()
    private var looks: [String: CardLook] = [:]
    private let paneHost: NSHostingView<Staged<OrchestratorPane>>
    private let barHost: NSHostingView<Staged<MessageBar>>
    private let strands: StrandView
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
        barHost.sizingOptions = []
        pane.addSubview(paneHost)
        for view in [world, rowView, pane, barHost, strands, leftCount, rightCount] as [NSView] { addSubview(view) }
        rowView.setAccessibilityElement(true)
        rowView.setAccessibilityRole(.group)
        rowView.setAccessibilityLabel("Agents")
        setAccessibilityChildrenInNavigationOrder([rowView, pane, barHost])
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

    private var stage: Stage { Stage(size: bounds.size, rowHeight: CGFloat(motion.height.value), barHeight: barHeight) }
    /// Nothing moves where no one sees it, it is at its end at once.
    var isShown: () -> Bool = { false }
    private var canMove: Bool { isShown() && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func show(_ found: [AgentRow]) {
        // Their own order, so no card moves when its state does.
        rows = found.sorted { $0.number < $1.number }
        rows.forEach(show)
        rowView.setAccessibilityChildrenInNavigationOrder(rows.compactMap { cards[$0.id] })
        measure()
    }

    /// The width texts are laid out for. A card that gets wider gets its text
    /// for that when it is, and one that gets narrower at once, so no letter is
    /// ever outside its card.
    private var textWidth: CGFloat = 0

    private func layText() {
        // Those that still leave take their room too.
        let there = Set(motion.items.map(\.id)).union(rows.map(\.id)).count
        let room = Stage.cardWidth(count: there, inner: stage.inner, least: least)
        let isThere = motion.isAtRest && abs(CGFloat(motion.width.value) - cardWidth) < 0.5
        let isMoving = canMove && textWidth > 0 && !isThere
        let wanted = isMoving ? min(cardWidth, room, textWidth) : cardWidth
        guard wanted != textWidth else { return }
        textWidth = wanted
        rows.forEach(show)
    }

    private func show(_ row: AgentRow) {
        let card = AgentCard(model: model, row: row, now: settings.now, width: textWidth > 0 ? textWidth : cardWidth, scale: settings.scale,
            height: full > 0 ? full : nil)
        let staged = Staged(settings: settings, name: row.id, content: card)
        if let host = cards[row.id] {
            host.host.rootView = staged
        } else {
            let host = CardHost(staged)
            cards[row.id] = host
            rowView.addSubview(host)
        }
    }

    private func wantedLook(_ row: AgentRow) -> CardLook {
        CardLook(
            ask: row.state == .needsYou ? 1 : 0, failed: row.state == .failed ? 1 : 0, done: row.state == .done ? 1 : 0,
            selected: model.open.contains(row.id) ? 1 : 0)
    }

    /// The width at which no name and no state breaks inside a word.
    private var least: CGFloat { AgentCard.leastWidth(rows, scale: settings.scale, inner: stage.inner) }

    private var cardWidth: CGFloat { Stage.cardWidth(count: rows.count, inner: stage.inner, least: least) }

    /// How tall the row has to be for its tallest card, and where it goes.
    private func measure() {
        guard bounds.width > 1 else { return }
        let room = Stage.roomAbove(bounds.size, field: fieldHeight, hasAgents: !rows.isEmpty)
        if abs(room - settings.above) > 0.5 { settings.above = room }
        layText()
        let tallest = rows.map { AgentCardText.natural($0, width: textWidth, scale: settings.scale) }.max() ?? 0
        let limit = min(Stage.tallestRow(bounds.size, bar: fieldHeight + CGFloat(above.target)), Stage.tallest * max(settings.scale, 1))
        let before = full
        full = rows.isEmpty ? full : min(max(tallest.rounded(), Stage.lowest), max(limit, 60))
        if full != before { rows.forEach(show) }
        motion.follow(
            rows.map(\.id), inner: stage.inner, height: full, least: least, animated: canMove)
        for row in rows where looks[row.id] == nil || !canMove { looks[row.id] = wantedLook(row) }
        if !canMove { barLook = wantedBar }
        if canMove { model.strands.wake() } else { motion.settle() }
        place()
    }

    private func setBarHeight(_ height: CGFloat, field: CGFloat) {
        guard abs(height - field - CGFloat(above.target)) > 0.2 || abs(field - fieldHeight) > 0.2 else { return }
        fieldHeight = field
        above.target = Double(max(height - field, 0))
        if !canMove || bounds.width <= 1 {
            above.value = above.target
            above.speed = 0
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
        let stage = stage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let row = stage.row(full: full), room = stage.orchestrator(full: full)
        rowView.frame = row
        var ends: [String: CGRect] = [:]
        for place in motion.places(inner: stage.inner, full: full) {
            cards[place.id]?.show(place, content: NSSize(width: textWidth, height: max(full, 1)), in: row.width)
            ends[place.id] = place.frame.offsetBy(dx: row.minX, dy: row.minY)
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
            StrandSpace(orchestrator: room, row: row, clear: clear(row), field: shownField), cards: ends,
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
        for place in motion.places(inner: stage.inner, full: full) {
            guard let frame = ends[place.id] else { continue }
            let look = looks[place.id] ?? CardLook()
            panes.append(PanePart(
                frame: frame, radius: Theme.Radius.card,
                look: Theme.Glass.card(
                    dark: dark, solid: solid, ask: look.ask, failed: look.failed, done: look.done,
                    selected: look.selected),
                opacity: place.opacity * shown(frame, in: row)))
        }
        panes.append(PanePart(frame: room, look: Theme.Glass.pane(dark: dark, solid: solid)))
        let field = shownField
        panes.append(PanePart(
            frame: field, look: Theme.Glass.bar(dark: dark, solid: solid, focus: barLook.selected, waits: barLook.ask)))
        var send = Theme.Glass.send(dark: dark, enabled: model.canSend)
        send.frame = CGRect(x: field.maxX - 11 - sendWidth, y: field.maxY - 11 - 32.5, width: sendWidth, height: 32.5)
        panes.append(send)
        shownPanes = panes
        world.show(panes, flat: solid)
    }

    private func clear(_ row: CGRect) -> CGRect? {
        guard motion.scrollRoom(inner: stage.inner) > 0 else { return nil }
        let left: CGFloat = leftCount.isHidden ? 0 : 70, right: CGFloat = rightCount.isHidden ? 0 : 70
        return CGRect(x: row.minX + left, y: row.minY, width: max(row.width - left - right, 1), height: row.height)
    }

    /// A card at an edge where others are out of sight goes out with its text.
    private func shown(_ card: CGRect, in row: CGRect) -> Double {
        guard motion.scrollRoom(inner: stage.inner) > 0 else { return 1 }
        let left = leftCount.isHidden ? 0 : (card.midX - row.minX - 70) / 50
        let right = rightCount.isHidden ? 0 : (row.maxX - card.midX - 70) / 50
        return Double(min(leftCount.isHidden ? 1 : max(0, min(1, left)), rightCount.isHidden ? 1 : max(0, min(1, right))))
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
        var fades = (left: false, right: false)
        defer { fadeRow(left: fades.left, right: fades.right) }
        for (host, isLeft) in [(leftCount, true), (rightCount, false)] {
            let hidden = rows.filter { item in
                guard let card = ends[item.id] else { return false }
                return isLeft ? card.midX < row.minX : card.midX > row.maxX
            }
            let count = EdgeCount(
                count: hidden.count, waits: hidden.contains { $0.state == .needsYou }, isLeft: isLeft
            ) { [weak self] in self?.reveal(hidden, isLeft: isLeft) }
            if host.rootView.content != count { host.rootView = Staged(settings: settings, content: count) }
            host.isHidden = hidden.isEmpty
            if isLeft { fades.left = !hidden.isEmpty } else { fades.right = !hidden.isEmpty }
            host.frame = CGRect(x: isLeft ? row.minX : row.maxX - 64, y: row.midY - 18, width: 64, height: 36)
        }
    }

    /// Cards fade out where a count stands, so it covers no text.
    private func fadeRow(left: Bool, right: Bool) {
        guard left || right, rowView.bounds.width > 200 else {
            rowView.layer?.mask = nil
            return
        }
        let mask = rowView.layer?.mask as? CAGradientLayer ?? CAGradientLayer()
        // Room above and below for the shadows of the cards.
        mask.frame = rowView.bounds.insetBy(dx: 0, dy: -30)
        let width = rowView.bounds.width
        let (none, whole) = (Theme.maskNS.withAlphaComponent(0).cgColor, Theme.maskNS.cgColor)
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [left ? none : whole, left ? none : whole, whole, whole, right ? none : whole, right ? none : whole]
        mask.locations = [0, 70, 120, width - 120, width - 70, width].map { NSNumber(value: Double($0 / width)) }
        rowView.wantsLayer = true
        rowView.layer?.mask = mask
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
        let rest = Stage(
            size: bounds.size, rowHeight: CGFloat(motion.height.target), barHeight: fieldHeight + CGFloat(above.target))
            .orchestrator(full: full)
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

struct StageHolder: NSViewRepresentable {
    let model: AppModel
    let settings: StageSettings

    func makeNSView(context: Context) -> StageView { StageView(model: model, settings: settings) }
    func updateNSView(_ view: StageView, context: Context) {}
}
