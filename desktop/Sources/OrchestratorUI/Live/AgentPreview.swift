import AppKit
import Combine
import OrchestratorCore
import SwiftUI

/// The Preview pane in an agent's window, through the seam (`Stage/AgentPanes.swift`).
/// `LivePane.register()` is called once at the app's start.
@MainActor
enum LivePane {
    private static var registered = false
    private static var frontends: [String: Bool] = [:]

    static func register() {
        guard !registered else { return }
        registered = true
        AgentPanes.register(
            AgentPane(
                .preview,
                claims: { change, context in
                    (LiveKeeper.of(context)?.session ?? LiveSessions.shared.session(agent: context.pane, folder: context.directory)).claims(change)
                },
                offers: { context in offers(context.directory) }
            ) { context in AgentPreview(context: context) })
        // Quitting ends every dev server, the group of each with it.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LiveSessions.shared.endAll() }
        }
    }

    /// Whether the directory has a frontend to preview, read once for each directory.
    static func offers(_ directory: URL) -> Bool {
        if let known = frontends[directory.path] { return known }
        let found = (try? StackDetector.detect(directory).get()) != nil
        frontends[directory.path] = found
        return found
    }

    /// The agent ended: its dev servers end too.
    static func ended(pane: String) { LiveSessions.shared.end(agent: pane) }
}

/// Keeps one window's live session: made with the window's pane view, it starts the dev
/// server at once, gives it the agent's changes, asks for the front, says the short
/// state, and ends the dev server when the window goes.
@MainActor
final class LiveKeeper: ObservableObject {
    let session: LiveSession
    private weak var context: AgentPaneContext?
    private var watches: Set<AnyCancellable> = []
    private static var keepers: [ObjectIdentifier: () -> LiveKeeper?] = [:]

    static func of(_ context: AgentPaneContext) -> LiveKeeper? { keepers[ObjectIdentifier(context)]?() }

    init(context: AgentPaneContext) {
        self.context = context
        // Keyed by the agent's pane id, which never changes, with its folder.
        session = LiveSessions.shared.session(agent: context.pane, folder: context.directory)
        let key = ObjectIdentifier(context)
        Self.keepers[key] = { [weak self] in self }
        session.start()
        context.changed.sink { [weak self] change in self?.take(change) }.store(in: &watches)
        Publishers.CombineLatest(session.$phase, session.$problems)
            .sink { [weak self] phase, problems in self?.say(phase, problems) }
            .store(in: &watches)
    }

    private func take(_ change: AgentChange) {
        let route = session.take(change)
        if route.isFrontend { context?.bring(.preview, because: change) }
    }

    private func say(_ phase: LiveSession.Phase, _ problems: [LiveProblem]) {
        let state: AgentPaneState =
            switch phase {
            case .running: problems.isEmpty ? AgentPaneState(words: "live", tone: .good) : AgentPaneState(words: problems.count == 1 ? "1 problem" : "\(problems.count) problems", tone: .bad)
            case .installing: AgentPaneState(words: "installing", tone: .working)
            case .starting, .reading: AgentPaneState(words: "starting", tone: .working)
            case .restarting: AgentPaneState(words: "restarting", tone: .working)
            case .failed: AgentPaneState(words: "stopped", tone: .bad)
            case .nothing, .stopped: .none
            }
        context?.say(state, for: .preview)
    }

    deinit {
        let session = session
        Task { @MainActor in LiveSessions.shared.end(session) }
    }
}

/// The pane's view for one window.
struct AgentPreview: View {
    @StateObject private var keeper: LiveKeeper

    private weak var context: AgentPaneContext?

    init(context: AgentPaneContext) {
        self.context = context
        _keeper = StateObject(wrappedValue: LiveKeeper(context: context))
    }

    var body: some View {
        PreviewPane(session: keeper.session, jump: { [weak context] path, line in context?.jump(to: path, line: line) })
    }
}
