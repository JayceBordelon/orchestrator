import Foundation

/// Something wrong with the app in the preview, said in plain words.
public struct LiveProblem: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        /// The dev server could not build a file.
        case build
        /// The page threw, or wrote an error to its console.
        case page
    }

    public var source: Source
    /// One short sentence: what is wrong and where.
    public var title: String
    /// The message as the tool said it, cleaned, a few lines at most.
    public var detail: String
    /// The file, relative to the app's folder where it is inside it.
    public var file: String?
    public var line: Int?

    public init(source: Source, title: String, detail: String, file: String? = nil, line: Int? = nil) {
        self.source = source
        self.title = title
        self.detail = detail
        self.file = file
        self.line = line
    }
}

/// Reads what a dev server prints, line by line, and keeps the build problem it says
/// now. A line that says the build is good again clears it.
public struct ServerOutput {
    public let root: URL
    public private(set) var problem: LiveProblem?
    /// The last lines, cleaned, for the log the pane shows.
    public private(set) var tail: [String] = []
    /// What the server said it listens on, if it said so.
    public private(set) var said: URL?
    /// Vite 8 said another dev server of this checkout runs, at this address.
    public private(set) var otherServer: URL?
    /// The server said its port is taken.
    public private(set) var portTaken = false
    private var partial = ""
    private var block: [String] = []
    static let tailMost = 400
    static let blockMost = 24

    public init(root: URL) { self.root = root }

    /// A new run of the server: what the last one said is over, its log stays.
    public mutating func restart() {
        problem = nil
        portTaken = false
        otherServer = nil
        said = nil
        block = []
        partial = ""
    }

