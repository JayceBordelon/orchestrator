import Combine
import Foundation

/// A file an agent changed, as the agent's window hands it to its panes. The window's
/// seam (`Stage/AgentPanes.swift`) gives these, and a test can too.
public struct LiveChange: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case created, modified, deleted, renamed }

    public let path: URL
    public let kind: Kind
    public let agent: String?
    public let time: Date

    public init(path: URL, kind: Kind = .modified, agent: String? = nil, time: Date = Date()) {
        self.path = path
        self.kind = kind
        self.agent = agent
        self.time = time
    }
}

/// The live preview of one agent's folder: its stack, its dev server, where the preview
/// should be, and what it should mark. The Preview pane draws it and tells it where the
/// page is, and nothing in here knows a view.
@MainActor
public final class LiveSession: ObservableObject {
    /// What the pane shows.
    public enum Phase: Equatable, Sendable {
        /// The folder is being read.
        case reading
        /// Nothing to preview in this folder, in plain words.
        case nothing(String)
        case installing
        case starting
        case running(URL)
        case restarting(attempt: Int, seconds: Double)
        case failed(String)
        case stopped
    }

    /// A step the page is asked to take, once each (a new id each time).
    public struct Request: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case go(String)
            case reload
            /// Mark what changes in the page for a moment.
            case mark
        }

        public let id: Int
        public let kind: Kind
        public let change: LiveChange?
    }

    public let agent: String
    public let folder: URL
    @Published public private(set) var phase: Phase = .reading
    @Published public private(set) var stack: LiveStack?
    /// The newest step for the page.
    @Published public private(set) var request: Request?
    /// Counts the changes that should bring the preview forward.
    @Published public private(set) var front = 0
    /// What is wrong now: the build's problem first, then the page's.
    @Published public private(set) var problems: [LiveProblem] = []
    /// Where the page is (path, query and fragment), as the page says.
    @Published public private(set) var current: String?
    @Published public private(set) var tail: [String] = []

    public private(set) var server: DevServer?
    private var map: RouteMap?
    private var pageProblems: [LiveProblem] = []
    private var buildProblem: LiveProblem?
    private var watches: Set<AnyCancellable> = []
    private var requests = 0
    private let logFolder: URL
    private let environment: () -> [String: String]

    /// The most page problems kept at once.
    static let pageMost = 3

    public init(agent: String, folder: URL, logFolder: URL, environment: @escaping () -> [String: String]) {
        self.agent = agent
        self.folder = folder
        self.logFolder = logFolder
        self.environment = environment
    }

    /// The address of the app for the page, the file of a static page or the dev server.
    public var url: URL? {
        if case let .running(url) = phase { return url }
        return nil
    }

    public var logFile: URL? { server?.logFile }

    /// Reads the folder and starts its dev server. `near` is a file the agent changed,
    /// which picks the package in a monorepo.
    public func start(near: URL? = nil) {
        guard server == nil, stack == nil || phase == .stopped else { return }
        switch StackDetector.detect(folder, near: near) {
        case let .failure(miss):
            phase = .nothing(miss.words)
        case let .success(stack):
            self.stack = stack
            map = RouteMap(stack: stack)
            if stack.framework == .staticHTML {
                phase = .running(stack.root.appendingPathComponent("index.html"))
                return
            }
            let server = DevServer(stack: stack, logFile: logFolder.appendingPathComponent("\(Self.fileName(agent, stack.root)).log"), environment: environment)
            self.server = server
            server.$phase.sink { [weak self] in self?.serverPhase($0) }.store(in: &watches)
            server.$problem.sink { [weak self] in
                self?.buildProblem = $0
                self?.publishProblems()
            }.store(in: &watches)
            server.$tail.sink { [weak self] in self?.tail = $0 }.store(in: &watches)
            server.start()
        }
    }

    /// Ends the dev server: the window closed or the agent ended.
    public func stop() {
        server?.stop()
        server = nil
        watches.removeAll()
        phase = .stopped
    }

    /// Starts the dev server again, on a new port.
    public func restart() {
        if let server {
            server.restart()
        } else {
            stack = nil
            phase = .reading
            start()
        }
    }

    /// The page says where it is.
    public func pageIsAt(_ path: String) {
        if current != path { current = path }
    }

    /// The page threw or wrote an error to its console.
    public func pageSaid(_ problem: LiveProblem) {
        if pageProblems.contains(problem) { return }
        pageProblems.append(problem)
        if pageProblems.count > Self.pageMost { pageProblems.removeFirst(pageProblems.count - Self.pageMost) }
        publishProblems()
    }

    /// A new page was loaded: what the old one said is over.
    public func pageLoaded() {
        guard !pageProblems.isEmpty else { return }
        pageProblems = []
        publishProblems()
    }

    /// He dismissed what is said now. It comes back only if it is said again.
    public func dismissProblems() {
        pageProblems = []
        problems = []
    }

    public func reload() { ask(.reload, change: nil) }

    public func go(_ path: String) { ask(.go(path), change: nil) }

    /// An agent changed a file. A file the browser shows brings the preview forward,
    /// goes to its route where that can be told, and marks what changes in the page.
    @discardableResult
    public func take(_ change: LiveChange) -> LiveRoute {
        if stack == nil, server == nil, phase == .reading || isNothing { start(near: change.path) }
        guard let map else { return .none }
        let name = change.path.lastPathComponent
        if name.hasPrefix("routes.") || name.hasPrefix("router.") || name.hasPrefix("App.") { map.forget() }
        let route = change.kind == .deleted ? LiveRoute.none : map.route(for: change.path, current: current)
        guard route.isFrontend else { return route }
        front += 1
        // A runtime error may be what this change fixed: the page says it again if not.
        if !pageProblems.isEmpty {
            pageProblems = []
            publishProblems()
        }
        // Going to the route is the mark of its own: a new page would be outlined whole.
        if let target = route.target(from: current) {
            ask(.go(target), change: change)
        } else if stack?.framework == .staticHTML {
            ask(.reload, change: change)
        } else {
            ask(.mark, change: change)
        }
        return route
    }

    private var isNothing: Bool { if case .nothing = phase { true } else { false } }

    private func ask(_ kind: Request.Kind, change: LiveChange?) {
        requests += 1
        request = Request(id: requests, kind: kind, change: change)
    }

    private func serverPhase(_ phase: DevServer.Phase) {
        let next: Phase =
            switch phase {
            case .idle: .reading
            case .installing: .installing
            case .starting: .starting
            case let .running(url): .running(url)
            case let .restarting(attempt, seconds): .restarting(attempt: attempt, seconds: seconds)
            case let .failed(words): .failed(words)
            case .stopped: .stopped
            }
        if self.phase != next { self.phase = next }
    }

    private func publishProblems() {
        let next = (buildProblem.map { [$0] } ?? []) + pageProblems
        if next != problems { problems = next }
    }

    /// A file name for the log of an agent's server: its name and the app's folder.
    static func fileName(_ agent: String, _ root: URL) -> String {
        let safe = { (text: String) in String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }) }
        return "\(safe(agent))-\(safe(root.lastPathComponent))"
    }
}

