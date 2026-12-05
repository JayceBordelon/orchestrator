import Combine
import Foundation
import OrchestratorCore
import SwiftUI

/// The tests and the timeline of one agent's window: it hears the window's changes,
/// gives them to a `TestEngine`, keeps the `ProgressTimeline`, and says the short state
/// beside the Tests and Progress tabs. The Tests pane and the Progress pane of a window
/// share it.
@MainActor
final class ProgressSession: ObservableObject {
    @Published private(set) var tests = TestEngineState()
    @Published private(set) var timeline: ProgressTimeline
    /// The agent's last report, as the runtime has it.
    @Published private(set) var progress: AgentProgress?

    let directory: String
    let agent: String
    private weak var context: AgentPaneContext?
    private var engine: TestEngine?
    private var listening: AnyCancellable?
    private let file: URL?
    private var pendingState: TestEngineState?
    private var flushing = false
    private var recorded = Set<Int>()

    /// `place` keeps the timeline between windows, nil keeps nothing.
    init(context: AgentPaneContext, place: URL?, start: Bool = true, environment: [String: String]? = nil) {
        self.context = context
        directory = context.directory.path
        agent = context.agent
        file = place.map { ProgressTimeline.file(for: context.directory.path, agent: context.agent, in: $0) }
        timeline = file.flatMap(ProgressTimeline.load(from:)) ?? ProgressTimeline()
        guard start else { return }
        engine = TestEngine(directory: directory, agent: agent, environment: environment) { [weak self] state in
            DispatchQueue.main.async { self?.heard(state) }
        }
        for change in context.changes { take(change, bring: false) }
        listening = context.changed.sink { [weak self] change in self?.take(change, bring: true) }
    }

    /// For tests and previews: a session that only shows what it is given.
    init(showing tests: TestEngineState, timeline: ProgressTimeline, progress: AgentProgress?, directory: String = "/tmp/project", agent: String = "agent") {
        self.tests = tests
        self.timeline = timeline
        self.progress = progress
        self.directory = directory
        self.agent = agent
        file = nil
    }

    deinit {
        engine?.stop()
        engine?.removeFiles()
    }

    /// The window is gone: the run ends and its folders go, now and not when the last
    /// view lets go of the session.
    func end() {
        engine?.stop()
        engine?.removeFiles()
    }

    /// Whether a change is one the tests take: code that serves, code both sides use, or a test.
    static func claims(_ change: AgentChange, in context: AgentPaneContext) -> Bool {
        guard let relative = change.relative(to: context.directory) else { return false }
        return ChangeKind.of(relative, in: facts(context.directory.path)).runsTests
    }

    /// What a directory says about itself, read again at most every few seconds: the
    /// window asks for every write.
    private static var known: [String: (facts: ProjectFacts, at: Date)] = [:]
    static func facts(_ directory: String) -> ProjectFacts {
        if let found = known[directory], Date().timeIntervalSince(found.at) < 5 { return found.facts }
        let facts = ProjectFacts.read(directory)
        known[directory] = (facts, Date())
        return facts
    }

    func take(_ change: AgentChange, bring: Bool) {
        guard let relative = change.relative(to: URL(fileURLWithPath: directory)) else { return }
        let kind = ChangeKind.of(relative, in: Self.facts(directory))
        timeline.record(change: relative, kind: kind, at: change.at)
        if let from = change.from, change.kind == .renamed, let old = AgentChange(path: from, kind: .removed, agent: change.agent, pane: change.pane).relative(to: URL(fileURLWithPath: directory)) {
            engine?.changed([relative, old])
        } else {
            engine?.changed([relative])
        }
        if bring, kind.runsTests { context?.bring(.tests, because: change) }
        save()
    }

    /// What the agent says of itself, from the runtime's snapshot.
    func take(_ progress: AgentProgress?) {
        guard progress != self.progress else { return }
        self.progress = progress
        if let progress {
            timeline.record(progress)
            save()
        }
        sayStates()
    }

    func runAll() { engine?.runAll() }

