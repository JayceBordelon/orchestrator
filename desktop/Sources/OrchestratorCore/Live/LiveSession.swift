import Combine
import Foundation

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
        public let change: AgentChange?
        /// Words the change put into the page, so the mark finds them also after a reload.
        public var hints: [String] = []
    }

    public let agent: String
    public let folder: URL
    @Published public internal(set) var phase: Phase = .reading
    @Published public private(set) var stack: LiveStack?
    /// The newest step for the page.
    @Published public private(set) var request: Request?
    /// Counts the changes that should bring the preview forward.
    @Published public private(set) var front = 0
    /// What is wrong now: the build's problem first, then the page's.
    @Published public private(set) var problems: [LiveProblem] = []
    /// Where the page is (path, query and fragment), as the page says.
    @Published public private(set) var current: String?
    @Published public internal(set) var tail: [String] = []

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

    /// Reads the folder: its stack and routes, and starts nothing. Nil where there is
    /// nothing to preview.
    @discardableResult
    public func prepare(near: URL? = nil) -> LiveStack? {
        if let stack { return stack }
        switch StackDetector.detect(folder, near: near) {
        case let .failure(miss):
            phase = .nothing(miss.words)
            return nil
        case let .success(stack):
            self.stack = stack
            map = RouteMap(stack: stack)
            return stack
        }
    }

    /// Reads the folder and starts its dev server. `near` is a file the agent changed,
    /// which picks the package in a monorepo.
    public func start(near: URL? = nil) {
        guard server == nil else { return }
        if phase == .stopped {
            stack = nil
            map = nil
        }
        guard let stack = prepare(near: near) else { return }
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
        // While the server starts: the files as they are before the agent's next write.
        map?.graph.warm()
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

    /// Whether a change is the preview's to show: a file of the app the browser shows.
    /// Asks nothing of the page and starts nothing.
    public func claims(_ change: AgentChange) -> Bool {
        prepare()
        guard change.kind != .removed, let map else { return false }
        return map.route(for: URL(fileURLWithPath: change.path), current: current).isFrontend
    }

    /// An agent changed a file. A file the browser shows brings the preview forward,
    /// goes to its route where that can be told, and marks what changes in the page.
    @discardableResult
    public func take(_ change: AgentChange) -> LiveRoute {
        let file = URL(fileURLWithPath: change.path)
        if server == nil, phase == .reading || isNothing { start(near: file) }
        guard let map else { return .none }
        let name = file.lastPathComponent
        if name.hasPrefix("routes.") || name.hasPrefix("router.") || name.hasPrefix("App.") { map.forget() }
        let before = map.graph.text(of: file)
        let route = change.kind == .removed ? LiveRoute.none : map.route(for: file, current: current)
        let after = map.graph.text(of: file)
        let hints = before.flatMap { old in after.map { ChangeHints.words(old: old, new: $0) } } ?? []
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
            ask(.mark, change: change, hints: hints)
        }
        return route
    }

    private var isNothing: Bool { if case .nothing = phase { true } else { false } }

    private func ask(_ kind: Request.Kind, change: AgentChange?, hints: [String] = []) {
        requests += 1
        request = Request(id: requests, kind: kind, change: change, hints: hints)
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
        // The page often says the build error again (Next's overlay, Vite's client): once is enough.
        let page = pageProblems.filter { problem in
            guard let build = buildProblem else { return true }
            return !(build.file.map { file in problem.detail.contains(file) || problem.file == file } ?? false)
        }
        let next = (buildProblem.map { [$0] } ?? []) + page
        if next != problems { problems = next }
    }

    /// A file name for the log of an agent's server: its name and the app's folder.
    static func fileName(_ agent: String, _ root: URL) -> String {
        let safe = { (text: String) in String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }) }
        return "\(safe(agent))-\(safe(root.lastPathComponent))"
    }
}

/// The words a change of a component put on the page: the text of JSX and the strings
/// of its new lines that were not there before. The page outlines what shows them.
public enum ChangeHints {
    public static let most = 6

    public static func words(old: String, new: String) -> [String] {
        let added = LineDiff.edits(from: old, to: new).edits.flatMap(\.lines).joined(separator: "\n")
        guard !added.isEmpty else { return [] }
        let patterns = [#">([^<>{}\n]+)<"#, #">\s*([^<>{}\n]+?)\s*$"#, #"^\s*([^<>{}=;()\n]+?)\s*<"#, #""([^"\n]{3,80})""#, #"'([^'\n]{3,80})'"#, #"`([^`$\n]{3,80})`"#]
        var found: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            for match in regex.matches(in: added, range: NSRange(added.startIndex..., in: added)) {
                guard let range = Range(match.range(at: 1), in: added) else { continue }
                let phrase = added[range].trimmingCharacters(in: .whitespaces)
                // Words a person reads: letters, a space or more than a few letters, not a
                // path, a class list of one word each or code that was there before.
                guard phrase.count >= 3, phrase.count <= 80, phrase.contains(where: \.isLetter), !phrase.contains("/"), !phrase.hasPrefix("."),
                    !old.contains(phrase), !found.contains(phrase)
                else { continue }
                if !phrase.contains(" "), phrase.count < 4 || phrase.contains("-") || phrase.contains(":") { continue }
                // A class list: lowercase words, one of them with a dash or colon.
                let words = phrase.split(separator: " ")
                if words.allSatisfy({ $0 == $0.lowercased() }), words.contains(where: { $0.contains("-") || $0.contains(":") }) { continue }
                found.append(phrase)
            }
        }
        return Array(found.sorted { $0.count > $1.count }.prefix(most))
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
