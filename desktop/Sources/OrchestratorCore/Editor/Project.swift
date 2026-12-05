import Foundation

/// A folder the person works in.
public struct Project: Equatable, Sendable {
    public let root: URL
    public var name: String { root.lastPathComponent }

    /// The folder as it is written, with `~` for home.
    public var shownPath: String { Project.shown(root.path) }

    /// By the folder's one canonical name: through links, and as the system itself
    /// names it when it says that something in it changed.
    public init(root: URL) {
        self.root = URL(fileURLWithPath: PathKey.canonical(root.standardizedFileURL.path))
    }

    public static func shown(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Why a path can not be opened as a project, or nil where it can.
    public static func refusal(_ path: String) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return "There is no folder at \(shown(path))." }
        guard isDirectory.boolValue else { return "\(shown(path)) is a file. A project is a folder." }
        guard FileManager.default.isReadableFile(atPath: path) else { return "The folder \(shown(path)) can not be read." }
        return nil
    }

    /// A path inside the project as it is said: from the project's root.
    public func relative(_ path: String) -> String {
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }
}

/// One file or folder in the tree.
public struct FileEntry: Equatable, Identifiable, Sendable {
    public var path: String
    public var name: String
    public var isFolder: Bool
    public var id: String { path }

    public init(path: String, name: String, isFolder: Bool) {
        self.path = path
        self.name = name
        self.isFolder = isFolder
    }
}

/// One row of the tree as it is drawn.
public struct FileRow: Equatable, Identifiable, Sendable {
    public var entry: FileEntry
    public var depth: Int
    public var isOpen: Bool
    public var id: String { entry.path }
}

public enum FileTree {
    /// Never shown: what git keeps for itself, and the Finder's notes.
    public static let hidden: Set<String> = [".git", ".DS_Store"]

    /// What is in a folder: folders first, then files, each by name as the Finder sorts.
    /// Nil where it can not be read.
    public static func list(_ folder: String) -> [FileEntry]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        var entries: [FileEntry] = []
        entries.reserveCapacity(names.count)
        for name in names where !hidden.contains(name) {
            let path = base + name
            var info = stat()
            // A link is shown as what it is, and is not followed into.
            guard lstat(path, &info) == 0 else { continue }
            entries.append(FileEntry(path: path, name: name, isFolder: info.st_mode & S_IFMT == S_IFDIR))
        }
        return sorted(entries)
    }

    public static func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        entries.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.name < b.name : order == .orderedAscending
        }
    }

    /// The rows in sight: the root's entries, and under each open folder its own.
    public static func rows(root: String, open: Set<String>, known: [String: [FileEntry]]) -> [FileRow] {
        var out: [FileRow] = []
        func add(_ folder: String, _ depth: Int) {
            for entry in known[folder] ?? [] {
                let isOpen = entry.isFolder && open.contains(entry.path)
                out.append(FileRow(entry: entry, depth: depth, isOpen: isOpen))
                if isOpen { add(entry.path, depth + 1) }
            }
        }
        add(root, 0)
        return out
    }

    /// The folders between the root and a file, outermost first, so it can be shown.
    public static func folders(to path: String, root: String) -> [String] {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        guard path.hasPrefix(base + "/") else { return [] }
        var out: [String] = []
        var current = base
        for part in path.dropFirst(base.count + 1).split(separator: "/").dropLast() {
            current += "/" + part
            out.append(current)
        }
        return out
    }
}

/// A file's text as the editor can take it.
public enum FileText: Equatable, Sendable {
    case text(String)
    /// It is no text, and why.
    case refused(String)

    /// Larger files are not read.
    public static let most = 2 << 20

    public static func read(_ path: String) -> FileText {
        var info = stat()
        guard stat(path, &info) == 0 else { return .refused("This file is not there any more.") }
        guard info.st_mode & S_IFMT == S_IFREG else { return .refused("This is not a file that can be shown.") }
        guard info.st_size <= most else {
            return .refused("This file has \(ByteCountFormatter.string(fromByteCount: Int64(info.st_size), countStyle: .file)), more than the editor opens.")
        }
        guard let data = FileManager.default.contents(atPath: path) else { return .refused("This file can not be read.") }
        guard !isBinary(data), let text = String(data: data, encoding: .utf8) else { return .refused("This file is not text, so it is not shown.") }
        return .text(text)
    }

    /// Text that is not UTF-8: read as the encoding it most likely has, to be shown
    /// and never written. Nil for a file that is no text at all.
    public static func foreign(_ path: String) -> (text: String, encoding: String)? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= most,
            let data = FileManager.default.contents(atPath: path), !data.isEmpty, !isBinary(data), String(data: data, encoding: .utf8) == nil
        else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return (text, "UTF-16") }
        // Bytes that Windows Latin 1 has no letter for say it is the plain Latin 1.
        if let text = String(data: data, encoding: .windowsCP1252) { return (text, "Windows Latin 1") }
        if let text = String(data: data, encoding: .isoLatin1) { return (text, "Latin 1") }
        return nil
    }

    /// Whether a file is a picture the app can show, by its name.
    public static func isPicture(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "ico", "icns"].contains((path as NSString).pathExtension.lowercased())
    }

    /// A zero byte early on says it is no text.
    public static func isBinary(_ data: Data) -> Bool {
        data.prefix(8192).contains(0)
    }
}
