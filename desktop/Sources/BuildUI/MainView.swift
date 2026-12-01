import BuildCore
import SwiftUI

/// The window: what is behind everything, the stage, and the palette over it.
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
        StageHolder(model: model, settings: settings)
            .overlay(alignment: .top) { title }
            .overlay(alignment: .top) {
                if model.paletteShown {
                    PaletteView(model: model, store: store)
                        .frame(maxWidth: 600).padding(.horizontal, 2 * Stage.edge)
                        .padding(.top, 10 * Theme.unit)
                }
            }
            .background { WindowGlass(store: store).ignoresSafeArea() }
            .ignoresSafeArea()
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
                model.strands.wake()
            }
    }

    private var title: some View {
        HStack(spacing: Theme.unit) {
            MarkView(height: 24)
            if TestRun.isOn { Fit("TEST, not the app", .title, color: Theme.color(.needsYou)).fixedSize() }
        }
        .frame(height: Stage.chrome)
        .accessibilityHidden(true)
    }
}

/// What is behind everything.
private struct WindowGlass: View {
    @ObservedObject var store: SessionStore
    @Environment(\.surfaces) private var surfaces

    var body: some View {
        ZStack {
            if surfaces.isSolid {
                Theme.panel
            } else {
                Backdrop()
                EvenDim()
                Glow(mood: Glow.mood(store.rows))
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
                    items.append(Item(id: verb + row.id, title: "\(verb) \(row.name)", detail: "As a message") {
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
        let commands: [(String, String, @MainActor () -> Void)] = [
            ("Go to the orchestrator", "⌘1", { model.closeAll() }),
            ("Show history", "⌘Y", { model.showsHistory = true }),
            ("Next agent that needs you", "⌘J", { model.selectNextWaiting() }),
            ("Larger text", "⌘+", { model.changeFont(by: 1) }),
            ("Smaller text", "⌘-", { model.changeFont(by: -1) }),
        ]
        for (title, keys, run) in commands where matches(title) {
            items.append(Item(id: title, title: title, detail: keys, run: run))
        }
        if !needle.isEmpty {
            items.append(Item(id: "ask", title: "Write a message", detail: query) { model.putInMessage(query) })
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