    /// Takes a chunk of output. Says whether the problem changed.
    @discardableResult
    public mutating func take(_ data: Data) -> Bool {
        take(String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    public mutating func take(_ text: String) -> Bool {
        let before = problem
        partial += text
        var lines = partial.components(separatedBy: "\n")
        partial = lines.removeLast()
        for raw in lines { line(Self.clean(raw)) }
        // The block may go on in the next chunk: what it says so far is the problem now.
        if !block.isEmpty { problem = Self.problem(block, root: root) }
        return before != problem
    }

    private mutating func line(_ line: String) {
        tail.append(line)
        if tail.count > Self.tailMost { tail.removeFirst(tail.count - Self.tailMost) }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if said == nil, let url = Self.listening(trimmed) { said = url }
        if trimmed.contains("Found another Vite dev process"), let range = trimmed.range(of: #"https?://[^\s)]+"#, options: .regularExpression) {
            otherServer = URL(string: String(trimmed[range]))
        }
        if trimmed.contains("EADDRINUSE") || trimmed.range(of: #"Port \d+ is (in use|already in use)"#, options: .regularExpression) != nil {
            portTaken = true
        }
        if Self.isGood(trimmed) {
            if !block.isEmpty { close() }
            problem = nil
            return
        }
        // A header names the file and the message follows on the next lines, which may
        // look like a start of their own ("⨯ ./app/page.tsx" then "Module not found").
        if Self.isErrorStart(trimmed), block.isEmpty || block.count >= 3 {
            if !block.isEmpty { close() }
            block = [trimmed]
            return
        }
        guard !block.isEmpty else { return }
        // A blank line does not end it: tools put one between the header and the place.
        if Self.isLogLine(trimmed) || block.count >= Self.blockMost {
            close()
            return
        }
        if !trimmed.isEmpty { block.append(line) }
    }

    private mutating func close() {
        let lines = block
        block = []
        guard !lines.isEmpty else { return }
        problem = Self.problem(lines, root: root)
    }

    // MARK: Reading the words of the tools

    /// Colors, cursor moves and the carriage returns of spinners go.
    public static func clean(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\x{1B}\][^\x{07}]*\x{07}"#, with: "", options: .regularExpression)
        if let last = out.components(separatedBy: "\r").last(where: { !$0.isEmpty }) { out = last } else { out = "" }
        return String(out.unicodeScalars.filter { $0 == "\t" || $0.value >= 0x20 })
    }

    static func listening(_ line: String) -> URL? {
        guard line.contains("Local") || line.contains("localhost") || line.contains("127.0.0.1") || line.contains("ready") else { return nil }
        guard let range = line.range(of: #"https?://(localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0):\d+[^\s]*"#, options: .regularExpression) else { return nil }
        return URL(string: String(line[range]))
    }

    /// A line that says the app built again, so a build problem is over.
    static func isGood(_ line: String) -> Bool {
        let good = [
            #"^\[vite\] (\(client\) )?(hmr update|page reload|✨|hot updated)"#, #"hmr update "#, #"^✓ Compiled"#, #"^✓ Ready"#,
            #"^(\d\d:\d\d:\d\d )?\[(watch|vite)\] (hmr update|page reload|update)"#, #"Compiled successfully"#, #"^✔ Vite server (built|hmr)"#,
        ]
        return good.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    static func isErrorStart(_ line: String) -> Bool {
        let starts = [
            #"Internal server error"#, #"Pre-transform error"#, #"^⨯ "#, #"^x "#, #"^\[ERROR\]"#, #"^(\d\d:\d\d:\d\d )?\[ERROR\]"#,
            #"^error[ :]"#, #"^Error:"#, #"^ERROR "#, #"Failed to compile"#, #"Module not found"#, #"Transform failed"#, #"SyntaxError"#,
            #"error TS\d+"#, #"^\[plugin:"#, #"Failed to resolve import"#, #"^ ERROR "#, #"Build failed"#,
            // Next 16 says the page's build error as the browser had it, its place first.
            #"^\[browser\] \S+\.(tsx|ts|jsx|js|mdx|css)(:\d+)*$"#,
        ]
        return starts.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    /// A line of the server's own log, which ends the block of an error.
    static func isLogLine(_ line: String) -> Bool {
        let logs = [#"^(\d{1,2}:\d\d:\d\d( [AP]M)? )?\[vite\]"#, #"^[✓○●◐▲] "#, #"^(GET|POST|HEAD) /"#, #"^\d\d:\d\d:\d\d \["#]
        return logs.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    /// A path: segments of name characters, where a whole (group) is one too, then an
    /// extension of the web, then maybe :line:column or (line,column).
    static let fileShape =
        #"((?:/|\./|\.\./)?(?:(?:\([\w@.\-]+\)|[\w@.\-\[\]+$])+/)*(?:\([\w@.\-]+\)|[\w@.\-\[\]+$])+\.(?:tsx|ts|jsx|js|mjs|cjs|vue|svelte|astro|css|scss|sass|less|mdx|md|html))(?:[:(](\d+)(?:[:,](\d+))?\)?)?"#

    /// The first file named in the lines, and its line where one is given.
    static func place(_ lines: [String], root: URL) -> (String, Int?)? {
        guard let regex = try? NSRegularExpression(pattern: fileShape) else { return nil }
        var best: (String, Int?)?
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            for match in regex.matches(in: line, range: range) {
                guard let pathRange = Range(match.range(at: 1), in: line) else { continue }
                var path = String(line[pathRange])
                if path.contains("node_modules") || path.hasPrefix("http") { continue }
                let number = Range(match.range(at: 2), in: line).flatMap { Int(line[$0]) }
                let rootPath = root.resolvingSymlinksInPath().path + "/"
                for prefix in [rootPath, root.path + "/", "/private" + rootPath] where path.hasPrefix(prefix) { path = String(path.dropFirst(prefix.count)) }
                if path.hasPrefix("./") { path = String(path.dropFirst(2)) }
                if path.hasPrefix("/") { path = String(path.dropFirst()) }
                if best == nil || (best?.1 == nil && number != nil && best?.0 == path) { best = (path, number) }
                if number != nil { return (path, number) }
            }
        }
        // "src/App.tsx: Unexpected token (12:4)": the line comes after the message.
        if let found = best, found.1 == nil, let first = lines.first,
            let range = first.range(of: #"\((\d+):(\d+)\)"#, options: .regularExpression)
        {
            let number = first[range].dropFirst().split(separator: ":").first.flatMap { Int($0) }
            return (found.0, number)
        }
        return best
    }

    /// The plain sentence for an error block.
    static func problem(_ lines: [String], root: URL) -> LiveProblem {
        let text = lines.joined(separator: "\n")
        let detail = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(10).joined(separator: "\n")
        let place = place(lines, root: root)
        let file = place?.0, line = place?.1
        let at = file.map { " in \($0)" } ?? ""
        let atLine = line.map { ", line \($0)" } ?? ""
        func first(_ pattern: String) -> String? {
            guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
            let found = String(text[range])
            guard let regex = try? NSRegularExpression(pattern: pattern),
                let match = regex.firstMatch(in: found, range: NSRange(found.startIndex..., in: found)), match.numberOfRanges > 1,
                let group = Range(match.range(at: 1), in: found)
            else { return found }
            return String(found[group])
        }
        var title: String
        if let missing = first(#"Failed to resolve import "([^"]+)""#) ?? first(#"Can't resolve '([^']+)'"#) ?? first(#"Cannot find module '([^']+)'"#)
            ?? first(#"Could not resolve "([^"]+)""#)
        {
            title = "Can't find \(missing)\(file.map { ", imported in \($0)" } ?? "")"
        } else if let name = first(#"(\w+) is not defined"#) {
            title = "\(name) is not defined\(at)\(atLine)"
        } else if let message = first(#"error TS\d+: (.+)"#) {
            title = "Type error\(at)\(atLine): \(message)"
        } else if text.range(of: #"Unexpected token|Expected |SyntaxError|Parse error|Unterminated|Unexpected end|Transform failed|parse error|Expression expected|Parsing ecmascript source code failed"#, options: .regularExpression) != nil {
            title = "Syntax error\(at)\(atLine)"
        } else if let message = first(#"(?:Error|error):\s+(.+)"#), !message.isEmpty {
            title = "\(message.trimmingCharacters(in: .whitespaces))\(file == nil ? "" : at)"
        } else {
            title = "The app did not build\(at)\(atLine)"
        }
        if title.count > 160 { title = String(title.prefix(157)) + "…" }
        return LiveProblem(source: .build, title: title, detail: detail, file: file, line: line)
    }
}
