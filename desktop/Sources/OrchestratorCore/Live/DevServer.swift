import Combine
import Darwin
import Foundation

/// The dev server of one agent's folder: it installs what is missing, starts on a port
/// of its own, waits until the port answers, keeps the log, starts again after a crash
/// (waiting longer each time) and ends with the window or the agent.
///
/// It is a child of the app, not a pane of the runtime: the preview is what needs it,
/// the app knows the port it chose, and the group ends with the app even after a crash
/// (`ChildProcess`). Its log is a file the orchestrator and agents can read.
@MainActor
public final class DevServer: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case idle
        case installing
        case starting
        case running(URL)
        /// It ended by itself and starts again in `seconds`.
        case restarting(attempt: Int, seconds: Double)
        /// It can not run, in plain words.
        case failed(String)
        case stopped

        public var url: URL? { if case let .running(url) = self { url } else { nil } }
    }

    public let stack: LiveStack
    /// Where the log is kept, one file for this server.
    public let logFile: URL
    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var problem: LiveProblem?
    /// The last lines of the log, cleaned.
    @Published public private(set) var tail: [String] = []
    public private(set) var port: Int?
    public private(set) var command: DevCommand?

    /// How many crashes in a row it starts again after, and the most it waits between.
    public nonisolated(unsafe) static var attemptsMost = 5
    public nonisolated(unsafe) static var backoffMost = 16.0
    /// How long the port may take to answer, and how long a server must run to count as well.
    public nonisolated(unsafe) static var startLimit = 120.0
    public nonisolated(unsafe) static var healthy = 30.0

    private let environment: () -> [String: String]
    private var child: ChildProcess?
    private var output: ServerOutput
    private var attempts = 0
    private var startedAt = Date()
    private var generation = 0
    private var log: FileHandle?
    private var waiting: Task<Void, Never>?

    public init(stack: LiveStack, logFile: URL, environment: @escaping () -> [String: String]) {
        self.stack = stack
        self.logFile = logFile
        self.environment = environment
        output = ServerOutput(root: stack.root)
    }

    /// Starts it, installing first where node_modules is missing.
    public func start() {
        guard child == nil else { return }
        switch phase {
        case .running, .starting, .installing: return
        default: break
        }
        openLog()
        Self.reapStale(pidFile)
        attempts = 0
        if !stack.isInstalled && !FileManager.default.fileExists(atPath: stack.root.appendingPathComponent("node_modules").path) {
            install()
        } else {
            launch()
        }
    }

    /// Ends it and everything it started. It does not start again by itself.
    public func stop() {
        generation += 1
        waiting?.cancel()
        waiting = nil
        child?.stop()
        child = nil
        try? FileManager.default.removeItem(at: pidFile)
        phase = .stopped
        write("[orchestrator] stopped\n")
    }

    /// Ends it and starts it again at once, on a new port.
    public func restart() {
        stop()
        phase = .idle
        start()
    }

    // MARK: Steps

    /// Shows a server that is not ours (the agent's own). It is not ended by us.
    private func borrow(_ url: URL) {
        write("[orchestrator] the agent's own dev server runs at \(url.absoluteString), the preview shows it\n")
        borrowed = url
        phase = .running(url)
    }

    /// The address of the agent's own server where the preview shows that one.
    public private(set) var borrowed: URL?

    private func install() {
        guard case let .success(env) = NodeVersion.environment(for: stack, environment()) else {
            if case let .failure(miss) = NodeVersion.environment(for: stack, environment()) { phase = .failed(miss.words) }
            return
        }
        switch DevCommand.install(stack, environment: env) {
        case let .failure(miss):
            phase = .failed(miss.words)
        case let .success(command):
            phase = .installing
            write("$ \(([command.executable] + command.arguments).joined(separator: " "))  (in \(command.directory.path))\n")
            let mine = generation
            run(command, generation: mine) { [weak self] code in
                guard let self, self.generation == mine else { return }
                self.child = nil
                if code == 0 {
                    self.launch()
                } else {
                    self.phase = .failed("Installing the packages failed (exit \(code)). The log says why.")
                }
            }
        }
    }

    private func launch() {
        guard let port = FreePort.pick() else {
            phase = .failed("No free port was found on this Mac.")
            return
        }
        self.port = port
        // The agent's own Vite server of this checkout is shown rather than a second one.
        if let url = ViteLock.running(in: [stack.root, stack.installRoot]) {
            borrow(url)
            return
        }
        let env: [String: String]
        switch NodeVersion.environment(for: stack, environment()) {
        case let .failure(miss):
            phase = .failed(miss.words)
            return
        case let .success(found): env = found
        }
        switch DevCommand.make(stack, port: port, environment: env) {
        case let .failure(miss):
            phase = .failed(miss.words)
        case let .success(command):
            self.command = command
            phase = .starting
            startedAt = Date()
            output.restart()
            write("$ \(([command.executable] + command.arguments).joined(separator: " "))  (port \(port))\n")
            let mine = generation
            run(command, generation: mine) { [weak self] code in self?.ended(code, generation: mine) }
            if let child { writePid(child.pid) }
            waitForPort(port, url: command.url, generation: mine)
        }
    }

    private func run(_ command: DevCommand, generation mine: Int, exit: @escaping @MainActor (Int32) -> Void) {
        let started = ChildProcess.start(
            command,
            onOutput: { [weak self] data in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == mine else { return }
                    self.took(data)
                }
            },
            onExit: { code in Task { @MainActor in exit(code) } })
        switch started {
        case let .success(child): self.child = child
        case let .failure(error): phase = .failed("The dev server did not start (\(error)).")
        }
    }

    private func took(_ data: Data) {
        log?.write(data)
        if output.take(data) { problem = output.problem }
        let lines = output.tail
        if lines.count != tail.count || lines.last != tail.last { tail = lines }
    }

    private func waitForPort(_ port: Int, url: URL, generation mine: Int) {
        waiting?.cancel()
        let limit = Self.startLimit
        waiting = Task { [weak self] in
            let began = Date()
            while !Task.isCancelled, Date().timeIntervalSince(began) < limit {
                let answers = await Task.detached { FreePort.answers(port) }.value
                guard let self, self.generation == mine else { return }
                if answers {
                    if case .starting = self.phase { self.phase = .running(url) }
                    self.write("[orchestrator] answers on \(url.absoluteString)\n")
                    return
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard let self, self.generation == mine, case .starting = self.phase else { return }
            self.phase = .failed("The dev server did not answer within \(Int(limit)) seconds.")
            self.child?.stop()
        }
    }

    private func ended(_ code: Int32, generation mine: Int) {
        guard generation == mine else { return }
        child = nil
        waiting?.cancel()
        try? FileManager.default.removeItem(at: pidFile)
        write("[orchestrator] ended with \(code)\n")
        // Vite said another server of this checkout runs: that one is shown.
        if let other = output.otherServer {
            borrow(other)
            return
        }
        // A port taken between choosing and binding: a new port at once, no crash counted.
        if output.portTaken, Date().timeIntervalSince(startedAt) < 15 {
            launch()
            return
        }
        if Date().timeIntervalSince(startedAt) > Self.healthy { attempts = 0 }
        attempts += 1
        guard attempts <= Self.attemptsMost else {
            let last = output.problem?.title ?? tail.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "exit \(code)"
            phase = .failed("The dev server keeps stopping: \(last)")
            return
        }
        let seconds = min(pow(2, Double(attempts - 1)), Self.backoffMost)
        phase = .restarting(attempt: attempts, seconds: seconds)
        let next = generation
        waiting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.generation == next else { return }
            self.launch()
        }
    }

    // MARK: Log and the pid left behind

    private var pidFile: URL { logFile.deletingPathExtension().appendingPathExtension("pid") }

    private func openLog() {
        guard log == nil else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        // One log for each run, the one before kept beside it.
        if fm.fileExists(atPath: logFile.path) {
            let old = logFile.deletingPathExtension().appendingPathExtension("1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: logFile, to: old)
        }
        fm.createFile(atPath: logFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        log = try? FileHandle(forWritingTo: logFile)
        _ = try? log?.seekToEnd()
    }

    private func write(_ text: String) {
        log?.write(Data(text.utf8))
        output.take(text)
        tail = output.tail
    }

    /// The group and the start time of its leader, so a pid used again later is not ended.
    private func writePid(_ pid: pid_t) {
        let start = Self.startTime(pid) ?? 0
        try? "\(pid) \(start)\n".write(to: pidFile, atomically: true, encoding: .utf8)
    }

    /// A server left by an app that crashed is ended, if it still is the same process.
    static func reapStale(_ file: URL) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let words = text.split(whereSeparator: \.isWhitespace).compactMap { Int64($0) }
        try? FileManager.default.removeItem(at: file)
        guard words.count == 2, words[0] > 1, let start = startTime(pid_t(words[0])), start == words[1] else { return }
        kill(-pid_t(words[0]), SIGTERM)
    }

    static func startTime(_ pid: pid_t) -> Int64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int64(info.pbi_start_tvsec)
    }

    deinit {
        child?.stop(grace: 1)
    }
}
