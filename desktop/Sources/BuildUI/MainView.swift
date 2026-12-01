import BuildCore
import SwiftUI

/// Widths of the three parts. Master never goes below its share and never
/// goes away, whatever else is open.
struct Columns: Equatable {
    var master: CGFloat
    var detail: CGFloat
    var agents: CGFloat

    static func split(_ width: CGFloat, open: Int, showsPanel: Bool) -> Columns {
        let agents = min(max(width * 0.26, 280), 400)
        guard open > 0 || showsPanel else {
            let master = min(width * 0.64, width - agents)
            return Columns(master: master, detail: 0, agents: width - master)
        }
        let rest = width - agents
        let master = (rest * 0.54).rounded()
        return Columns(master: master, detail: rest - master, agents: agents)
    }
}

public struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    var now: Date?
    var scale: CGFloat?
    @State var surfaces = SolidSurfaces()

    public init(model: AppModel, now: Date? = nil, scale: CGFloat? = nil) {
        self.scale = scale
        self.model = model
        store = model.store
        self.now = now
    }

    /// Space around and between panels.
    static let gap = Theme.gap
    /// The height of the window's own controls, which float on the glass.
    static let chrome: CGFloat = 38

    public var body: some View {
        GeometryReader { proxy in
            let strandGap = Theme.strandGap(proxy.size.width)
            let gutter = Theme.gutter(proxy.size.width)
            let width = proxy.size.width - 2 * Self.gap - strandGap - gutter
            let panel = !model.openRows.isEmpty || model.showsHistory || model.searching != nil
            let columns = Columns.split(
                width, open: model.openRows.count, showsPanel: model.showsHistory || model.searching != nil)
            VStack(spacing: 0) {
                chrome
                HStack(spacing: Self.gap) {
                    Panel { master }
                        .frame(width: columns.master - Self.gap)
                        .port("@master")
                        .probe("panel", group: 1)
                    if panel {
                        detail.frame(width: columns.detail - Self.gap).port("@detail")
                    }
                    AgentsColumn(model: model, store: store, now: now)
                        .frame(maxWidth: .infinity)
                        .padding(.trailing, gutter)
                        .port("@right")
                        .padding(.leading, strandGap)
                        .probe("panel", group: 3)
                }
                .padding(.horizontal, Self.gap)
                .padding(.bottom, Self.gap)
            }
            .overlay {
                Strands(field: model.strands).allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                if model.paletteShown {
                    PaletteView(model: model, store: store)
                        .frame(width: min(600, proxy.size.width - 4 * Self.gap))
                        .padding(.top, 10 * Theme.unit)
                }
            }
        }
        .background {
            ZStack {
                if surfaces.isSolid {
                    Theme.panel
                } else {
                    Backdrop()
                    EvenDim()
                    Glow(mood: Glow.mood(store.rows))
                }
                OutsideCounts(field: model.strands)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .onPreferenceChange(PortKey.self) { found in
            MainActor.assumeIsolated { model.strands.place(found) }
        }
        .onPreferenceChange(ProbeKey.self) { frames in Probes.last = frames }
        .environment(\.isSeen, model.isSeen)
        .environment(\.surfaces, surfaces)
        .environment(\.textScale, scale ?? Preferences.textScale)
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        ) { _ in surfaces = SolidSurfaces() }
        .onReceive(NotificationCenter.default.publisher(for: SolidSurfaces.changed)) { _ in
            surfaces = SolidSurfaces()
            model.pool.restyle()
            model.strands.wake()
        }
    }

    private var chrome: some View {
        HStack(spacing: Theme.unit) {
            Spacer()
            HStack(spacing: Theme.unit) {
                MarkView(height: 16)
                Fit(
                TestRun.isOn ? "TEST, not the app" : Identity.productName, .title,
                color: TestRun.isOn ? Theme.color(.needsYou) : Theme.text
                ).fixedSize()
            }
            .padding(.horizontal, 8)
            Spacer()
        }
        .frame(height: Self.chrome)
        .accessibilityHidden(true)
    }

    private var master: some View {
        VStack(spacing: 0) {
            Flow {
                HStack(spacing: Theme.unit) {
                    Fit("Master", .title, whole: true)
                    Fit(masterWord, .small, color: Theme.muted, whole: true)
                }
            } trailing: {
                Button { model.showsHistory.toggle() } label: {
                    Fit("History", .small, color: model.showsHistory ? Theme.text : Theme.muted)
                        .fixedSize()
                        .padding(.horizontal, Theme.unit).padding(.vertical, 4)
                        .background(Capsule().fill(model.showsHistory ? Theme.button : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.showsHistory ? .isSelected : [])
            }
            .padding(.horizontal, 2 * Theme.unit).padding(.top, Theme.unit)
            .frame(minHeight: 5 * Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
            
            if let problem = store.answerProblem ?? model.notice {
                ViewThatFits(in: .vertical) {
                    banner(problem)
                    ScrollView { banner(problem) }
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
            }
            needs
            passedAnswers
            ZStack {
                TerminalGlass()
                if let pane = store.master {
                    TerminalSurface(pool: model.pool, paneID: pane.paneID)
                        .accessibilityLabel("Master terminal")
                }
                PhaseView(store: store)
            }
        }
    }

    /// What waits for the person, at the place where they answer it.
    @ViewBuilder private var needs: some View {
        if !store.waiting.isEmpty {
            Button { model.askAbout(store.waiting[0].id) } label: {
                Fit(
                    store.waiting.count == 1
                        ? "\(store.waiting[0].name) is waiting for you. Tell master what to answer."
                        : store.waiting.map(\.name).joined(separator: ", ")
                            + " are waiting for you. Tell master what to answer.",
                    color: Theme.color(.needsYou))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
                .modifier(Card(kind: .needsYou))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.unit).padding(.bottom, Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(Tall(limit: 110))
        }
    }

    /// What master answered for the person, at once and until dismissed.
    @ViewBuilder private var passedAnswers: some View {
        if !model.passed.isEmpty {
            VStack(spacing: 0) {
                ForEach(model.passed) { answer in
                    Banner(text: answer.sentence) { model.dismissPassed(answer.id) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .modifier(Tall(limit: 130))
        }
    }

    private func banner(_ text: String) -> some View {
        Banner(text: text) {
            store.dismissAnswerProblem()
            model.notice = nil
        }
    }

    private var masterWord: String {
        switch store.masterState {
        case .working: "working"
        case .blocked: "needs you"
        case .idle, .done: "ready"
        case .unknown: ""
        }
    }

    @ViewBuilder private var detail: some View {
        if model.searching != nil {
            Panel { SearchView(model: model) }.probe("panel", group: 2)
        } else if model.showsHistory {
            Panel { HistoryView(model: model, store: store, now: now) }.probe("panel", group: 2)
        } else {
            VStack(spacing: Self.gap) {
                ForEach(Array(model.openRows.enumerated()), id: \.element.id) { index, row in
                    Panel {
                        DetailView(model: model, store: store, row: row, now: now)
                    }
                    .probe("panel", group: 10 + index)
                }
            }
        }
    }
}

/// The denser pane a terminal stands on, inside its panel.
struct TerminalGlass: View {
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.pane, style: .continuous)
            .fill((scheme == .dark ? Theme.black : Theme.white).opacity(surfaces.isSolid ? 0 : surfaces.terminal))
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.pane, style: .continuous)
                    .fill(Theme.terminal.opacity(surfaces.isSolid || surfaces.terminal >= 1 ? 1 : 0)))
            .padding(.horizontal, 6).padding(.bottom, 6)
    }
}

struct Banner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        Flow { Fit(text) } trailing: { Button("Dismiss", action: dismiss).buttonStyle(GlassButton()) }
        .padding(.horizontal, 2 * Theme.unit)
        .padding(.vertical, Theme.unit)
        .modifier(Card())
        .padding(.horizontal, Theme.unit).padding(.bottom, Theme.unit)
    }
}

/// Everything that is not the normal running state, in plain words.
struct PhaseView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        switch store.phase {
        case .live where store.master == nil:
            card("Nothing is open", "The server runs, but it has no master terminal.", nil)
        case .live:
            EmptyView()
        case .starting:
            card("Starting", "Connecting to the server.", nil)
        case let .upgrading(line):
            VStack(spacing: 1.5 * Theme.unit) {
                MarkView(height: 52)
                Fit("Getting ready", .big)
                HStack(spacing: Theme.unit) {
                    ProgressView().controlSize(.small)
                    Fit(line, color: Theme.muted)
                }
                .frame(maxWidth: 420)
                Button("Skip") { store.skipUpgrade() }.buttonStyle(GlassButton()).padding(.top, Theme.unit)
            }
            .padding(3 * Theme.unit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .reconnecting:
            // The last picture stays readable. Only a line says it is old.
            VStack {
                HStack(spacing: Theme.unit) {
                    ProgressView().controlSize(.small)
                    Fit("Reconnecting. What you type to master is kept for a moment.")
                }
                .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
                .background(Capsule().fill(Theme.panel))
                .overlay(Capsule().strokeBorder(Theme.line))
                .padding(Theme.unit)
                Spacer()
            }
        case let .offline(reason):
            card("The server is not running", reason, "Start it again")
        case let .versionMismatch(server):
            card(
                "This app and the server do not match",
                "The server speaks version \(server), this app speaks \(Identity.clientProtocol). "
                    + "Your sessions keep running. Install the matching version, or use the terminal client.",
                "Check again")
        }
    }

    private func card(_ title: String, _ text: String, _ action: String?) -> some View {
        // Taller than the pane, it scrolls. It is never cut.
        ViewThatFits(in: .vertical) {
            cardBody(title, text, action)
            ScrollView { cardBody(title, text, action) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cardBody(_ title: String, _ text: String, _ action: String?) -> some View {
        VStack(spacing: 1.5 * Theme.unit) {
            MarkView(height: 52)
            Fit(title, .big)
            Fit(text, color: Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 400)
            if let action {
                Button(action) { store.tryAgain() }.buttonStyle(GlassButton()).padding(.top, Theme.unit)
            }
        }
        .multilineTextAlignment(.center)
        .padding(3 * Theme.unit)
        .modifier(Card())
        .padding(2 * Theme.unit)
        .frame(maxWidth: .infinity)
    }
}

/// Cmd K: agents, commands, and a request to master.
struct PaletteView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @State var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let run: @MainActor () -> Void
    }

    @MainActor static func items(_ query: String, model: AppModel, store: SessionStore) -> [Item] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ texts: String...) -> Bool {
            needle.isEmpty || texts.contains { $0.lowercased().contains(needle) }
        }
        var items: [Item] = store.rows
            .filter { matches($0.name, $0.task, $0.activity, $0.place, $0.state.word) }
            .map { row in
                Item(id: row.id, title: row.name, detail: "\(row.state.word). \(row.task)") {
                    model.select(row.id)
                }
            }
        // What changes something is said to master, where it can be read first.
        if !needle.isEmpty {
            for row in store.rows {
                for (verb, fits) in [("Stop", row.state == .working), ("Close", true)]
                where fits && matches("\(verb) \(row.name)") {
                    items.append(Item(id: verb + row.id, title: "\(verb) \(row.name)", detail: "Tells master") {
                        model.putToMaster("\(verb) \(row.name).")
                    })
                }
            }
        }
        if store.count(.done) > 0, matches("Close all that are done") {
            let names = store.rows.filter { $0.state == .done }.map(\.name).joined(separator: ", ")
            items.append(Item(id: "closeDone", title: "Close all that are done", detail: "Tells master") {
                model.putToMaster("Close the agents that are done: \(names).")
            })
        }
        let commands: [(String, String, @MainActor () -> Void)] = [
            ("Go to master", "⌘1", { model.focusMaster() }),
            ("Show history", "⌘Y", { model.showsHistory = true }),
            ("Next agent that needs you", "⌘J", { model.selectNextWaiting() }),
            ("Larger text", "⌘+", { model.changeFont(by: 1) }),
            ("Smaller text", "⌘-", { model.changeFont(by: -1) }),
        ]
        for (title, keys, run) in commands where matches(title) {
            items.append(Item(id: title, title: title, detail: keys, run: run))
        }
        if !needle.isEmpty {
            items.append(Item(id: "ask", title: "Tell master", detail: query) { model.putToMaster(query) })
        }
        return items
    }

    var body: some View {
        let items = Self.items(query, model: model, store: store)
        VStack(spacing: 0) {
            TextField("Find an agent, a command, or ask master", text: $query)
                .textFieldStyle(.plain).font(TextStyle.field.font(1))
                .padding(2 * Theme.unit)
                .focused($focused)
                .onSubmit { run(items) }
                .onKeyPress(.downArrow) { move(1, items.count) }
                .onKeyPress(.upArrow) { move(-1, items.count) }
                .onKeyPress(.escape) {
                    model.paletteShown = false
                    model.focusMaster()
                    return .handled
                }
                .onChange(of: query) { index = 0 }
            Hairline()
            ScrollView {
              VStack(spacing: 0) {
            ForEach(Array(items.prefix(9).enumerated()), id: \.element.id) { row, item in
                Button {
                    index = row
                    run(items)
                } label: {
                    HStack(spacing: Theme.unit) {
                        Flow { Fit(item.title, .title) } trailing: { Fit(item.detail, color: Theme.muted) }
                    }
                    .padding(.horizontal, 2 * Theme.unit).padding(.vertical, 6)
                    .frame(minHeight: 4.5 * Theme.unit)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                            .fill(row == index ? Theme.selected : .clear).padding(.horizontal, Theme.unit))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row == index ? .isSelected : [])
            }
              }
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, Theme.unit)
        .background(Panel(solid: true) { Theme.clear })
        .shadow(color: Theme.black.opacity(0.25), radius: 30, y: 14)
        .onAppear { focused = true }
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        let shown = min(count, 9)
        if shown > 0 { index = (index + step + shown) % shown }
        return .handled
    }

    private func run(_ items: [Item]) {
        guard items.indices.contains(index) else { return }
        model.paletteShown = false
        items[index].run()
    }
}
