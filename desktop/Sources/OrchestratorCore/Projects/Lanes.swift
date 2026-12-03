import Darwin
import Foundation

/// One path for one file, however it was written: without `.` and `..`, through
/// links, and in the case the volume keeps. What is not there yet keeps its last
/// parts as they were written, under the folder that is there.
public enum PathKey {
    public static func canonical(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var parts = (path as NSString).standardizingPath.split(separator: "/").map(String.init)
        var missing: [String] = []
        while true {
            let there = "/" + parts.joined(separator: "/")
            if let real = real(there) {
                return missing.isEmpty ? real : (real == "/" ? "" : real) + "/" + missing.reversed().joined(separator: "/")
            }
            guard let last = parts.popLast() else { return path }
            missing.append(last)
        }
    }

    /// The kernel's own name for what is at a path, or nil where nothing is.
    private static func real(_ path: String) -> String? {
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(cString: buffer)
    }

    /// The path from a folder to something in it, or nil where it is not in it. The
    /// folder itself is the empty path. Both are canonical already.
    public static func relative(_ path: String, to folder: String) -> String? {
        if path == folder { return "" }
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }
}

/// One checkout of a repository: its main folder or a linked worktree.
public struct Checkout: Equatable, Sendable {
    public var path: String
    public var branch: String?
    public var isMain: Bool

    public init(path: String, branch: String?, isMain: Bool) {
        self.path = path
        self.branch = branch
        self.isMain = isMain
    }
}

public enum Worktrees {
    /// The checkouts `git worktree list --porcelain -z` names. The first is the main one.
    /// A bare repository's own folder is no checkout.
    public static func parse(_ output: Data) -> [Checkout] {
        var out: [Checkout] = []
        var path: String?, branch: String?, bare = false
        func close() {
            if let path, !bare { out.append(Checkout(path: PathKey.canonical(path), branch: branch, isMain: out.isEmpty)) }
            path = nil
            branch = nil
            bare = false
        }
        for field in output.split(separator: 0, omittingEmptySubsequences: false) {
            guard let line = String(data: Data(field), encoding: .utf8) else { continue }
            // An empty field ends one checkout.
            if line.isEmpty {
                close()
            } else if line.hasPrefix("worktree ") {
                close()
                path = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("branch ") {
                let name = String(line.dropFirst("branch ".count))
                branch = name.hasPrefix("refs/heads/") ? String(name.dropFirst("refs/heads/".count)) : name
            } else if line == "bare" {
                bare = true
            }
        }
        close()
        return out
    }

    /// The checkouts of the repository a folder is in. None where it is in no
    /// repository, or git does not answer in time. It starts git, so never on the
    /// main thread and never on a timer.
    public static func read(_ folder: String, git: String = "/usr/bin/git", timeout: Double = 3) -> [Checkout] {
        let environment = ["PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]
        guard let output = Shell.output(git, ["-C", folder, "worktree", "list", "--porcelain", "-z"], environment: environment, timeout: timeout)
        else { return [] }
        return parse(output)
    }
}

/// An agent that works in a checkout of its own: what it writes is in another
/// folder than the one that is open.
public struct Lane: Equatable, Identifiable, Sendable {
    /// The agent's pane.
    public var id: String
    public var agent: String
    /// The agent's checkout.
    public var checkout: String
    public var branch: String?
    /// Where the project's folder is in that checkout.
    public var root: String
}

/// Someone who works somewhere: an agent's pane, its name and its folder.
public struct LaneWorker: Equatable, Sendable {
    public var paneID: String
    public var name: String
    public var cwd: String?

    public init(paneID: String, name: String, cwd: String?) {
        self.paneID = paneID
        self.name = name
        self.cwd = cwd
    }
}

/// The lanes of one project, and the way between a lane's files and the project's.
public struct LaneSet: Equatable, Sendable {
    /// The project's folder, canonical.
    public let project: String
    public let lanes: [Lane]

    public static let none = LaneSet(project: "", lanes: [])

    init(project: String, lanes: [Lane]) {
        self.project = project
        self.lanes = lanes
    }

    /// The lanes among those who work: everyone whose folder is in another checkout
    /// of the project's repository. Who works in the project's own checkout edits
    /// what is open and has no lane, and so has who works outside the repository.
    public init(project: String, checkouts: [Checkout], workers: [LaneWorker]) {
        let project = PathKey.canonical(project)
        self.project = project
        // The longest first, so a checkout inside another checkout is found as itself.
        let byDepth = checkouts.sorted { $0.path.count > $1.path.count }
        func checkout(of path: String) -> Checkout? { byDepth.first { PathKey.relative(path, to: $0.path) != nil } }
        guard let own = checkout(of: project), let inside = PathKey.relative(project, to: own.path) else {
            lanes = []
            return
        }
        var lanes: [Lane] = []
        for worker in workers {
            guard let cwd = worker.cwd.map(PathKey.canonical), let theirs = checkout(of: cwd), theirs.path != own.path else { continue }
            let root = inside.isEmpty ? theirs.path : theirs.path + "/" + inside
            lanes.append(Lane(id: worker.paneID, agent: worker.name, checkout: theirs.path, branch: theirs.branch, root: root))
        }
        self.lanes = lanes
    }

    /// The folders to watch beside the project's own: each lane's, once.
    public var roots: [String] {
        var seen = Set<String>()
        return lanes.map(\.root).filter { seen.insert($0).inserted }
    }

    public func lane(_ id: String) -> Lane? { lanes.first { $0.id == id } }

    /// Where a changed file belongs: the project's path for it, and the lanes it
    /// was changed in (none for the project's own file). Nil for a file that is in
    /// neither.
    public func place(of path: String) -> (projectPath: String, lanes: [Lane])? {
        let path = PathKey.canonical(path)
        // Lanes first: a lane's checkout may lie inside the project's folder.
        let roots = self.roots.sorted { $0.count > $1.count }
        for root in roots {
            guard let inside = PathKey.relative(path, to: root) else { continue }
            let projectPath = inside.isEmpty ? project : project + "/" + inside
            return (projectPath, lanes.filter { $0.root == root })
        }
        guard !project.isEmpty, PathKey.relative(path, to: project) != nil else { return nil }
        return (path, [])
    }

    /// The same file in a lane's checkout, or nil for a path outside the project.
    public func path(of projectPath: String, in lane: Lane) -> String? {
        guard let inside = PathKey.relative(PathKey.canonical(projectPath), to: project) else { return nil }
        return inside.isEmpty ? lane.root : lane.root + "/" + inside
    }

    /// What decides whether the lanes must be read again: the folders of those who
    /// work. Lanes are read when this changes, never on a timer.
    public static func key(_ workers: [LaneWorker]) -> [String] {
        workers.map { "\($0.paneID)\n\($0.name)\n\($0.cwd ?? "")" }.sorted()
    }
}

extension LaneWorker {
    /// The agents of a store's rows, which are the agents of its scope.
    public static func of(_ rows: [AgentRow]) -> [LaneWorker] {
        rows.filter { $0.state != .ended }.map { LaneWorker(paneID: $0.id, name: $0.name, cwd: $0.cwd) }
    }
}
