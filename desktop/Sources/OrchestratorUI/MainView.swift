import OrchestratorCore
import SwiftUI

/// What the window's views need from it.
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

/// The window: the conversation, its crew, and the palette over them.
public struct MainView: View {
    @ObservedObject var model: AppModel
    let store: SessionStore
    @StateObject private var settings: StageSettings

    public init(model: AppModel, now: Date? = nil, scale: CGFloat? = nil) {
        self.model = model
        store = model.store
        _settings = StateObject(wrappedValue: StageSettings(scale: scale ?? Preferences.textScale, now: now))
    }

    public var body: some View {
        Group {
            if let bench = model.workbench {
                StageView(model: model, bench: bench, now: settings.now)
            } else {
                CrewView(model: model, now: settings.now)
            }
        }
            .overlay(alignment: .top) {
                if model.paletteShown {
                    GeometryReader { proxy in
                        let top = min(10 * Theme.unit, proxy.size.height * 0.1)
                        PaletteView(model: model, store: store, most: proxy.size.height - 2 * top)
                            .frame(maxWidth: 600).padding(.horizontal, 38)
                            .frame(maxWidth: .infinity)
                            .padding(.top, top)
                    }
                }
            }
            .ignoresSafeArea()
            .onPreferenceChange(ProbeKey.self) { if Probes.on { Probes.last = $0 } }
            .environment(\.surfaces, settings.surfaces)
            .environment(\.textScale, settings.scale)
            .environment(\.isSeen, model.isSeen)
            .onChange(of: model.isSeen) { settings.isSeen = model.isSeen }
            .onReceive(
                NSWorkspace.shared.notificationCenter.publisher(
                    for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            ) { _ in settings.surfaces = SolidSurfaces() }
            .onReceive(NotificationCenter.default.publisher(for: SolidSurfaces.changed)) { _ in
                settings.surfaces = SolidSurfaces()
                settings.scale = Preferences.textScale
                model.pool.restyle()
                for window in NSApp.windows { (window as? MainWindow)?.fitText(settings.scale) }
            }
    }
}

/// It goes by itself once it was in sight for a while, but not while it is read.
/// The seconds in which the window was not seen do not count.
struct Banner: View {
    let text: String
    let dismiss: () -> Void
    @State private var isRead = false
    @State private var spent = 0.0
    /// It goes only by hand.
    var stays = false
    var seconds = Theme.Motion.banner
    /// What there is for its text.
    var most = CGFloat.infinity
    /// How many more stand behind it.
    var more = 0
    /// With as little around it as can be.
    var isLow = false
    @Environment(\.textScale) private var scale
    @Environment(\.isSeen) private var isSeen

    /// Whole lines, and where there are more the next one shows that softly.
    private var lines: CGFloat {
        max((most / line).rounded(.down), 1) * line
    }
    private var line: CGFloat {
        let font = TextStyle.small.nsFont(scale)
        return (font.ascender - font.descender + font.leading).rounded(.up)
    }

    var body: some View {
        // Its button stands at its top, so it is in sight wherever the text ends. A
        // long one scrolls by itself.
        HStack(alignment: .top, spacing: Theme.unit) {
            Fit(text, isLow ? .small : .body, color: stays ? Theme.color(.needsYou) : Theme.text)
                .modifier(Tall(limit: isLow ? lines + line * 0.6 : min(90 * max(scale, 1), most), fades: true, fade: isLow ? line * 0.6 : Theme.fade))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isLow ? 1 : 4)
            VStack(alignment: .trailing, spacing: 2) {
                Button("Dismiss", action: dismiss).buttonStyle(GlassButton()).fixedSize()
                if more > 0 { Fit("and \(more) more", .small, color: Theme.color(.needsYou), whole: true).fixedSize() }
            }
        }
        .padding(.horizontal, 2 * Theme.unit)
        .padding(.vertical, isLow ? Theme.unit / 2 : Theme.unit)
        .modifier(Card(isHeld: stays))
        .padding(.horizontal, Theme.unit).padding(.bottom, isLow ? Theme.unit / 2 : Theme.unit)
        .onHover { isRead = $0 }
        .task(id: isSeen && !isRead) {
            guard isSeen, !isRead, !stays else { return }
            while spent < seconds {
                let step = min(seconds - spent, 0.5)
                guard (try? await Task.sleep(for: .seconds(step))) != nil else { return }
                spent += step
            }
            dismiss()
        }
    }
}

