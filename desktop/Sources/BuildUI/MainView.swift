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

    public init(model: AppModel, now: Date? = nil) {
        self.model = model
        store = model.store
        self.now = now
    }

    public var body: some View {
        GeometryReader { proxy in
            let panel = !model.openRows.isEmpty || model.showsHistory
            let columns = Columns.split(
                proxy.size.width, open: model.openRows.count, showsPanel: model.showsHistory)
            HStack(spacing: 0) {
                master.frame(width: columns.master)
                if panel {
                    Hairline(vertical: true)
                    detail.frame(width: columns.detail - 1)
                }
                Hairline(vertical: true)
                AgentsColumn(model: model, store: store, now: now)
                    .frame(width: columns.agents - 1)
            }
            .overlay(alignment: .top) {
                if model.paletteShown {
                    PaletteView(model: model, store: store).padding(.top, 10 * Theme.unit)
                }
            }
        }
        .background(Theme.window)
        .sheet(item: $model.confirmClose) { row in
            CloseSheet(row: row) { confirmed in
                model.confirmClose = nil
                if confirmed {
                    model.dismiss(row.id)
                    Task { await store.close(row) }
                }
            }
        }
    }

    private var master: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.unit) {
                Text("Master").font(.rowTitle).foregroundStyle(Theme.text)
                Text(masterWord).font(.rowSmall).foregroundStyle(Theme.muted)
                Spacer()
                Button { model.showsHistory.toggle() } label: {
                    Text("History").font(.rowSmall)
                        .foregroundStyle(model.showsHistory ? Theme.text : Theme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.showsHistory ? .isSelected : [])
            }
            .padding(.horizontal, 2 * Theme.unit)
            .frame(height: 5 * Theme.unit)
            .background(Theme.window)
            Hairline()
            if let problem = store.answerProblem ?? model.notice {
                Banner(text: problem) {
                    store.dismissAnswerProblem()
                    model.notice = nil
                }
            }
            ZStack {
                Theme.terminal
                if let pane = store.master {
                    TerminalSurface(pool: model.pool, paneID: pane.paneID)
                        .accessibilityLabel("Master terminal")
                }
                PhaseView(store: store)
            }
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
        if model.showsHistory {
            HistoryView(model: model, store: store, now: now)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(model.openRows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Hairline() }
                    DetailView(model: model, store: store, row: row, now: now)
                }
            }
        }
    }
}

struct Banner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.unit) {
            Text(text).font(.rowText).foregroundStyle(Theme.text).lineLimit(2)
            Spacer()
            Button("Dismiss", action: dismiss).controlSize(.small)
        }
        .padding(.horizontal, 2 * Theme.unit)
        .padding(.vertical, Theme.unit)
        .background(Theme.hover)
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
        case .reconnecting:
            // The last picture stays readable. Only a line says it is old.
            VStack {
                HStack(spacing: Theme.unit) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting. What you type is kept.").font(.rowText)
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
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
        VStack(spacing: Theme.unit) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Text(text).font(.rowText).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
                .textSelection(.enabled)
            if let action {
                Button(action) { store.tryAgain() }.padding(.top, Theme.unit)
            }
        }
        .padding(3 * Theme.unit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.terminal)
    }
}

struct CloseSheet: View {
    let row: AgentRow
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5 * Theme.unit) {
            Text("Close \(row.name)?").font(.system(size: 15, weight: .semibold))
            Text(
                row.state == .working
                    ? "It is working. Closing ends it now, and what it has not written is lost."
                    : "Its terminal and everything in it ends.")
                .font(.rowText).foregroundStyle(Theme.muted)
            HStack {
                Spacer()
                Button("Keep", role: .cancel) { done(false) }.keyboardShortcut(.cancelAction)
                Button("Close agent", role: .destructive) { done(true) }
            }
        }
        .padding(2.5 * Theme.unit)
        .frame(width: 380)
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
            items.append(Item(id: "ask", title: "Ask master", detail: query) {
                Task { _ = await store.askMaster(query) }
            })
        }
        return items
    }

    var body: some View {
        let items = Self.items(query, model: model, store: store)
        VStack(spacing: 0) {
            TextField("Find an agent, a command, or ask master", text: $query)
                .textFieldStyle(.plain).font(.system(size: 15))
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
            ForEach(Array(items.prefix(9).enumerated()), id: \.element.id) { row, item in
                Button {
                    index = row
                    run(items)
                } label: {
                    HStack(spacing: Theme.unit) {
                        Text(item.title).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.text).fixedSize()
                        Text(item.detail).font(.rowText).foregroundStyle(Theme.muted).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 2 * Theme.unit)
                    .frame(height: 4 * Theme.unit)
                    .background(row == index ? Theme.selected : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row == index ? .isSelected : [])
            }
        }
        .frame(width: 560)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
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
