import Foundation

/// The five states a person has to tell apart, in order of urgency.
public enum RowState: Int, Comparable, Sendable, CaseIterable {
    /// Ended is neither: it is gone, and had not begun with the last message.
    case needsYou, failed, working, done, idle, ended

    public static func < (a: RowState, b: RowState) -> Bool { a.rawValue < b.rawValue }

    public var word: String {
        switch self {
        case .needsYou: "needs you"
        case .failed: "failed"
        case .working: "working"
        case .done: "done"
        case .idle: "idle"
        case .ended: "ended"
        }
    }
}

public struct AgentRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var number: Int
    public var name: String
    public var kind: String
    public var task: String
    public var prompt: String?
    public var state: RowState
    public var activity: String
    public var since: Date
    public var repo: String?
    public var branch: String?
    public var cwd: String?
    /// The agent that made it. Nil is the orchestrator.
    public var parent: String?
    /// The name of that agent, as it is drawn.
    public var parentName: String?
    public var question: Question?
    public var terminalID: String
    /// Nil where the agent never said.
    public var progress: AgentProgress?
    /// Its model in a plain name, such as "Opus 5.5". Nil while it is not known.
    public var model: String?
    /// Claude Code's own turning word while it works, as "Gestating…".
    public var live: String?

    /// Its name as it is drawn. The name itself is a key and is never changed.
    public var shownName: String { Masked.seen(name) }

    /// The state, and how far it is where it said so.
    public var word: String {
        guard let progress, state == .working || state == .needsYou || state == .idle, progress.total > 0 else { return state.word }
        return "\(state.word) \(progress.words)"
    }

    public init(
        id: String, number: Int = 0, name: String, kind: String = "", task: String = "",
        prompt: String? = nil, state: RowState, activity: String = "", since: Date,
        repo: String? = nil, branch: String? = nil, cwd: String? = nil, parent: String? = nil,
        question: Question? = nil, terminalID: String = ""
    ) {
        self.id = id
        self.number = number
        self.name = name
        self.kind = kind
        self.task = task
        self.prompt = prompt
        self.state = state
        self.activity = activity
        self.since = since
        self.repo = repo
        self.branch = branch
        self.cwd = cwd
        self.parent = parent
        self.question = question
        self.terminalID = terminalID
    }

    /// Where it works, in words.
    public var place: String {
        [repo, branch].compactMap { $0 }.joined(separator: " on ")
    }
}

/// Who opened a task: the parent's name, and its pane where its own task names one.
public struct TaskParent: Equatable, Sendable {
    public var name: String
    public var pane: String?

    public init(name: String, pane: String? = nil) {
        self.name = name
        self.pane = pane
    }

    /// From the task book: child's pane to parent. A task without a pane is left out, a
    /// name alone would give a new agent of an old name the parent of the one before.
    public static func of(_ tasks: [(agent: String, parent: String?, pane: String?)]) -> [String: TaskParent] {
        var panes: [String: String] = [:]
        for task in tasks { if let pane = task.pane { panes[task.agent] = pane } }
        var out: [String: TaskParent] = [:]
        for task in tasks {
            guard let child = task.pane, let parent = task.parent else { continue }
            out[child] = TaskParent(name: parent, pane: panes[parent])
        }
        return out
    }
}