/// The live sessions of the app, one for each agent and folder, so two windows on one
/// agent share one dev server, and quitting ends them all.
@MainActor
public final class LiveSessions {
    public static let shared = LiveSessions()
    private var sessions: [String: LiveSession] = [:]
    /// Where the logs of dev servers are kept. The app sets it beside the runtime.
    public var logFolder = FileManager.default.temporaryDirectory.appendingPathComponent("orchestrator-live")
    public var environment: () -> [String: String] = { ProcessInfo.processInfo.environment }

    public init() {}

    public func session(agent: String, folder: URL) -> LiveSession {
        let key = "\(agent)\u{0}\(folder.resolvingSymlinksInPath().path)"
        if let found = sessions[key] { return found }
        let made = LiveSession(agent: agent, folder: folder, logFolder: logFolder, environment: environment)
        sessions[key] = made
        return made
    }

    /// The agent ended: its servers end.
    public func end(agent: String) {
        for (key, session) in sessions where session.agent == agent {
            session.stop()
            sessions[key] = nil
        }
    }

    public func end(_ session: LiveSession) {
        session.stop()
        sessions = sessions.filter { $0.value !== session }
    }

    public func endAll() {
        for session in sessions.values { session.stop() }
        sessions = [:]
    }

    public var all: [LiveSession] { Array(sessions.values) }
}