    /// The engine says much while a run goes on: the view hears it at most 30 times a second.
    private func heard(_ state: TestEngineState) {
        pendingState = state
        guard !flushing else { return }
        flushing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
            guard let self else { return }
            self.flushing = false
            if let state = self.pendingState {
                self.pendingState = nil
                self.apply(state)
            }
        }
    }

    func apply(_ state: TestEngineState) {
        if tests != state { tests = state }
        for run in state.history where !recorded.contains(run.id) {
            recorded.insert(run.id)
            timeline.record(run)
            save()
        }
        sayStates()
    }

    private func save() {
        guard let file else { return }
        timeline.save(to: file)
    }

    private func sayStates() {
        context?.say(Self.testsState(tests), for: .tests)
        context?.say(Self.progressState(progress, timeline), for: .progress)
    }

    static func testsState(_ tests: TestEngineState) -> AgentPaneState {
        if let current = tests.current {
            let done = current.passed + current.failed
            return AgentPaneState(words: done > 0 ? "\(done) run" : "running", tone: .working)
        }
        if tests.due != nil { return AgentPaneState(words: "soon", tone: .working) }
        guard let last = tests.history.last(where: { $0.outcome != .cancelled }) else { return .none }
        switch last.outcome {
        case .passed: return AgentPaneState(words: "\(last.passed) passing", tone: .good)
        case .failed: return AgentPaneState(words: "\(last.failed) failing", tone: .bad)
        case .broken: return AgentPaneState(words: "did not run", tone: .bad)
        default: return .none
        }
    }

    static func progressState(_ progress: AgentProgress?, _ timeline: ProgressTimeline) -> AgentPaneState {
        guard let progress, progress.total > 0 else { return .none }
        return AgentPaneState(words: "\(progress.done) of \(progress.total)", tone: progress.done >= progress.total ? .good : .quiet)
    }
}

/// The sessions of the open windows, one for each agent's pane, and how the Tests and
/// Progress panes are registered with the window.
@MainActor
enum ProgressPanes {
    private static var sessions: [ObjectIdentifier: (context: WeakContext, session: ProgressSession)] = [:]
    private static var rows: AnyCancellable?
    /// Where timelines are kept between windows.
    static var place: URL? = Changes.ownPlace.deletingLastPathComponent()

    final class WeakContext {
        weak var value: AgentPaneContext?
        init(_ value: AgentPaneContext) { self.value = value }
    }

    /// The session of a window, made the first time a pane of it asks.
    static func session(for context: AgentPaneContext) -> ProgressSession {
        sessions = sessions.filter { $0.value.context.value != nil }
        if let found = sessions[ObjectIdentifier(context)] { return found.session }
        let session = ProgressSession(context: context, place: place)
        sessions[ObjectIdentifier(context)] = (WeakContext(context), session)
        if let row = lastRows.first(where: { $0.id == context.pane }) { session.take(row.progress) }
        return session
    }

    private static var lastRows: [AgentRow] = []

    /// An agent's window is gone, by its pane: its tests end and their folders go.
    static func ended(pane: String) {
        for (key, entry) in sessions where entry.context.value == nil || entry.context.value?.pane == pane {
            entry.session.end()
            sessions[key] = nil
        }
    }

    /// The app ends: every run ends with it.
    static func endAll() {
        for entry in sessions.values { entry.session.end() }
        sessions = [:]
    }

    /// Registers both panes, and has the store's rows give each session its agent's progress.
    static func register(store: SessionStore?) {
        AgentPanes.register(AgentPane(.tests, claims: { change, context in ProgressSession.claims(change, in: context) }) { context in
            TestsPane(session: session(for: context), jump: { context.jump(to: $0.file, line: $0.line) })
        })
        AgentPanes.register(AgentPane(.progress) { context in
            ProgressTimelinePane(session: session(for: context), jump: { context.jump(to: $0, line: nil) })
        })
        guard let store else { return }
        rows = store.$rows.sink { rows in
            lastRows = rows
            for (_, entry) in sessions {
                guard let pane = entry.context.value?.pane, let row = rows.first(where: { $0.id == pane }) else { continue }
                entry.session.take(row.progress)
            }
        }
    }
}