public enum RowBuilder {
    /// Rows for every agent pane except master, in the order they were made.
    public static func rows(
        snapshot: SessionSnapshot, journal: [JournalEntry], screens: [String: String],
        places: [String: Place], firstSeen: [String: Date], now: Date, parents: [String: TaskParent] = [:]
    ) -> [AgentRow] {
        let master = snapshot.masterPane?.paneID
        let byPane = Dictionary(grouping: journal, by: \.paneID)
        let agents = Dictionary(snapshot.agents.map { ($0.paneID, $0) }) { first, _ in first }
        var rows: [AgentRow] = []
        for pane in snapshot.panes where pane.paneID != master {
            let steps = byPane[pane.paneID] ?? []
            let agent = agents[pane.paneID]
            let wasAgent = agent != nil || steps.contains { $0.kind != .spawned && $0.kind != .closed && $0.kind != .attached }
            // A bare shell that master opened for a command is not an agent.
            guard wasAgent else { continue }
            // Whole, so nothing is cut before it is looked at.
            let screen = Masked.seen(screens[pane.paneID] ?? "")
            let status = agent?.agentStatus ?? .unknown
            let state = self.state(agent: agent, steps: steps)
            let prompt = steps.first { $0.kind == .prompted }?.text.map(Masked.seen)
            // The first of these that has something to read in it.
            let name = [
                agent?.name, steps.last { $0.name != nil }?.name, agent?.agent, pane.agent, pane.paneID,
            ].compactMap { $0.map(Text.clean) }.first { $0.contains { !$0.isWhitespace } } ?? pane.paneID
            let cwd = agent?.foregroundCwd ?? agent?.cwd ?? pane.foregroundCwd ?? pane.cwd
            let place = cwd.flatMap { places[$0] }
            let title = Masked.seen(agent?.title ?? agent?.terminalTitle ?? pane.title ?? "")
            let activity = state == .ended ? endedNote : Activity.line(screen: screen, state: status) ?? ""
            rows.append(AgentRow(
                id: pane.paneID, number: rows.count + 1, name: name,
                kind: agent?.agent ?? "",
                task: prompt.map { Text.sentence($0) } ?? Text.sentence(title),
                prompt: prompt, state: state, activity: activity,
                since: since(state: state, steps: steps) ?? firstSeen[pane.paneID] ?? now,
                repo: place?.repo, branch: place?.branch, cwd: cwd,
                parent: steps.first { $0.kind == .spawned }?.parentPaneID,
                question: state == .needsYou ? Question.detect(screen: screen) : nil,
                terminalID: pane.terminalID))
            rows[rows.count - 1].progress = agent?.progress.map { progress(for: $0, state: state, now: now) }
            rows[rows.count - 1].live = state == .working ? Activity.live(screen: screen) : nil
        }
        // Its parent is who opened its task, else the pane it was split from. The
        // orchestrator is nobody's parent here, and nobody is its own.
        let ids = Set(rows.map(\.id))
        // A name stands for a row only where one row has it.
        let named = Dictionary(grouping: rows, by: \.name).compactMapValues { $0.count == 1 ? $0[0].id : nil }
        for index in rows.indices {
            let told = parents[rows[index].id].flatMap { parent in
                parent.pane.flatMap { ids.contains($0) ? $0 : nil } ?? named[parent.name]
            }
            let split = rows[index].parent.flatMap { ids.contains($0) ? $0 : nil }
            let parent = (told ?? split).flatMap { $0 == rows[index].id ? nil : $0 }
            rows[index].parent = parent
            rows[index].parentName = parent.flatMap { id in rows.first { $0.id == id }?.shownName }
        }
        return rows
    }

    /// With what it says about itself, when it has not moved for long.
    static func progress(for told: AgentProgress, state: RowState, now: Date) -> AgentProgress {
        var told = told
        told.now = Masked.seen(told.now)
        for index in told.assignments.indices { told.assignments[index].text = Masked.seen(told.assignments[index].text) }
        let minutes = Int(now.timeIntervalSince1970 - Double(told.atMs) / 1000) / 60
        if state == .working, told.atMs > 0, told.done < told.total, minutes >= 15 { told.still = min(minutes / 5 * 5, 600) }
        return told
    }

    /// Whether a message only asks the program to end, as Claude Code's own commands do.
    static func isLeave(_ text: String) -> Bool {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["/exit", "/quit", "/q", "/logout", "exit", "quit", ":q", ":q!", ":wq", ":wq!"].contains(word)
    }

    public static let endedNote = "Ended before it worked on the last message."

    /// What says where the work of an agent is. All else, as that it was read, says nothing
    /// of that, and neither does a kind that comes later.
    private static let ofWork: Set<JournalEntry.Kind> = [.working, .asked, .finished]
    /// What something new begins with for one that is there.
    private static let begins: Set<JournalEntry.Kind> = [.spawned, .prompted, .answered]

    static func state(agent: AgentInfo?, steps: [JournalEntry]) -> RowState {
        guard let agent else {
            // The program is gone. It failed if that was in the middle of work.
            let last = steps.lastIndex { Self.ofWork.contains($0.kind) }
            if let last, steps[last].kind != .finished { return .failed }
            // Told something after that, and gone before it began.
            let told = steps[(last.map { $0 + 1 } ?? 0)...].last { $0.kind == .prompted }
            return told.map { isLeave($0.text ?? "") } ?? true ? .done : .ended
        }
        // A finished turn is no finished task: with its own n below m it waits.
        let unfinished = agent.progress.map { $0.total > 0 && $0.done < $0.total } ?? false
        switch agent.agentStatus {
        case .blocked: return .needsYou
        case .working: return .working
        case .done: return unfinished ? .idle : .done
        case .idle, .unknown:
            if unfinished { return .idle }
            if agent.completionSeq != nil { return .done }
            let last = steps.last { Self.ofWork.contains($0.kind) || Self.begins.contains($0.kind) }?.kind
            return last == .finished ? .done : .idle
        }
    }