/// Everything that is not the normal running state, in plain words.
struct PhaseView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        switch store.phase {
        case .live where store.master == nil:
            card("Nothing is open", "The server runs, but it has no orchestrator.", nil)
        case .live:
            EmptyView()
        case .starting:
            card("Starting", "Connecting to the server. The first start after an update can take a few seconds.", nil)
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
                    Fit("Reconnecting")
                }
                .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
                .background(Capsule().fill(Theme.panel))
                .overlay(Capsule().strokeBorder(Theme.line))
                .padding(Theme.unit)
                Spacer()
            }
        case let .offline(reason):
            card("The server is not running", reason, "Start it again", logs: true)
        case let .notAnswering(pid):
            card(
                "The server is not answering yet", "It is there, as process \(String(pid)). Nothing was ended. Waiting.",
                "Try again", logs: true)
        case let .there(words, waits):
            TimelineView(.periodic(from: .now, by: 5)) { time in
                let long = store.unknownSince.map { time.date.timeIntervalSince($0) >= store.beforeStart } ?? false
                card(
                    waits ? "The server is not answering yet" : "The server can not be reached",
                    long ? words + " The server can be asked to start. It looks for itself and does not start while anything may have its place." : words,
                    "Try again", logs: true, start: long)
            }
        case let .versionMismatch(server):
            card(
                "This app and the server do not match",
                "The server speaks version \(server), this app speaks \(Identity.clientProtocol). "
                    + "Your sessions keep running. Install the matching version, or use the terminal client.",
                "Check again")
        }
    }

    private func card(_ title: String, _ text: String, _ action: String?, logs: Bool = false, start: Bool = false) -> some View {
        // Taller than the pane, it scrolls. It is never cut.
        ViewThatFits(in: .vertical) {
            cardBody(title, text, action, logs, start)
            ScrollView { cardBody(title, text, action, logs, start) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cardBody(_ title: String, _ text: String, _ action: String?, _ logs: Bool, _ start: Bool = false) -> some View {
        VStack(spacing: 1.5 * Theme.unit) {
            MarkView(height: 52)
            Fit(title, .big)
            Fit(text, color: Theme.muted, alignment: .center).frame(maxWidth: 400)
            if let action {
                HStack(spacing: Theme.unit) {
                    Button(action) { store.tryAgain() }.buttonStyle(GlassButton())
                    if start {
                        Button("Start it") { store.startAnyway() }.buttonStyle(GlassButton())
                    }
                    if logs {
                        Button("Show Logs") { NSWorkspace.shared.open(Log.shared.directory) }.buttonStyle(GlassButton())
                    }
                }
                .padding(.top, Theme.unit)
            }
        }
        .multilineTextAlignment(.center)
        .padding(3 * Theme.unit)
        .modifier(Card(overText: true))
        .padding(2 * Theme.unit)
        .frame(maxWidth: .infinity)
    }
}

/// Cmd K: agents, and sentences for the orchestrator.
struct PaletteView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    /// The height there is for it.
    var most: CGFloat = 520
    @State var query = ""
    @Environment(\.textScale) private var scale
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
                Item(id: row.id, title: row.shownName, detail: "\(row.state.word). \(row.task)") {
                    model.select(row.id)
                }
            }
        // What changes something is said to master, where it can be read first.
        if !needle.isEmpty {
            for row in store.rows {
                for (verb, fits) in [("Stop", row.state == .working), ("Close", true)]
                where fits && matches("\(verb) \(row.name)") {
                    items.append(Item(id: verb + row.id, title: "\(verb) \(row.shownName)", detail: "As a message") {
                        model.putInMessage("\(verb) \(row.name).")
                    })
                }
            }
        }
        if store.count(.done) > 0, matches("Close all that are done") {
            let names = store.rows.filter { $0.state == .done }.map(\.name).joined(separator: ", ")
            items.append(Item(id: "closeDone", title: "Close all that are done", detail: "As a message") {
                model.putInMessage("Close the agents that are done: \(names).")
            })
        }
        if !needle.isEmpty {
            items.append(Item(id: "ask", title: "Write a message", detail: query) { model.putInMessage(query) })
        }
        return items
    }

    var body: some View {
        let items = Self.items(query, model: model, store: store)
        VStack(spacing: 0) {
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .modifier(Prompt(text: "Find an agent, or write a message", isEmpty: query.isEmpty))
                .font(TextStyle.field.font(scale))
                .padding(2 * Theme.unit)
                .focused($focused)
                .onSubmit { run(items) }
                .onKeyPress(.downArrow) { move(1, items.count) }
                .onKeyPress(.upArrow) { move(-1, items.count) }
                .onKeyPress(.escape) {
                    model.paletteShown = false
                    model.focusMessage()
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
              .padding(.bottom, Theme.fade)
            }
            .modifier(FootFade(over: Theme.fade))
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: false)
        }
        .padding(.bottom, Theme.unit)
        .frame(maxHeight: most, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Panel { Theme.clear })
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
