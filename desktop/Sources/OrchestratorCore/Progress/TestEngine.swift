import Foundation

/// One run of the tests for a change: its steps, each test as it stands, and the end.
public struct TestRunRecord: Identifiable, Equatable, Sendable, Codable {
    public enum Outcome: String, Codable, Sendable { case running, passed, failed, cancelled, broken, empty }

    public struct Step: Equatable, Sendable, Codable {
        public enum State: String, Codable, Sendable { case waiting, running, passed, failed, cancelled, broken }
        public var runner: TestRunner.Kind
        public var role: TestRunner.Role
        public var reason: String
        public var command: String
        public var state: State
        public var seconds: Double?
        /// Why it could not run, or the last lines it printed when it failed without a result.
        public var note: String?
    }

    public struct Problem: Equatable, Hashable, Sendable, Codable {
        public var file: String?
        public var failure: TestFailure
    }

    public var id: Int
    public var started: Date
    public var ended: Date?
    /// The changed files it runs for, relative to the directory. Empty when asked for by hand.
    public var trigger: [String]
    public var steps: [Step]
    public var tests: [TestCase]
    public var problems: [Problem]
    public var outcome: Outcome
    /// Why it was cancelled.
    public var note: String?

    public var passed: Int { tests.filter { $0.state == .passed }.count }
    public var failed: Int { tests.filter { $0.state == .failed }.count + problems.count }
    public var skipped: Int { tests.filter { $0.state == .skipped }.count }
    public var running: Int { tests.filter { $0.state == .running }.count }
    public var seconds: Double? { ended.map { $0.timeIntervalSince(started) } }

    /// The tests by file, in the order they first showed.
    public var files: [(file: String, tests: [TestCase])] {
        var order: [String] = []
        var groups: [String: [TestCase]] = [:]
        for test in tests {
            if groups[test.file] == nil { order.append(test.file) }
            groups[test.file, default: []].append(test)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    mutating func take(_ event: RunEvent) {
        switch event {
        case .begin(let test):
            // What began around it was a describe block, not a test (node:test says so late).
            tests.removeAll { $0.state == .running && $0.file == test.file && $0.title.count < test.title.count && Array(test.title.prefix($0.title.count)) == $0.title }
            if let index = tests.firstIndex(where: { $0.id == test.id }) {
                tests[index].state = .running
            } else {
                tests.append(test)
            }
        case .end(var test):
            if let index = tests.firstIndex(where: { $0.id == test.id }) {
                if test.line == nil { test.line = tests[index].line }
                tests[index] = test
            } else {
                tests.append(test)
            }
        case .problem(let file, let failure):
            let problem = Problem(file: file, failure: failure)
            if !problems.contains(problem) { problems.append(problem) }
        }
    }
}

/// Where in its file a test is, when the runner did not say: the line that names it.
enum TestLines {
    static func line(of test: TestCase, root: String) -> Int? {
        guard let name = test.title.last, !name.isEmpty,
            let text = try? String(contentsOfFile: (root as NSString).appendingPathComponent(test.file), encoding: .utf8)
        else { return nil }
        let needles = ["'\(name)'", "\"\(name)\"", "`\(name)`", "def \(name)(", "func \(name)(", "fn \(name)("]
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where needles.contains(where: { line.contains($0) }) {
            return number + 1
        }
        return nil
    }
}

/// What the engine of a directory knows, for a view.
public struct TestEngineState: Equatable, Sendable {
    public var runners: [TestRunner] = []
    public var current: TestRunRecord?
    /// Finished runs, oldest first.
    public var history: [TestRunRecord] = []
    /// Changed files that wait for the agent to settle.
    public var pending: [String] = []
    /// When the pending files will run, if nothing else changes.
    public var due: Date?

    /// The run to show: the one that runs, else the last one.
    public var shown: TestRunRecord? { current ?? history.last }

    public init() {}
}

/// Runs the tests of one directory for the changes of its agent: it waits until a burst
/// of writes settles, runs the related tests, then the end to end tests, one run at a
/// time. A change while a young run goes on cancels it and runs again with both
/// changes. A run that is far along finishes, and the change runs after it.
public final class TestEngine: @unchecked Sendable {
    public let directory: String
    public let agent: String
    /// Quiet seconds after the last write before a run starts.
    public var settle: Double
    /// A run younger than this is cancelled by a newer change, an older one finishes.
    public var patience: Double
    /// Where runs keep their reporters, logs and databases.
    public let place: URL

    private let queue: DispatchQueue
    /// Where the runs themselves wait for their programs, one at a time.
    private let work: DispatchQueue
    private var wantsAll = false
    private let onState: @Sendable (TestEngineState) -> Void
    private var state = TestEngineState()
    private var facts: ProjectFacts
    private var timer: DispatchWorkItem?
    private var process: TestProcess?
    private var cancelled = false
    private var queued: [String] = []
    private var sequence = 0
    private var environment: [String: String]?
    private let givenEnvironment: [String: String]?
    private var stopped = false

    public init(
        directory: String, agent: String, settle: Double = 2.0, patience: Double = 12, place: URL? = nil, environment: [String: String]? = nil,
        onState: @escaping @Sendable (TestEngineState) -> Void
    ) {
        self.directory = (directory as NSString).standardizingPath
        self.agent = agent
        self.settle = settle
        self.patience = patience
        let safe = agent.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
        // A short path: a run's TMPDIR holds Unix sockets (tsx makes one), whose paths
        // may not be longer than 104 bytes, and the user's own temporary folder is deep.
        self.place = place ?? URL(fileURLWithPath: "/tmp").appendingPathComponent("orch-tests-\(String(safe.prefix(16)))-\(UUID().uuidString.prefix(6))")
        self.queue = DispatchQueue(label: "orchestrator.tests.\(agent)", qos: .utility)
        self.work = DispatchQueue(label: "orchestrator.tests.\(agent).run", qos: .utility)
        self.onState = onState
        self.givenEnvironment = environment
        facts = ProjectFacts.read(self.directory)
        state.runners = TestRunner.detect(facts)
        queue.async { self.publish() }
    }

    /// Files the agent wrote, absolute or relative to the directory.
    public func changed(_ paths: [String]) {
        queue.async { [self] in
            guard !stopped else { return }
            let relative = paths.map(relativePath).filter { !$0.isEmpty && !$0.hasPrefix("/") }
            if relative.contains(where: { ChangeKind.of($0, in: facts) == .config }) {
                facts = ProjectFacts.read(directory)
                state.runners = TestRunner.detect(facts)
            }
            let wanted = relative.filter { ChangeKind.of($0, in: facts).runsTests }
            guard !wanted.isEmpty else {
                publish()
                return
            }
            for path in wanted where !state.pending.contains(path) { state.pending.append(path) }
            arm()
        }
    }

    /// Runs every test of the directory now, as a person asked.
    public func runAll() {
        queue.async { [self] in
            guard !stopped else { return }
            if state.current != nil {
                cancelled = true
                process?.stop()
                state.current?.note = "Every test was asked for."
                wantsAll = true
                return publish()
            }
            start(trigger: [], everything: true)
        }
    }

    /// Cancels what runs and runs no more.
    public func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            cancelled = true
            process?.stop()
        }
    }

