import Foundation

/// A folder that is open as a project of the runtime: its workspace, and the pane
/// of its own orchestrator.
public struct OpenProject: Codable, Equatable, Sendable {
    public var root: String
    public var workspaceID: String
    public var masterPaneID: String

    public var scope: SessionScope { .project(workspaceID: workspaceID) }
    public var name: String { (root as NSString).lastPathComponent }

    enum CodingKeys: String, CodingKey {
        case root, workspaceID = "workspace_id", masterPaneID = "master_pane_id"
    }

    public init(root: String, workspaceID: String, masterPaneID: String) {
        self.root = root
        self.workspaceID = workspaceID
        self.masterPaneID = masterPaneID
    }
}

/// Why a project could not be opened, in words for the person.
public struct ProjectRefusal: Error, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    /// The runtime's refusals as the person reads them.
    public static func of(_ failure: ApiFailure, path: String) -> ProjectRefusal {
        let shown = Project.shown(path)
        let message: String
        switch failure.code {
        case "not_found": message = "There is no folder at \(shown)."
        case "not_a_folder": message = "\(shown) is a file. A project is a folder."
        case "invalid_path": message = "\(shown) can not be opened as a project."
        case "no_master_command": message = "No orchestrator can be started: master_command in config.toml is empty."
        case "not_allowed": message = "Only you or an orchestrator opens a project."
        case "unknown_method", "method_not_found", "invalid_request":
            message = "This runtime is older than the app and has no projects yet. Restart the runtime to open folders with an orchestrator of their own."
        case "watching": message = failure.message
        default: message = "The runtime could not open \(shown): \(Text.clean(failure.message))"
        }
        return ProjectRefusal(code: failure.code, message: message)
    }
}

extension ApiClient {
    public struct ProjectOpened: Equatable, Sendable {
        public var project: OpenProject
        /// False when it was open already and nothing was started.
        public var created: Bool
    }

    /// Opens a folder as a project of the runtime, or answers with the one that is
    /// open on it already. The runtime starts the project's orchestrator in it.
    public func openProject(_ path: String) async throws -> ProjectOpened {
        struct Reply: Decodable {
            var project: OpenProject
            var created: Bool
        }
        let reply = try JSONDecoder().decode(Reply.self, from: await call("project.open", ["path": path]))
        return ProjectOpened(project: reply.project, created: reply.created)
    }
}
