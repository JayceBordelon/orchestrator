import Foundation

public enum AgentState: String, Codable, Sendable, CaseIterable {
    case blocked, working, idle, done, unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentState(rawValue: raw) ?? .unknown
    }
}

public struct PaneInfo: Codable, Equatable, Sendable {
    public var paneID: String
    public var terminalID: String
    public var workspaceID: String
    public var tabID: String
    public var cwd: String?
    public var foregroundCwd: String?
    public var agent: String?
    public var title: String?
    public var terminalTitle: String?
    public var agentStatus: AgentState
    public var revision: UInt64

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id", terminalID = "terminal_id", workspaceID = "workspace_id"
        case tabID = "tab_id", cwd, foregroundCwd = "foreground_cwd", agent, title
        case terminalTitle = "terminal_title_stripped", agentStatus = "agent_status", revision
    }
}

/// The session of the program in a pane, as its hook told the server.
public struct AgentSession: Codable, Equatable, Sendable {
    public var kind: String?
    public var value: String?
}

/// How far an agent says it is. Never a guess of the app's.
public struct AgentProgress: Codable, Equatable, Sendable {
    public enum Step: String, Codable, Sendable {
        case open, current, blocked, done, unknown

        public init(from decoder: Decoder) throws {
            self = Step(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public struct Assignment: Codable, Equatable, Sendable {
        public var text: String
        public var state: Step

        public init(text: String, state: Step) {
            self.text = text
            self.state = state
        }
    }

    public var done: Int
    public var total: Int
    public var now: String
    public var atMs: UInt64
    public var assignments: [Assignment]
    /// Minutes it has not moved while the agent works, from 15 on and in steps of 5.
    public var still = 0

    public init(done: Int, total: Int, now: String = "", atMs: UInt64 = 0, assignments: [Assignment] = []) {
        self.done = done
        self.total = total
        self.now = now
        self.atMs = atMs
        self.assignments = assignments
    }

    enum CodingKeys: String, CodingKey { case done, total, now, atMs = "at_ms", assignments }

    public init(from decoder: Decoder) throws {
        let from = try decoder.container(keyedBy: CodingKeys.self)
        done = try from.decode(Int.self, forKey: .done)
        total = try from.decode(Int.self, forKey: .total)
        now = Text.clean(try from.decodeIfPresent(String.self, forKey: .now) ?? "")
        atMs = try from.decodeIfPresent(UInt64.self, forKey: .atMs) ?? 0
        assignments = (try from.decodeIfPresent([Assignment].self, forKey: .assignments) ?? []).map {
            Assignment(text: Text.clean($0.text), state: $0.state)
        }
    }

    public var words: String { "\(done)/\(total)" }

    /// Of the app's segments, how each is. One line where they would be too fine.
    public func steps(most: Int) -> [Step] {
        guard total > 0, total <= most else { return [] }
        if assignments.count == total { return assignments.map(\.state) }
        return (0..<total).map { $0 < done ? .done : $0 == done ? .current : .open }
    }
}

public struct AgentInfo: Codable, Equatable, Sendable {
    public var paneID: String
    public var terminalID: String
    public var workspaceID: String
    public var tabID: String
    public var name: String?
    public var agent: String?
    public var title: String?
    public var terminalTitle: String?
    public var agentStatus: AgentState
    public var stateChangeSeq: UInt64
    public var completionSeq: UInt64?
    public var cwd: String?
    public var foregroundCwd: String?
    public var launchPending: Bool?
    public var revision: UInt64
    public var session: AgentSession?
    public var progress: AgentProgress?

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id", terminalID = "terminal_id", workspaceID = "workspace_id"
        case tabID = "tab_id", name, agent, title, terminalTitle = "terminal_title_stripped"
        case agentStatus = "agent_status", stateChangeSeq = "state_change_seq"
        case completionSeq = "completion_seq", cwd, foregroundCwd = "foreground_cwd"
        case launchPending = "launch_pending", revision, session = "agent_session", progress
    }
}

public struct WorkspaceInfo: Codable, Equatable, Sendable {
    public var workspaceID: String
    public var label: String?
    /// The folder the workspace was opened on as a project. Such a workspace has an
    /// orchestrator of its own, see `SessionScope`.
    public var projectRoot: String?
    enum CodingKeys: String, CodingKey { case workspaceID = "workspace_id", label, projectRoot = "project_root" }

