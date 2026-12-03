import Foundation

/// An agent said it edited a file: the runtime's `edited` entry of its journal.
public struct EditReport: Equatable, Sendable {
    public var seq: UInt64
    public var pane: String
    /// The file, by its one canonical name.
    public var path: String
    public var at: Date

    public init(seq: UInt64, pane: String, path: String, at: Date) {
        self.seq = seq
        self.pane = pane
        self.path = path
        self.at = at
    }

    /// Nil for an entry that is no `edited` one, or names no absolute path.
    public init?(_ entry: JournalEntry) {
        guard entry.kind == .edited, let path = entry.text, path.hasPrefix("/"), !entry.paneID.isEmpty else { return nil }
        self.init(seq: entry.seq, pane: entry.paneID, path: PathKey.canonical(path), at: Date(timeIntervalSince1970: Double(entry.atMs) / 1000))
    }
}

/// Joins a change of a file on disk to the agent that said it edited that file. A
/// change with no report within the window was not made by an agent of this runtime:
/// it is the person in another app, a formatter, or git.
public struct Attributor: Sendable {
    /// A report and a change belong together when they are this close in time.
    public static let window = 2.0
    /// A change that no report has claimed yet, kept until the window is over.
    public struct Change: Equatable, Sendable {
        public var id: Int
        public var path: String
        public var at: Date
    }

    /// A change that got its writer after it was seen.
    public struct Claim: Equatable, Sendable {
        public var change: Int
        public var path: String
        public var pane: String
    }

    private var reports: [EditReport] = []
    private var used: Set<UInt64> = []
    private var waiting: [Change] = []
    private var nextChange = 1

    public init() {}

    /// A file changed on disk. The pane that wrote it, where a report says so already.
    /// The change's number comes back with a later claim where none does yet.
    public mutating func changed(_ path: String, at: Date) -> (id: Int, pane: String?) {
        let path = PathKey.canonical(path)
        let id = nextChange
        nextChange += 1
        prune(now: at)
        if let report = best(for: path, at: at) {
            used.insert(report.seq)
            return (id, report.pane)
        }
        waiting.append(Change(id: id, path: path, at: at))
        return (id, nil)
    }

    /// New entries of the journal. The changes seen before them that they claim.
    public mutating func take(_ entries: [JournalEntry]) -> [Claim] {
        var claims: [Claim] = []
        for report in entries.compactMap(EditReport.init) where !reports.contains(where: { $0.seq == report.seq }) {
            reports.append(report)
            // The change closest in time that waits for a writer.
            let fits = waiting.filter { $0.path == report.path && abs($0.at.timeIntervalSince(report.at)) <= Self.window }
            guard let change = fits.min(by: { abs($0.at.timeIntervalSince(report.at)) < abs($1.at.timeIntervalSince(report.at)) }) else { continue }
            waiting.removeAll { $0.id == change.id }
            used.insert(report.seq)
            claims.append(Claim(change: change.id, path: change.path, pane: report.pane))
        }
        return claims
    }

    /// The report closest in time to a change of that file that no change has yet.
    private func best(for path: String, at: Date) -> EditReport? {
        reports
            .filter { $0.path == path && !used.contains($0.seq) && abs($0.at.timeIntervalSince(at)) <= Self.window }
            .min { abs($0.at.timeIntervalSince(at)) < abs($1.at.timeIntervalSince(at)) }
    }

    /// What is too old to belong to anything is let go.
    private mutating func prune(now: Date) {
        let limit = now.addingTimeInterval(-10 * Self.window)
        reports.removeAll { $0.at < limit }
        used = used.intersection(Set(reports.map(\.seq)))
        waiting.removeAll { $0.at < now.addingTimeInterval(-Self.window) }
    }
}