    /// Takes away the run folders when the engine goes.
    public func removeFiles() {
        try? FileManager.default.removeItem(at: place)
    }

    private func relativePath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return RunReader(root: directory, base: "", runner: .vitest).relative(path)
    }

    private func arm() {
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.settled() }
        timer = item
        state.due = Date().addingTimeInterval(settle)
        publish()
        queue.asyncAfter(deadline: .now() + settle, execute: item)
    }

    private func settled() {
        let pending = state.pending
        state.pending = []
        state.due = nil
        guard !pending.isEmpty else { return publish() }
        if var current = state.current {
            if Date().timeIntervalSince(current.started) < patience {
                // Its results would be of code that is gone: run again with both.
                cancelled = true
                process?.stop()
                current.note = "A newer change came."
                queued = Array(Set(current.trigger + pending)).sorted()
            } else {
                queued = Array(Set(queued + pending)).sorted()
            }
            state.current = current
            publish()
            return
        }
        start(trigger: pending, everything: false)
    }

    private func start(trigger: [String], everything: Bool) {
        let steps: [RunStep]
        if everything {
            steps = state.runners.map { RunStep(runner: $0, scope: .all, reason: $0.role == .e2e ? "The end to end suite" : "All tests") }
        } else {
            steps = TestPlanner.plan(changed: trigger, facts: facts, runners: state.runners)
        }
        sequence += 1
        var record = TestRunRecord(
            id: sequence, started: Date(), trigger: trigger,
            steps: steps.map { .init(runner: $0.runner.kind, role: $0.runner.role, reason: $0.reason, command: "", state: .waiting) },
            tests: [], problems: [], outcome: steps.isEmpty ? .empty : .running)
        guard !steps.isEmpty else {
            record.ended = Date()
            record.note = state.runners.isEmpty ? "No test runner was found here." : "No tests cover these files."
            state.history.append(record)
            return publish()
        }
        cancelled = false
        state.current = record
        publish()
        let folder = place.appendingPathComponent("run-\(sequence)")
        let given = givenEnvironment
        work.async { [self] in
            let environment = queue.sync { self.environment } ?? given ?? ServerLauncher.loginEnvironment(base: ProcessInfo.processInfo.environment)
            queue.sync { self.environment = environment }
            run(steps, folder: folder, environment: environment)
            queue.sync { self.ended() }
        }
    }

    /// On the work queue: each step's program, one after the other.
    private func run(_ steps: [RunStep], folder: URL, environment: [String: String]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, step) in steps.enumerated() {
            guard !queue.sync(execute: { cancelled }) else { break }
            let stepFolder = folder.appendingPathComponent("\(index + 1)-\(step.runner.kind.rawValue)")
            try? FileManager.default.createDirectory(at: stepFolder, withIntermediateDirectories: true)
            let events = stepFolder.appendingPathComponent("events.ndjson")
            let command: TestCommand
            do {
                command = try TestCommand.make(step, root: directory, folder: stepFolder, events: events, port: Isolation.freePort())
            } catch {
                queue.sync {
                    update { record in
                        record.steps[index].state = .broken
                        record.steps[index].note = "Its reporter could not be written: \(error.localizedDescription)"
                    }
                }
                continue
            }
            let began = Date()
            let reader = RunReader(root: directory, base: step.runner.path, runner: step.runner.kind)
            let process = TestProcess(command: command, events: events, log: stepFolder.appendingPathComponent("output.log"), reader: reader)
            let goes: Bool = queue.sync {
                guard !cancelled else { return false }
                self.process = process
                update { record in
                    record.steps[index].state = .running
                    record.steps[index].command = command.line
                }
                return true
            }
            guard goes else { break }
            var tail: [String] = []
            var lastPublish = Date.distantPast
            let root = directory
            let result = process.run(environment: environment) { event in
                var event = event
                if case .end(var test) = event, test.line == nil {
                    test.line = TestLines.line(of: test, root: root)
                    event = .end(test)
                } else if case .begin(var test) = event, test.line == nil {
                    test.line = TestLines.line(of: test, root: root)
                    event = .begin(test)
                }
                let now = Date()
                let loud = now.timeIntervalSince(lastPublish) > 0.05
                if loud { lastPublish = now }
                self.queue.sync {
                    self.state.current?.take(event)
                    if loud { self.publish() }
                }
            } onOutput: { line in
                let clean = RunnerText.text(line).trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { return }
                tail.append(clean)
                if tail.count > 40 { tail.removeFirst(tail.count - 40) }
            }
            let seconds = Date().timeIntervalSince(began)
            queue.sync {
                self.process = nil
                let cancelled = self.cancelled
                update { record in
                    record.steps[index].seconds = seconds
                    // A test still running when its runner ended did not finish.
                    for test in record.tests.indices where record.tests[test].state == .running && record.tests[test].runner == step.runner.kind {
                        record.tests[test].state = cancelled ? .skipped : .failed
                        if !cancelled { record.tests[test].failure = TestFailure(summary: "The runner ended before this test did.") }
                    }
                    let mine = record.tests.filter { $0.runner == step.runner.kind }
                    if cancelled {
                        record.steps[index].state = .cancelled
                    } else if let why = result.why {
                        record.steps[index].state = .broken
                        record.steps[index].note = why
                    } else if result.status == 0 {
                        record.steps[index].state = .passed
                    } else if mine.contains(where: { $0.state == .failed }) || !record.problems.isEmpty {
                        record.steps[index].state = .failed
                    } else {
                        record.steps[index].state = .broken
                        record.steps[index].note = "It ended with status \(result.status ?? -1) and no result.\n" + tail.suffix(12).joined(separator: "\n")
                    }
                }
            }
        }
    }

    /// On the queue, when a run's programs are done.
    private func ended() {
        guard var done = state.current else { return }
        done.ended = Date()
        if cancelled {
            done.outcome = .cancelled
            for index in done.steps.indices where done.steps[index].state == .waiting { done.steps[index].state = .cancelled }
        } else if done.failed > 0 || done.steps.contains(where: { $0.state == .failed }) {
            done.outcome = .failed
        } else if done.steps.contains(where: { $0.state == .broken }) {
            done.outcome = .broken
        } else {
            done.outcome = done.tests.isEmpty ? .empty : .passed
        }
        finish(done)
    }

    private func finish(_ record: TestRunRecord) {
        state.current = nil
        state.history.append(record)
        if state.history.count > 200 { state.history.removeFirst(state.history.count - 200) }
        publish()
        guard !stopped else { return }
        if wantsAll {
            wantsAll = false
            queued = []
            start(trigger: [], everything: true)
        } else if !queued.isEmpty {
            let next = queued
            queued = []
            start(trigger: next, everything: false)
        }
    }

    private func update(_ change: (inout TestRunRecord) -> Void) {
        guard var record = state.current else { return }
        change(&record)
        state.current = record
        publish()
    }

    private func publish() {
        let snapshot = state
        onState(snapshot)
    }
}
