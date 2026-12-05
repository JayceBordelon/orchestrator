import Foundation

/// Where an agent works: the one directory its window shows. Usually its own git
/// worktree.
public enum AgentPlace {
    /// The checkout a path is in: the nearest folder upward that has `.git` (a folder
    /// in a clone, a file in a worktree). Nil where there is none.
    public static func checkout(of path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        var at = clean(path)
        while at != "/", !at.isEmpty {
            if exists(at + "/.git") { return at }
            at = (at as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The directory of an agent's window when it writes a file, or nil when that write
    /// opens none. It is the checkout the agent stands in, or the folder it stands in
    /// where that is no checkout, and only a write inside it counts: notes an agent
    /// keeps elsewhere open no window. An agent that stands in the person's home folder
    /// or at the root gets the checkout of the file it wrote instead.
    public static func directory(
        cwd: String?, wrote path: String, home: String = NSHomeDirectory(),
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String? {
        let file = clean(path)
        if let cwd, !cwd.isEmpty {
            let stands = clean(cwd)
            let place = checkout(of: stands, exists: exists) ?? stands
            if !tooWide(place, home: home) {
                return holds(place, file) ? place : nil
            }
        }
        guard let place = checkout(of: (file as NSString).deletingLastPathComponent, exists: exists),
            !tooWide(place, home: home) else { return nil }
        return place
    }

    /// The directory an agent asks for by name, or the one it stands in. Its checkout
    /// is not looked for: what it names is what it gets.
    public static func asked(_ dir: String?, cwd: String?) -> String? {
        guard let named = dir.flatMap({ $0.isEmpty ? nil : $0 }) ?? cwd, !named.isEmpty else { return nil }
        if named.hasPrefix("/") { return clean(named) }
        guard let cwd else { return nil }
        return clean(cwd + "/" + named)
    }

    /// A whole path without `.`, `..` and doubled or trailing slashes. Only the words
    /// are read: a link is not followed, so a path keeps the spelling it came with.
    public static func clean(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    public static func holds(_ directory: String, _ file: String) -> Bool {
        file == directory || file.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    /// No window shows a whole home folder or disk.
    public static func tooWide(_ place: String, home: String) -> Bool {
        place == "/" || place == home || holds(place, home)
    }

    /// The branch of a checkout, read from its HEAD without starting git. Nil for a
    /// detached head or where it is no checkout.
    public static func branch(of directory: String) -> String? {
        let dot = URL(fileURLWithPath: directory).appendingPathComponent(".git")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dot.path, isDirectory: &isFolder) else { return nil }
        var head = dot.appendingPathComponent("HEAD")
        if !isFolder.boolValue {
            // A worktree: `.git` is a file that names its folder.
            guard let text = try? String(contentsOf: dot, encoding: .utf8), let line = text.split(separator: "\n").first,
                line.hasPrefix("gitdir:") else { return nil }
            let named = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            let folder = named.hasPrefix("/") ? URL(fileURLWithPath: named) : URL(fileURLWithPath: directory).appendingPathComponent(named)
            head = folder.appendingPathComponent("HEAD")
        }
        guard let text = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ref: refs/heads/") else { return nil }
        return String(line.dropFirst("ref: refs/heads/".count))
    }
}