    public init(workspaceID: String, label: String? = nil, projectRoot: String? = nil) {
        self.workspaceID = workspaceID
        self.label = label
        self.projectRoot = projectRoot
    }
}

public struct TabInfo: Codable, Equatable, Sendable {
    public var tabID: String
    public var workspaceID: String
    enum CodingKeys: String, CodingKey { case tabID = "tab_id", workspaceID = "workspace_id" }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var version: String
    public var `protocol`: UInt32
    public var workspaces: [WorkspaceInfo]
    public var tabs: [TabInfo]
    public var panes: [PaneInfo]
    public var agents: [AgentInfo]
    public var layouts: [TabLayout]?

    /// How many cells the program in a pane has.
    public struct TabLayout: Codable, Equatable, Sendable {
        public struct Pane: Codable, Equatable, Sendable {
            public struct Rect: Codable, Equatable, Sendable { public var width: Int, height: Int }
            public var paneID: String
            public var rect: Rect
            enum CodingKeys: String, CodingKey { case paneID = "pane_id", rect }
        }
        public var panes: [Pane]
    }

    /// The first pane of the first tab of the first workspace, as in
    /// `src/launcher.rs`.
    public var masterPane: PaneInfo? {
        guard let workspace = workspaces.first,
            let tab = tabs.first(where: { $0.workspaceID == workspace.workspaceID })
        else { return nil }
        return panes.first { $0.tabID == tab.tabID }
    }
}

/// One entry of the server's orchestration journal.
public struct JournalEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case spawned, started, prompted, asked, answered, working, finished, closed, read, progress, attached, stands, awake, server
        /// An agent wrote a file. Its text is the file's path.
        case edited
        /// An agent asks for its window on a directory, which is the text, or to close
        /// it, with no text.
        case ide
        /// Of a newer runtime, see `kindName`.
        case other

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .other
        }
    }

    public var seq: UInt64
    public var atMs: UInt64
    public var kind: Kind
    public var paneID: String
    public var parentPaneID: String?
    public var name: String?
    /// The pane this came from, when its sender said so.
    public var fromPaneID: String?
    public var text: String?
    /// Where an answer came from. Nil from a runtime that does not say.
    public var source: Source?
    /// The process of that source, and what it descends from.
    public var by: String?
    /// What the runtime calls its kind, where the app does not know it.
    public private(set) var kindName: String?

    public init(from decoder: Decoder) throws {
        let from = try decoder.container(keyedBy: CodingKeys.self)
        seq = try from.decode(UInt64.self, forKey: .seq)
        atMs = try from.decode(UInt64.self, forKey: .atMs)
        let raw = try from.decode(String.self, forKey: .kind)
        kind = Kind(rawValue: raw) ?? .other
        kindName = kind == .other ? Text.clean(raw).replacingOccurrences(of: "_", with: " ") : nil
        paneID = try from.decodeIfPresent(String.self, forKey: .paneID) ?? ""
        parentPaneID = try from.decodeIfPresent(String.self, forKey: .parentPaneID)
        name = try from.decodeIfPresent(String.self, forKey: .name)
        fromPaneID = try from.decodeIfPresent(String.self, forKey: .fromPaneID)
        text = try from.decodeIfPresent(String.self, forKey: .text)
        source = try from.decodeIfPresent(Source.self, forKey: .source)
        by = try from.decodeIfPresent(String.self, forKey: .by)
    }

    public enum Source: String, Codable, Sendable {
        case orchestrator, terminal, appStop = "app_stop", unknown, other

        public init(from decoder: Decoder) throws {
            self = Source(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }

        /// Neither the person nor the orchestrator.
        public var isForeign: Bool { self == .unknown || self == .other }
    }

    public var id: UInt64 { seq }
    public var date: Date { Date(timeIntervalSince1970: Double(atMs) / 1000) }

    enum CodingKeys: String, CodingKey {
        case seq, atMs = "at_ms", kind, paneID = "pane_id", parentPaneID = "parent_pane_id"
        case name, text, source, by, fromPaneID = "from_pane_id"
    }

    public init(
        seq: UInt64, atMs: UInt64, kind: Kind, paneID: String, parentPaneID: String? = nil,
        name: String? = nil, text: String? = nil, fromPaneID: String? = nil
    ) {
        self.fromPaneID = fromPaneID
        self.seq = seq
        self.atMs = atMs
        self.kind = kind
        self.paneID = paneID
        self.parentPaneID = parentPaneID
        self.name = name
        self.text = text
    }
}
