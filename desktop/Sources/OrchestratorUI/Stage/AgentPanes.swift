import Combine
import OrchestratorCore
import SwiftUI

/// The seam between an agent's window and the panes beside its editor.
///
/// An agent's window shows one agent at work in one directory: the tree and the editor
/// as before, and beside them a side area with up to three panes, one in front at a
/// time: Preview (the running frontend), Tests (the tests that cover a change) and
/// Progress (the timeline of the agent's work). The window owns the layout, the tabs of
/// the side area and what is in front. A pane owns its view and its engine.
///
/// How a pane plugs in:
///   1. Its engine lives in OrchestratorCore (`Live/`, `Progress/`) and takes
///      `AgentChange` values.
///   2. Its view is a SwiftUI view that is made from an `AgentPaneContext`.
///   3. It is registered once, at the app's start: `AgentPanes.register(AgentPane(...))`.
///
/// What the window gives a pane, all in `AgentPaneContext`: the agent's name and pane id,
/// the directory, every change as it happens (`changed`) and the last ones (`changes`),
/// whether the pane is in front (`front`), and `jump` to bring a file and line into the
/// editor. What a pane gives back: `bring` to ask for the front, and `say` for the short
/// state beside its title.
enum AgentPaneKind: String, CaseIterable, Identifiable, Sendable {
    case preview, tests, progress
    var id: String { rawValue }

    /// The word on the pane's tab.
    var title: String {
        switch self {
        case .preview: "Preview"
        case .tests: "Tests"
        case .progress: "Progress"
        }
    }

    /// The SF Symbol beside the word.
    var symbol: String {
        switch self {
        case .preview: "play.rectangle"
        case .tests: "checklist"
        case .progress: "chart.line.uptrend.xyaxis"
        }
    }
}

/// The short state a pane shows beside its title, such as "3 failing" or "building".
struct AgentPaneState: Equatable {
    enum Tone { case quiet, working, good, bad }
    var words: String
    var tone: Tone = .quiet

    static let none = AgentPaneState(words: "")
}

/// What one agent's window hands to each of its panes. One per window, shared by its
/// panes, alive as long as the window.
@MainActor
final class AgentPaneContext: ObservableObject {
    /// The agent's name as the rail shows it.
    @Published private(set) var agent: String
    /// The runtime's pane id of the agent. It never changes for a window.
    let pane: String
    /// The directory the window shows, usually the agent's worktree.
    let directory: URL
    /// The branch of the directory, where it is a git checkout.
    @Published var branch: String?
    /// Whether the agent is at work right now.
    @Published var working = false

    /// The last changes, oldest first, at most `AgentPaneContext.kept`.
    @Published private(set) var changes: [AgentChange] = []
    /// Every change as it happens, on the main thread. Only changes of this agent in
    /// this directory come through.
    let changed = PassthroughSubject<AgentChange, Never>()
    static let kept = 200

    /// The pane in front in the side area, nil while the side area is closed.
    @Published private(set) var front: AgentPaneKind?
    /// What each pane says beside its title.
    @Published private(set) var states: [AgentPaneKind: AgentPaneState] = [:]

    /// Set by the window: brings a file and a line (1 based) into the editor.
    var onJump: (String, Int?) -> Void = { _, _ in }
    /// A pane asks for the front. `because` is the change that made it ask. As it is
    /// set here the pane comes forward, unless the person chose a pane himself a moment
    /// ago (`Stage.Motion.hands`).
    var onBring: (AgentPaneKind, AgentChange?) -> Void = { _, _ in }
    /// When the person chose a pane himself.
    private(set) var chosen: Date?

    init(agent: String, pane: String, directory: URL, branch: String? = nil) {
        self.agent = agent
        self.pane = pane
        self.directory = directory
        self.branch = branch
        onBring = { [weak self] kind, _ in
            guard let self, self.mayBring() else { return }
            self.show(kind)
        }
    }

    /// False for the moment after the person chose a pane: nothing takes it from him.
    func mayBring(now: Date = Date()) -> Bool {
        chosen.map { now.timeIntervalSince($0) > Stage.Motion.hands } ?? true
    }

