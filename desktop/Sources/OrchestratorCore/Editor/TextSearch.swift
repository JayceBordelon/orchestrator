import Foundation

/// Finds a text in the files of a project: with ripgrep where it is installed, and by
/// reading the files itself where it is not.
public enum TextSearch {
    public struct Hit: Equatable, Sendable, Identifiable {
        /// The file, from the project's root.
        public var path: String
        public var line: Int
        /// The line as it is, without the space around it, cut where it is very long.
        public var text: String
        public var id: String { "\(path):\(line)" }

        public init(path: String, line: Int, text: String) {
            self.path = path
            self.line = line
            self.text = text
        }
    }

    public static let most = 200
    static let places = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]

    /// ripgrep, where it is installed.
    public static var ripgrep: String? { places.first { FileManager.default.isExecutableFile(atPath: $0) } }

    /// The lines that have the text, in the files' order, at most `limit`. Capitals
    /// count only where the query has one. `files` are the project's files from its
    /// root, for the search that reads them itself.
    public static func search(_ query: String, root: String, files: [String], limit: Int = most, ripgrep: String? = TextSearch.ripgrep) -> [Hit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        if let ripgrep, let found = with(ripgrep, query, root: root, limit: limit) { return found }
        return reading(query, root: root, files: files, limit: limit)
    }

    static func with(_ ripgrep: String, _ query: String, root: String, limit: Int) -> [Hit]? {
        let arguments = [
            "--line-number", "--no-heading", "--color", "never", "--fixed-strings", "--smart-case", "--max-count", "20",
            "--max-columns", "400", "--max-columns-preview", "--max-filesize", "2M", "--sort", "path", "--", query, ".",
        ]
        guard let data = Shell.output(ripgrep, ["--null"] + arguments, environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"], timeout: 10, directory: root)
        else { return nil }
        var hits: [Hit] = []
        // Each line is: path, a zero byte, the line's number, a colon, the line.
        for record in data.split(separator: 0x0A) {
            guard let zero = record.firstIndex(of: 0), let path = String(data: Data(record[record.startIndex..<zero]), encoding: .utf8) else { continue }
            let rest = record[record.index(after: zero)...]
            guard let colon = rest.firstIndex(of: 0x3A), let line = Int(String(decoding: rest[rest.startIndex..<colon], as: UTF8.self)) else { continue }
            let text = String(decoding: rest[rest.index(after: colon)...], as: UTF8.self)
            hits.append(Hit(path: path.hasPrefix("./") ? String(path.dropFirst(2)) : path, line: line, text: shown(text)))
            if hits.count >= limit { break }
        }
        return hits
    }

    static func reading(_ query: String, root: String, files: [String], limit: Int) -> [Hit] {
        let exact = query.contains { $0.isUppercase }
        let needle = exact ? query : query.lowercased()
        var hits: [Hit] = []
        for file in files.sorted() {
            guard case let .text(text) = FileText.read(root + "/" + file) else { continue }
            var inFile = 0
            for (index, line) in TextLines(text).lines.enumerated() where (exact ? line : line.lowercased()).contains(needle) {
                hits.append(Hit(path: file, line: index + 1, text: shown(line)))
                inFile += 1
                if hits.count >= limit { return hits }
                if inFile >= 20 { break }
            }
        }
        return hits
    }

    static func shown(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 240 ? String(trimmed.prefix(240)) + "…" : trimmed
    }
}
