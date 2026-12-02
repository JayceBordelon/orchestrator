import OrchestratorCore
import SwiftUI

/// The window: a conversation with the orchestrator, and its crew beside it. The
/// entry box under the conversation is the only input. With nothing said and no
/// agents, only the entry box is there.
struct CrewView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var feed: ConversationFeed
    var now: Date?
    @Environment(\.textScale) private var scale
    @AppStorage("sidebarWidth") private var sidebarWidth = Double(Crew.sidebar)

    init(model: AppModel, now: Date? = nil) {
        self.model = model
        store = model.store
        feed = model.feed
        self.now = now
    }

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < Crew.narrow
            let side = narrow || !model.sidebarShown || isEmpty ? 0 : min(max(sidebarWidth, Crew.sidebarLeast), Crew.sidebarMost)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    titleBar(narrow: narrow)
                    if narrow, !store.rows.isEmpty, model.openRows.isEmpty { AgentChips(model: model, store: store).probe("chips") }
                    main(narrow: narrow)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Crew.ground)
                if side > 0 {
                    Rectangle().fill(Theme.line).frame(width: 1)
                        .overlay(divider)
                    VStack(spacing: 0) {
                        Color.clear.frame(height: Crew.bar)
                        AgentList(model: model, store: store, now: now)
                    }
                    .frame(width: side)
                    .probe("sidebar")
                    .background(Crew.side)
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .ignoresSafeArea()
        .background(Crew.ground)
    }

    private var isEmpty: Bool {
        store.phase == .live && store.master != nil && store.rows.isEmpty && feed.conversation.isEmpty && model.outbox.isEmpty
            && store.masterState != .working && store.masterState != .blocked
    }

    @ViewBuilder private func main(narrow: Bool) -> some View {
        if model.searching != nil {
            SearchView(model: model).padding(.horizontal, 16)
        } else if model.showsHistory {
            HistoryView(model: model, store: store, now: now).padding(.horizontal, 16)
        } else if let row = model.openRows.last {
            AgentPage(model: model, store: store, row: row, now: now).id(row.id)
        } else if store.phase != .live || store.master == nil {
            PhaseView(store: store)
        } else if isEmpty {
            empty
        } else {
            VStack(spacing: 0) {
                ConversationView(model: model, store: store, feed: feed, now: now)
                EntryBox(model: model, store: store)
                    .frame(maxWidth: Crew.column)
                    .probe("entry")
                    .padding(.horizontal, 28)
                    .padding(.bottom, 20)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// Only the input, like Spotlight, with the mark faint above it.
    private var empty: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            MarkView(height: 44).opacity(0.35)
            EntryBox(model: model, store: store, alone: true).frame(maxWidth: 600).probe("entry")
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func titleBar(narrow: Bool) -> some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: Crew.lights - 10, height: 1)
            MarkView(height: 18)
            SwiftUI.Text("Orchestrator").font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
            if TestRun.isOn { SwiftUI.Text("TEST, not the app").font(Crew.tiny(scale)).foregroundStyle(Theme.color(.needsYou)) }
            Spacer(minLength: 0)
            barButton("magnifyingglass", "Find an agent or write a message") { model.paletteShown.toggle() }
            barButton("clock", "History") {
                model.closeAll()
                model.showsHistory = true
            }
            if !narrow {
                barButton("sidebar.right", model.sidebarShown ? "Hide the agents" : "Show the agents") {
                    withAnimation(.easeOut(duration: Crew.Motion.panel)) { model.sidebarShown.toggle() }
                }
            }
        }
        .padding(.trailing, 12)
        .frame(height: Crew.bar)
    }

    private func barButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Crew.font(13, 1, .medium)).foregroundStyle(Theme.muted)
                .frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// The sidebar's edge can be dragged, between its least and most.
    private var divider: some View {
        Color.clear.frame(width: 9)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                sidebarWidth = min(max(sidebarWidth - drag.translation.width, Crew.sidebarLeast), Crew.sidebarMost)
            })
    }
}
