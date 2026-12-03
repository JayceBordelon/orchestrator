import Foundation

/// The folders that are open as projects and those that were, kept in a file so
/// the app opens the same windows after a restart. Pure: what changes is said by
/// the value, and `KeptProjectsFile` reads and writes it.
public struct KeptProjects: Codable, Equatable, Sendable {
    /// Open now, in the order they were opened.
    public var open: [String] = []
    /// The most recent first. An open folder is in it too.
    public var recent: [String] = []

    public static let mostRecent = 12

    public init(open: [String] = [], recent: [String] = []) {
        self.open = open
        self.recent = recent
    }

    public init(from decoder: Decoder) throws {
        let from = try decoder.container(keyedBy: CodingKeys.self)
        open = try from.decodeIfPresent([String].self, forKey: .open) ?? []
        recent = try from.decodeIfPresent([String].self, forKey: .recent) ?? []
    }

    /// A folder was opened. Opened again, it keeps its place among the open ones.
    public mutating func opened(_ root: String) {
        if !open.contains(root) { open.append(root) }
        recent.removeAll { $0 == root }
        recent.insert(root, at: 0)
        if recent.count > Self.mostRecent { recent.removeLast(recent.count - Self.mostRecent) }
    }

    /// What a request for a folder does where each project has a window of its own.
    public enum Asked: Equatable, Sendable {
        /// It has a window already, which comes forward. Nothing is opened twice.
        case focus(String)
        /// A new window on it.
        case open(String)
    }

    /// A folder was asked for, however it was written: one folder is one window.
    public mutating func ask(_ path: String) -> Asked {
        let root = PathKey.canonical(path)
        let had = open.contains(root)
        opened(root)
        return had ? .focus(root) : .open(root)
    }

    /// Its window was closed. It stays among the recent ones.
    public mutating func closed(_ root: String) {
        open.removeAll { $0 == root }
    }

    public mutating func clearRecent() {
        recent = open.reversed()
    }

    /// What to open at launch: the open ones whose folder is still there, and
    /// those whose folder is gone, which open nothing and are told.
    public func toRestore(isFolder: (String) -> Bool) -> (open: [String], gone: [String]) {
        (open.filter(isFolder), open.filter { !isFolder($0) })
    }
}

/// `projects.json` beside the app's other state, for the person alone, written
/// whole or not at all.
public struct KeptProjectsFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// Nothing kept, or a file that can not be read, is nothing open.
    public func load() -> KeptProjects {
        guard let data = try? Data(contentsOf: url), data.count <= 1 << 20 else { return KeptProjects() }
        return (try? JSONDecoder().decode(KeptProjects.self, from: data)) ?? KeptProjects()
    }

    @discardableResult
    public func save(_ kept: KeptProjects) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(kept) else { return false }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
            guard rename(temporary.path, url.path) == 0 else {
                try? FileManager.default.removeItem(at: temporary)
                return false
            }
            return true
        } catch {
            return false
        }
    }
}