    static func since(state: RowState, steps: [JournalEntry]) -> Date? {
        let wanted: JournalEntry.Kind
        switch state {
        case .needsYou: wanted = .asked
        case .working: wanted = .working
        case .done: wanted = .finished
        case .failed, .idle, .ended: return steps.last?.date
        }
        return steps.last { $0.kind == wanted }?.date
    }
}

/// Decides when rows may move. Urgency sorts, age breaks ties, and nothing
/// moves under the pointer. Text inside a row always updates.
public struct RowOrder: Equatable, Sendable {
    public private(set) var ids: [String] = []
    public init() {}

    public mutating func update(_ rows: [AgentRow], frozen: Bool) -> [AgentRow] {
        let byID = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
        if frozen && !ids.isEmpty {
            let kept = ids.filter { byID[$0] != nil }
            let new = rows.map(\.id).filter { !kept.contains($0) }
            ids = kept + new
        } else {
            // What needs the person comes first, then what failed. The rest keeps its
            // place: rows that changed places on every turn between working and done
            // jumped about, and each move left a record in AppKit (the growth test).
            func tier(_ state: RowState) -> Int { state == .needsYou ? 0 : state == .failed ? 1 : 2 }
            ids = rows.enumerated()
                .sorted { (tier($0.element.state), $0.offset) < (tier($1.element.state), $1.offset) }
                .map(\.element.id)
        }
        return Self.joined(ids.compactMap { byID[$0] })
    }

    /// Each child right after its parent, in the order they had among themselves.
    static func joined(_ rows: [AgentRow]) -> [AgentRow] {
        let ids = Set(rows.map(\.id))
        var children: [String: [AgentRow]] = [:]
        var top: [AgentRow] = []
        for row in rows {
            if let parent = row.parent, ids.contains(parent) { children[parent, default: []].append(row) } else { top.append(row) }
        }
        var out: [AgentRow] = [], seen: Set<String> = []
        func put(_ row: AgentRow) {
            guard seen.insert(row.id).inserted else { return }
            out.append(row)
            for child in children[row.id] ?? [] { put(child) }
        }
        top.forEach(put)
        // A circle that nothing outside it leads to stays as it was.
        rows.forEach(put)
        return out
    }
}

public struct Place: Equatable, Sendable {
    public var repo: String
    public var branch: String?

    /// Reads the repository facts from its files. No git process, because
    /// this runs for every agent every few seconds.
    public static func read(cwd: String) -> Place? {
        var directory = URL(fileURLWithPath: cwd).standardizedFileURL
        for _ in 0..<40 {
            let dot = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot.path, isDirectory: &isDirectory) {
                var git = dot
                if !isDirectory.boolValue {
                    guard case let .text(text) = SafeFiles.read(dot, limit: 4096),
                        let path = text.split(separator: "\n").first?.dropFirst("gitdir: ".count)
                    else { return nil }
                    git = URL(
                        fileURLWithPath: String(path), relativeTo: directory
                    ).standardizedFileURL
                }
                // An agent's folder may hold a pipe of that name, which is not waited for.
                var head: String?
                if case let .text(text) = SafeFiles.read(git.appendingPathComponent("HEAD"), limit: 4096) { head = text }
                let line = head?.trimmingCharacters(in: .whitespacesAndNewlines)
                let branch = line.map {
                    $0.hasPrefix("ref: refs/heads/")
                        ? String($0.dropFirst("ref: refs/heads/".count)) : String($0.prefix(8))
                }
                return Place(
                    repo: Text.clean(directory.lastPathComponent), branch: branch.map(Text.clean))
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
        return nil
    }
}

/// How long something has been so, in the shortest form that reads well.
public enum Clock {
    /// For a time that is drawn live: nothing under a minute, then whole minutes. Each
    /// new text drawn leaves a record in AppKit for good, so a live clock in seconds
    /// would leave 3,600 an hour. Nil under a minute.
    public static func live(_ interval: TimeInterval) -> String? {
        interval < 60 ? nil : short(interval)
    }

    public static func short(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400:
            let minutes = seconds % 3600 / 60
            return minutes == 0 ? "\(seconds / 3600)h" : "\(seconds / 3600)h \(minutes)m"
        default: return "\(seconds / 86400)d"
        }
    }
}
