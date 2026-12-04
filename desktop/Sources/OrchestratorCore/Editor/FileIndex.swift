import Foundation

/// The files of a project by their path from its root, for quick open.
public enum FileIndex {
    /// Folders that are never walked where git can not say what is ignored.
    public static let heavy: Set<String> = [".git", "node_modules", "target", ".build", "dist", ".DS_Store"]
    public static let most = 200_000

    /// What git tracks and what is new and not ignored. Without git, every file
    /// outside the heavy folders.
    public static func list(_ root: String) -> [String] {
        if let found = git(root) { return found }
        return walk(root)
    }

    /// The text a file has in the last commit of its repository. Nil where it has none
    /// there, or is no text the editor shows.
    public static func committed(_ path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        let environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "HOME": NSHomeDirectory(), "GIT_OPTIONAL_LOCKS": "0"]
        guard let data = Shell.output("/usr/bin/git", ["-C", folder, "show", "HEAD:./" + name], environment: environment, timeout: 2),
            !data.isEmpty, data.count <= FileText.most, !data.contains(0)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func git(_ root: String) -> [String]? {
        guard FileManager.default.fileExists(atPath: root + "/.git") else { return nil }
        let environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "HOME": NSHomeDirectory(), "GIT_OPTIONAL_LOCKS": "0"]
        guard let data = Shell.output(
            "/usr/bin/git", ["-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"], environment: environment, timeout: 10),
            !data.isEmpty
        else { return nil }
        var out: [String] = []
        for part in data.split(separator: 0) {
            guard let path = String(data: Data(part), encoding: .utf8) else { continue }
            out.append(path)
            if out.count >= most { break }
        }
        return out
    }

    static func walk(_ root: String) -> [String] {
        var out: [String] = []
        var folders = [""]
        while let folder = folders.popLast(), out.count < most {
            let full = folder.isEmpty ? root : root + "/" + folder
            for entry in FileTree.list(full) ?? [] where !heavy.contains(entry.name) {
                let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
                if entry.isFolder { folders.append(path) } else { out.append(path) }
            }
        }
        return out.sorted()
    }
}

/// Finds files by a few letters of their name or path, as quick open does.
public enum Fuzzy {
    public struct Match: Equatable, Sendable {
        public var path: String
        public var score: Int
    }

    /// How well the letters of a query fit a path, or nil where they are not all in
    /// it in order. Letters in the file's name, at the start of a word and in a row
    /// count more.
    public static func score(_ query: [UInt8], _ path: [UInt8]) -> Int? {
        guard !query.isEmpty else { return 0 }
        guard query.count <= path.count else { return nil }
        let nameStart = (path.lastIndex(of: 0x2F).map { $0 + 1 }) ?? 0
        // First in the name alone, which is what is mostly meant.
        if let inName = run(query, path, from: nameStart) { return inName + 40 - min(path.count / 8, 20) }
        guard let whole = run(query, path, from: 0) else { return nil }
        return whole - min(path.count / 8, 20)
    }

    private static func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte }

    private static func isBreak(_ byte: UInt8) -> Bool { byte == 0x2F || byte == 0x2E || byte == 0x5F || byte == 0x2D || byte == 0x20 }

    private static func run(_ query: [UInt8], _ path: [UInt8], from start: Int) -> Int? {
        var score = 0, at = start, last = -2
        for letter in query {
            var found = -1
            var index = at
            while index < path.count {
                if lower(path[index]) == letter { found = index; break }
                index += 1
            }
            guard found >= 0 else { return nil }
            score += 1
            if found == last + 1 { score += 6 }
            if found == start || isBreak(path[found - 1]) { score += 8 }
            else if path[found] >= 0x41, path[found] <= 0x5A { score += 5 }
            if found == start { score += 4 }
            last = found
            at = found + 1
        }
        return score
    }

    /// The best fits first. With no query, the paths as they are.
    public static func rank(_ query: String, in paths: [String], limit: Int = 50) -> [Match] {
        let letters = Array(query.lowercased().utf8).filter { $0 != 0x20 }
        guard !letters.isEmpty else { return paths.prefix(limit).map { Match(path: $0, score: 0) } }
        var found: [Match] = []
        for path in paths {
            if let score = score(letters, Array(path.utf8)) { found.append(Match(path: path, score: score)) }
        }
        found.sort { $0.score != $1.score ? $0.score > $1.score : ($0.path.count != $1.path.count ? $0.path.count < $1.path.count : $0.path < $1.path) }
        return Array(found.prefix(limit))
    }
}