    /// The person chose a pane.
    func choose(_ kind: AgentPaneKind, at: Date = Date()) {
        chosen = at
        show(kind)
    }

    // MARK: For panes

    /// Brings a file of the directory into the editor. `path` is whole or relative to
    /// the directory, `line` is 1 based.
    func jump(to path: String, line: Int? = nil) {
        let whole = path.hasPrefix("/") ? path : directory.appendingPathComponent(path).path
        onJump(whole, line)
    }

    /// Asks the window to bring this pane to the front. The window decides: it does not
    /// take the front from a pane the person chose a moment ago.
    func bring(_ kind: AgentPaneKind, because change: AgentChange? = nil) {
        onBring(kind, change)
    }

    /// Says the pane's short state beside its title.
    func say(_ state: AgentPaneState, for kind: AgentPaneKind) {
        if states[kind] != state { states[kind] = state }
    }

    func isFront(_ kind: AgentPaneKind) -> Bool { front == kind }

    // MARK: For the window

    /// The window tells a change. It reaches `changed` and `changes`.
    func tell(_ change: AgentChange) {
        changes.append(change)
        if changes.count > Self.kept { changes.removeFirst(changes.count - Self.kept) }
        changed.send(change)
        // The pane that the change belongs to comes forward: Preview for a frontend
        // file, Tests for one that tests cover.
        if let kind = AgentPanes.claimant(of: change, in: self) { bring(kind, because: change) }
    }

    func show(_ kind: AgentPaneKind?) {
        if front != kind { front = kind }
    }

    func renamed(_ name: String) {
        if agent != name { agent = name }
    }
}

/// One pane as it is registered: its kind, how its view is made, and which changes are
/// its own. The view is made once per window and kept while the window lives, also
/// while another pane is in front, so an engine started in `make` runs on.
struct AgentPane {
    let kind: AgentPaneKind
    /// True when a change is this pane's to show, such as a frontend file for Preview
    /// or a file that tests cover for Tests. The window brings the first pane that
    /// claims a change, asked in the order Preview, Tests, Progress.
    var claims: @MainActor (AgentChange, AgentPaneContext) -> Bool = { _, _ in false }
    /// False when the pane has nothing to show for a directory, such as Preview where
    /// there is no frontend. Its tab is left out then.
    var offers: @MainActor (AgentPaneContext) -> Bool = { _ in true }
    let make: @MainActor (AgentPaneContext) -> AnyView

    init<V: View>(
        _ kind: AgentPaneKind,
        claims: @escaping @MainActor (AgentChange, AgentPaneContext) -> Bool = { _, _ in false },
        offers: @escaping @MainActor (AgentPaneContext) -> Bool = { _ in true },
        @ViewBuilder make: @escaping @MainActor (AgentPaneContext) -> V
    ) {
        self.kind = kind
        self.claims = claims
        self.offers = offers
        self.make = { AnyView(make($0)) }
    }
}

/// The panes that are registered. A kind that nobody registered shows a quiet line
/// that says so, so the window is whole before every pane exists.
@MainActor
enum AgentPanes {
    private(set) static var all: [AgentPaneKind: AgentPane] = [:]

    static func register(_ pane: AgentPane) { all[pane.kind] = pane }

    /// For tests.
    static func forget(_ kind: AgentPaneKind) { all[kind] = nil }

    /// The panes a window shows for its directory, in the order of their tabs.
    static func offered(to context: AgentPaneContext) -> [AgentPaneKind] {
        AgentPaneKind.allCases.filter { kind in all[kind].map { $0.offers(context) } ?? true }
    }

    /// The pane that should come forward for a change, or nil when none claims it.
    static func claimant(of change: AgentChange, in context: AgentPaneContext) -> AgentPaneKind? {
        AgentPaneKind.allCases.first { kind in
            guard let pane = all[kind], pane.offers(context) else { return false }
            return pane.claims(change, context)
        }
    }

    /// The view of a pane for a window.
    static func view(_ kind: AgentPaneKind, _ context: AgentPaneContext) -> AnyView {
        if let pane = all[kind] { return pane.make(context) }
        return AnyView(
            Text("\(kind.title) is not here yet")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }
}
