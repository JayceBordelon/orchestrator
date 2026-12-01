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
            .ignoresSafeArea()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One agent's card: a host that is laid out for the card's width, in a frame
/// that opens and closes around it.
private final class CardHost: NSView {
    let host: NSHostingView<Staged<AgentCard>>
    /// Beside the host and not in it: each time SwiftUI adds a glass view,
    /// AppKit keeps some of what it cost.
    let glass = GlassView.make(radius: Theme.Radius.card)
    override var isFlipped: Bool { true }

    init(_ card: Staged<AgentCard>) {
        host = NSHostingView(rootView: card)
        super.init(frame: .zero)
        wantsLayer = true
        host.sizingOptions = []
        addSubview(glass)
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ place: RowMotion.Place, isSolid: Bool) {
        if glass.isHidden != isSolid { glass.isHidden = isSolid }
        frame = place.frame
        // Its shadow may leave a card that stands, but not one that opens.
        layer?.masksToBounds = place.opacity < 1
        alphaValue = place.opacity
        let size = NSSize(width: place.contentWidth, height: place.frame.height)
        if host.frame.size != size {
            host.setFrameSize(size)
            glass.setFrameSize(size)
        }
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
    private let paneGlass: NSHostingView<Staged<PaneGlass>>
    private let paneHost: NSHostingView<Staged<OrchestratorPane>>
    private let barHost: NSHostingView<Staged<MessageBar>>
    private let strands: StrandView
    private var barHeight = MessageBar.least
    private var bag: Set<AnyCancellable> = []

    override var isFlipped: Bool { true }

    init(model: AppModel, settings: StageSettings) {
        self.model = model
        self.settings = settings
        store = model.store
        paneGlass = NSHostingView(rootView: Staged(settings: settings, name: "glass", content: PaneGlass()))
        paneHost = NSHostingView(
            rootView: Staged(settings: settings, name: "pane", content: OrchestratorPane(model: model, store: model.store, now: settings.now)))
        barHost = NSHostingView(
            rootView: Staged(settings: settings, name: "bar", content: MessageBar(model: model, store: model.store)))
        strands = StrandView(field: model.strands)
        super.init(frame: .zero)
        isShown = { [weak self] in self?.window?.occlusionState.contains(.visible) ?? false }
        wantsLayer = true
        pane.wantsLayer = true
        pane.layer?.masksToBounds = true
        pane.layer?.cornerRadius = Theme.Radius.panel
        pane.layer?.cornerCurve = .continuous
        for host in [paneGlass, paneHost, barHost] as [NSView] { host.autoresizingMask = [] }
        paneGlass.sizingOptions = []
        paneHost.sizingOptions = []
        barHost.sizingOptions = []
        pane.addSubview(paneGlass)
        pane.addSubview(paneHost)
        for view in [rowView, pane, barHost, strands] as [NSView] { addSubview(view) }
        rowView.setAccessibilityElement(true)
        rowView.setAccessibilityRole(.group)
        rowView.setAccessibilityLabel("Agents")
        setAccessibilityChildrenInNavigationOrder([rowView, pane, barHost])
        model.strands.moveStage = { [weak self] in self?.move($0) ?? false }
        model.onBarHeight = { [weak self] in self?.setBarHeight($0) }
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
        for row in rows {
            let card = AgentCard(model: model, row: row, now: settings.now, showsTask: showsTask)
            if let host = cards[row.id] {
                host.host.rootView = Staged(settings: settings, name: row.id, content: card)
            } else {
                let host = CardHost(Staged(settings: settings, name: row.id, content: card))
                cards[row.id] = host
                rowView.addSubview(host)
            }
        }
        rowView.setAccessibilityChildrenInNavigationOrder(rows.compactMap { cards[$0.id] })
        measure()
    }

    private var showsTask: Bool {
        Stage.cardWidth(count: rows.count, inner: stage.inner, scale: settings.scale) >= Stage.withTask * settings.scale
    }

    /// How tall the row has to be for its tallest card, and where it goes.
    private func measure() {
        guard bounds.width > 1 else { return }
        let width = Stage.cardWidth(count: rows.count, inner: stage.inner, scale: settings.scale)
        let tallest = rows.map { row -> CGFloat in
            // Without its glass, which is costly to make.
            let text = AgentCardText(row: row, now: settings.now, showsTask: showsTask)
                .padding(AgentCard.inset).frame(width: width)
                .environment(\.textScale, settings.scale)
            return NSHostingController(rootView: text).sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }.max() ?? 0
        let limit = Stage.tallestRow(bounds.size, bar: barHeight)
        full = rows.isEmpty ? full : min(tallest.rounded(.up), limit)
        motion.follow(rows.map(\.id), inner: stage.inner, height: full, scale: settings.scale, animated: canMove)
        if canMove { model.strands.wake() } else { motion.settle() }
        place()
    }

    private func setBarHeight(_ height: CGFloat) {
        guard abs(height - barHeight) > 0.5 else { return }
        barHeight = height
        needsLayout = true
    }

    override func layout() {
        super.layout()
        measure()
    }

    // MARK: Motion

    private func move(_ step: Double) -> Bool {
        guard !motion.isAtRest else { return false }
        let moves = motion.advance(step)
        for (id, host) in cards where !motion.items.contains(where: { $0.id == id }) {
            host.removeFromSuperview()
            cards[id] = nil
        }
        place()
        return moves
    }

    private func place() {
        let stage = stage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let row = stage.row(full: full), room = stage.orchestrator(full: full)
        rowView.frame = row
        var ends: [String: CGRect] = [:]
        for place in motion.places(inner: stage.inner, full: full) {
            cards[place.id]?.show(place, isSolid: settings.surfaces.isSolid)
            ends[place.id] = place.frame.offsetBy(dx: row.minX, dy: row.minY)
        }
        placePane(room)
        barHost.frame = stage.bar
        strands.frame = bounds
        CATransaction.commit()
        model.strands.place(StrandSpace(orchestrator: room, row: row), cards: ends)
    }

    /// The program in the pane gets its size once, when the row stands. Until
    /// then its picture keeps its place at the bottom and is covered from above.
    private func placePane(_ room: CGRect) {
        let isFirst = pane.frame.isEmpty
        let isNewWidth = abs(pane.frame.width - room.width) > 0.5
        pane.frame = room
        paneGlass.frame = pane.bounds
        if motion.isAtRest || isFirst || isNewWidth {
            let rest = Stage(size: bounds.size, rowHeight: CGFloat(motion.height.target), barHeight: barHeight)
                .orchestrator(full: full)
            paneHost.setFrameSize(rest.size)
        }
        paneHost.setFrameOrigin(NSPoint(x: 0, y: pane.bounds.height - paneHost.frame.height))
    }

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
        return (rowView.frame, pane.frame, pane.convert(paneHost.frame, to: self), barHost.frame, placed)
    }

    func step(_ seconds: Double) -> Bool { move(seconds) }
}

struct StageHolder: NSViewRepresentable {
    let model: AppModel
    let settings: StageSettings

    func makeNSView(context: Context) -> StageView { StageView(model: model, settings: settings) }
    func updateNSView(_ view: StageView, context: Context) {}
}
