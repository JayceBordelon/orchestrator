import Foundation

/// An agent's development over time: each test run as a point (red to green), what the
/// agent said with `orchestrator progress` (its n of m and its assignments), and the files
/// it changed between two of its reports. Kept in a file beside the runs, so a window
/// that opens again shows the way the work came.
public struct ProgressTimeline: Equatable, Sendable, Codable {
    /// One finished run.
    public struct RunPoint: Identifiable, Equatable, Sendable, Codable {
        public var id: Int
        public var at: Date
        public var seconds: Double?
        public var passed: Int
        public var failed: Int
        public var skipped: Int
        public var outcome: TestRunRecord.Outcome
        public var trigger: [String]
        /// The names of the tests that failed, a few.
        public var failing: [String]

        public var total: Int { passed + failed + skipped }
        public var isGreen: Bool { outcome == .passed }
    }

    /// One report of the agent: n of m and what it does now.
    public struct Mark: Equatable, Sendable, Codable {
        public var at: Date
        public var done: Int
        public var total: Int
        public var now: String
    }

    /// One file the agent changed.
    public struct Touch: Equatable, Sendable, Codable {
        public var at: Date
        public var path: String
        public var kind: ChangeKind
    }

    /// The work between two reports of the agent.
    public struct Step: Identifiable, Equatable, Sendable {
        public var id: Int
        public var title: String
        public var done: Int
        public var total: Int
        public var start: Date
        /// Nil for the step it is in now.
        public var end: Date?
        /// Each file once, in the order it was first changed in the step.
        public var files: [Touch]
        public var runs: [RunPoint]
    }

    public var runs: [RunPoint] = []
    public var marks: [Mark] = []
    public var touches: [Touch] = []
    public var assignments: [AgentProgress.Assignment] = []

    static let mostRuns = 300
    static let mostTouches = 3000

    public init() {}

    /// A run that ended. A cancelled run says nothing of the code and is left out.
    public mutating func record(_ run: TestRunRecord) {
        guard run.outcome != .running, run.outcome != .cancelled, let ended = run.ended else { return }
        guard run.outcome != .empty || !run.tests.isEmpty else { return }
        let point = RunPoint(
            id: run.id, at: ended, seconds: run.seconds, passed: run.passed, failed: run.failed, skipped: run.skipped, outcome: run.outcome,
            trigger: run.trigger, failing: Array((run.tests.filter { $0.state == .failed }.map(\.name) + run.problems.map { $0.file ?? $0.failure.summary }).prefix(5)))
        if let index = runs.firstIndex(where: { $0.id == point.id && abs($0.at.timeIntervalSince(point.at)) < 1 }) {
            runs[index] = point
        } else {
            runs.append(point)
        }
        if runs.count > Self.mostRuns { runs.removeFirst(runs.count - Self.mostRuns) }
    }

    /// What the agent says of itself. The same report again is not a new mark.
    public mutating func record(_ progress: AgentProgress, at: Date? = nil) {
        let when = at ?? (progress.atMs > 0 ? Date(timeIntervalSince1970: Double(progress.atMs) / 1000) : Date())
        if !progress.assignments.isEmpty || progress.total == 0 { assignments = progress.assignments }
        guard progress.total > 0 else { return }
        if let last = marks.last, last.done == progress.done, last.total == progress.total, last.now == progress.now { return }
        marks.append(Mark(at: when, done: progress.done, total: progress.total, now: progress.now))
    }

    public mutating func record(change path: String, kind: ChangeKind, at: Date) {
        if let last = touches.last, last.path == path, at.timeIntervalSince(last.at) < 1 { return }
        touches.append(Touch(at: at, path: path, kind: kind))
        if touches.count > Self.mostTouches { touches.removeFirst(touches.count - Self.mostTouches) }
    }

    /// The agent's steps, oldest first. What came before its first report is a step of
    /// its own when anything happened there.
    public var steps: [Step] {
        var steps: [Step] = []
        let first = marks.first?.at ?? .distantFuture
        let before = touches.filter { $0.at < first }
        let runsBefore = runs.filter { $0.at < first }
        if !before.isEmpty || !runsBefore.isEmpty {
            let start = min(before.first?.at ?? .distantFuture, runsBefore.first?.at ?? .distantFuture)
            steps.append(Step(id: 0, title: "Getting started", done: 0, total: marks.first?.total ?? 0, start: start, end: marks.first?.at, files: unique(before), runs: runsBefore))
        }
        for (index, mark) in marks.enumerated() {
            let end = index + 1 < marks.count ? marks[index + 1].at : nil
            let inside: (Date) -> Bool = { time in time >= mark.at && (end.map { time < $0 } ?? true) }
            steps.append(Step(
                id: index + 1, title: mark.now.isEmpty ? "Step \(mark.done + 1)" : mark.now, done: mark.done, total: mark.total, start: mark.at, end: end,
                files: unique(touches.filter { inside($0.at) }), runs: runs.filter { inside($0.at) }))
        }
        return steps
    }

    func unique(_ list: [Touch]) -> [Touch] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.path).inserted }
    }

    /// The agent's last report.
    public var latest: Mark? { marks.last }

    /// One sentence for the way the tests went, as "Red at 10:02, green since 10:14".
    public var story: String? {
        guard let last = runs.last else { return nil }
        let firstRed = runs.firstIndex { !$0.isGreen }
        if last.isGreen {
            if let firstRed, let greenSince = runs[firstRed...].firstIndex(where: \.isGreen) {
                let fixes = runs[firstRed..<greenSince].count
                return "Green after \(fixes) red \(fixes == 1 ? "run" : "runs")"
            }
            return runs.count == 1 ? "Green on the first run" : "Green in all \(runs.count) runs"
        }
        let reds = runs.reversed().prefix { !$0.isGreen }.count
        return reds == 1 ? "Red in the last run" : "Red in the last \(reds) runs"
    }

    // MARK: Keeping

    public func save(to file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    public static func load(from file: URL) -> ProgressTimeline? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(ProgressTimeline.self, from: data)
    }

    /// Where the timeline of an agent's directory is kept: beside the app's own files,
    /// by a name made of the directory, so a worktree keeps its own.
    public static func file(for directory: String, agent: String, in place: URL) -> URL {
        let key = (directory + "\u{1F}" + agent).utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let safe = String(agent.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }.prefix(40))
        return place.appendingPathComponent("progress").appendingPathComponent("\(safe)-\(String(key, radix: 36)).json")
    }
}
