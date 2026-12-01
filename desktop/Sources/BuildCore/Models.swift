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

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id", terminalID = "terminal_id", workspaceID = "workspace_id"
        case tabID = "tab_id", name, agent, title, terminalTitle = "terminal_title_stripped"
        case agentStatus = "agent_status", stateChangeSeq = "state_change_seq"
        case completionSeq = "completion_seq", cwd, foregroundCwd = "foreground_cwd"
        case launchPending = "launch_pending", revision, session = "agent_session"
    }
}

public struct WorkspaceInfo: Codable, Equatable, Sendable {
    public var workspaceID: String
    public var label: String?
    enum CodingKeys: String, CodingKey { case workspaceID = "workspace_id", label }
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
    public enum Kind: String, Codable, Sendable {
        case spawned, prompted, asked, answered, working, finished, closed, read, other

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

    public var id: UInt64 { seq }
    public var date: Date { Date(timeIntervalSince1970: Double(atMs) / 1000) }

    enum CodingKeys: String, CodingKey {
        case seq, atMs = "at_ms", kind, paneID = "pane_id", parentPaneID = "parent_pane_id"
        case name, text, fromPaneID = "from_pane_id"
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
