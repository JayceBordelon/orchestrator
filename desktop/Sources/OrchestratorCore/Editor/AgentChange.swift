import Foundation

/// One change an agent made to a file of its directory, as an agent's window tells its
/// panes. The engines in `Live/` and `Progress/` take these, so the type lives here and
/// not with the views. See `Stage/AgentPanes.swift` for the seam itself.
public struct AgentChange: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// The file was there and has new text.
        case wrote
        /// The file is new.
        case made
        /// The file is gone.
        case removed
        /// The file has a new name. `from` holds the old path.
        case renamed
    }

    /// The whole path of the file, as it is now.
    public var path: String
    /// The path it had before, for a rename.
    public var from: String?
    public var kind: Kind
    /// The agent's name as the rail shows it.
    public var agent: String
    /// The runtime's pane id of the agent.
    public var pane: String
    public var at: Date

    public init(path: String, from: String? = nil, kind: Kind, agent: String, pane: String, at: Date = Date()) {
        self.path = path
        self.from = from
        self.kind = kind
        self.agent = agent
        self.pane = pane
        self.at = at
    }

    /// The path below a directory, or nil when the file is not in it.
    public func relative(to directory: URL) -> String? {
        let root = directory.standardizedFileURL.path
        let file = URL(fileURLWithPath: path).standardizedFileURL.path
        guard file.hasPrefix(root + "/") else { return nil }
        return String(file.dropFirst(root.count + 1))
    }
}
