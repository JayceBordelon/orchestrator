import Foundation

/// What git says of a file against the last commit: the lasting record of what
/// changed in a project, whoever changed it.
public enum GitMark: String, Sendable, Equatable {
    case modified = "M", added = "A", deleted = "D", renamed = "R", untracked = "N"
    /// Left out by `.gitignore`. It has no letter: its row is only fainter.
    case ignored = ""

    public var words: String {
        switch self {
        case .modified: "Changed since the last commit"
        case .added: "New, added for the next commit"
        case .deleted: "Deleted since the last commit"
        case .renamed: "Renamed since the last commit"
        case .untracked: "New, not in any commit yet"
        case .ignored: "Left out by .gitignore"
        }
    }
}

public enum GitStatus {
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var mark: GitMark
        /// The name it had before, for a rename.
        public var from: String?
    }

    /// The answer of `git status --porcelain=v1 -z`, with paths from `root`.
    public static func parse(_ data: Data, root: String) -> [Entry] {
        var out: [Entry] = []
        let parts = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var index = 0
        while index < parts.count {
            let part = parts[index]
            index += 1
            guard part.count > 3 else { continue }
            let code = Array(part.prefix(2))
            var name = String(part.dropFirst(3))
            if name.hasSuffix("/") { name.removeLast() }
            let path = root + "/" + name
            var from: String?
            let mark: GitMark
            if code[0] == "R" || code[1] == "R" || code[0] == "C" {
                // The old name follows as an entry of its own.
                if index < parts.count { from = root + "/" + parts[index] }
                index += 1
                mark = .renamed
            } else if code[0] == "!" {
                mark = .ignored
            } else if code[0] == "?" {
                mark = .untracked
            } else if code[0] == "D" || code[1] == "D" {
                mark = .deleted
            } else if code[0] == "A" {
                mark = .added
            } else {
                mark = .modified
            }
            out.append(Entry(path: path, mark: mark, from: from))
        }
        return out
    }

    /// Nil where the folder is in no repository, or git did not answer in time.
    public static func read(_ root: String) -> [Entry]? {
        let environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "HOME": NSHomeDirectory(), "GIT_OPTIONAL_LOCKS": "0"]
        guard let top = Shell.output("/usr/bin/git", ["-C", root, "rev-parse", "--show-toplevel"], environment: environment, timeout: 3),
            let folder = String(data: top, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty,
            let data = Shell.output("/usr/bin/git", ["-C", root, "status", "--porcelain=v1", "-z", "--ignored"], environment: environment, timeout: 8)
        else { return nil }
        return parse(data, root: PathKey.canonical(folder))
    }
}
