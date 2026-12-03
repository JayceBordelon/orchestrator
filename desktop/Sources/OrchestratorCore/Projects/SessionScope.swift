import Foundation

/// What of the runtime one window is about: the home orchestrator and what is its,
/// or one project, which is a workspace with an orchestrator of its own.
public enum SessionScope: Equatable, Hashable, Sendable {
    case home
    case project(workspaceID: String)

    /// A window on a folder before the runtime said which workspace it is: nothing
    /// of the runtime belongs to it yet, so it never shows another orchestrator.
    public static let pending = SessionScope.project(workspaceID: "")

    /// The file its orchestrator's stream host writes, beside the runtime's socket.
    /// As `live_file` in `src/stream_master/mod.rs`.
    public var liveFile: String {
        switch self {
        case .home: return "master-live.jsonl"
        // No host writes this one, so a window that waits shows no one's reply.
        case .project(workspaceID: ""): return "master-live-pending.jsonl"
        case let .project(workspaceID):
            let plain = !workspaceID.isEmpty && workspaceID.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
            return plain ? "master-live-\(workspaceID).jsonl" : "master-live.jsonl"
        }
    }

    /// The workspace a pane is in, from its id: `w2:p1` is in `w2`.
    public static func workspace(ofPane paneID: String) -> String? {
        guard let colon = paneID.firstIndex(of: ":"), colon != paneID.startIndex else { return nil }
        return String(paneID[..<colon])
    }

    /// Whether something of this workspace belongs to the scope. `projects` are the
    /// workspaces that are projects now.
    public func holds(workspace: String, projects: Set<String>) -> Bool {
        switch self {
        case .home: return !projects.contains(workspace)
        case let .project(workspaceID): return workspace == workspaceID
        }
    }

    /// Whether a step of the journal belongs to the scope. One without a pane is the
    /// runtime's own and is everyone's.
    public func holds(_ entry: JournalEntry, projects: Set<String>) -> Bool {
        guard let workspace = Self.workspace(ofPane: entry.paneID) else { return true }
        return holds(workspace: workspace, projects: projects)
    }
}

extension SessionSnapshot {
    /// The workspaces that were opened on a folder.
    public var projectWorkspaces: Set<String> {
        Set(workspaces.filter { $0.projectRoot != nil }.map(\.workspaceID))
    }

    /// Only what the scope is about. After it `masterPane` is the scope's own
    /// orchestrator by the rule it always had: the first pane of the first tab of
    /// the first workspace that is left.
    public func scoped(to scope: SessionScope) -> SessionSnapshot {
        let projects = projectWorkspaces
        // Nothing is a project, so home is everything, as before there were projects.
        if scope == .home, projects.isEmpty { return self }
        var out = self
        out.workspaces = workspaces.filter { scope.holds(workspace: $0.workspaceID, projects: projects) }
        let kept = Set(out.workspaces.map(\.workspaceID))
        out.tabs = tabs.filter { kept.contains($0.workspaceID) }
        out.panes = panes.filter { kept.contains($0.workspaceID) }
        out.agents = agents.filter { kept.contains($0.workspaceID) }
        let panes = Set(out.panes.map(\.paneID))
        out.layouts = layouts?.compactMap { layout in
            var layout = layout
            layout.panes = layout.panes.filter { panes.contains($0.paneID) }
            return layout.panes.isEmpty ? nil : layout
        }
        return out
    }
}
