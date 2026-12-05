import Foundation

/// A place in a file of the directory, for the editor to show.
public struct SourcePlace: Equatable, Hashable, Sendable, Codable {
    /// Relative to the directory.
    public var file: String
    public var line: Int
    public var column: Int?

    public init(file: String, line: Int, column: Int? = nil) {
        self.file = file
        self.line = line
        self.column = column
    }
}

/// One request an API test made, and what came back, as far as the runner says it.
public struct HTTPExchange: Equatable, Hashable, Sendable, Codable {
    public var method: String
    public var url: String
    public var status: Int?
    public var statusText: String?
    public var request: String?
    public var response: String?

    public init(method: String, url: String, status: Int? = nil, statusText: String? = nil, request: String? = nil, response: String? = nil) {
        self.method = method
        self.url = url
        self.status = status
        self.statusText = statusText
        self.request = request
        self.response = response
    }

    /// The path and query of the url, which says more than the port of a run.
    public var path: String {
        guard let parts = URLComponents(string: url), parts.host != nil else { return url }
        return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }
}

/// Why a test failed, in words a person reads first and the runner's own after.
public struct TestFailure: Equatable, Hashable, Sendable, Codable {
    /// One or two plain sentences.
    public var summary: String
    public var expected: String?
    public var actual: String?
    /// Where it failed, in the directory when it can be told.
    public var place: SourcePlace?
    /// What the runner said, with its colors taken out.
    public var detail: String

    public init(summary: String, expected: String? = nil, actual: String? = nil, place: SourcePlace? = nil, detail: String = "") {
        self.summary = summary
        self.expected = expected
        self.actual = actual
        self.place = place
        self.detail = detail
    }
}

/// One test, as it stands in a run.
public struct TestCase: Identifiable, Equatable, Hashable, Sendable, Codable {
    public enum State: String, Codable, Sendable { case running, passed, failed, skipped }

    /// The file and its titles, which stay the same from run to run.
    public var id: String { file + "\u{1F}" + title.joined(separator: "\u{1F}") }
    public var runner: TestRunner.Kind
    /// Relative to the directory.
    public var file: String
    /// The describe blocks and the name, outermost first.
    public var title: [String]
    public var line: Int?
    public var state: State
    public var seconds: Double?
    public var failure: TestFailure?
    public var exchanges: [HTTPExchange]

    public init(runner: TestRunner.Kind, file: String, title: [String], line: Int? = nil, state: State, seconds: Double? = nil, failure: TestFailure? = nil, exchanges: [HTTPExchange] = []) {
        self.runner = runner
        self.file = file
        self.title = title
        self.line = line
        self.state = state
        self.seconds = seconds
        self.failure = failure
        self.exchanges = exchanges
    }

    public var name: String { title.last ?? file }
}

/// What a runner said, one thing at a time.
public enum RunEvent: Equatable, Sendable {
    case begin(TestCase)
    case end(TestCase)
    /// A file that did not load, or an error outside any test.
    case problem(file: String?, TestFailure)
}

/// Reads the lines of the reporters in `Reporters`, of `go test -json` and of
/// `cargo test`, and makes paths relative to the directory.
public struct RunReader: Sendable {
    public let root: String
    /// The folder the runner ran in, relative to the root.
    public let base: String
    public let runner: TestRunner.Kind

    public init(root: String, base: String, runner: TestRunner.Kind) {
        self.root = root
        self.base = base
        self.runner = runner
    }

    /// A path of the runner's, relative to the directory.
    public func relative(_ path: String?) -> String {
        guard var path, !path.isEmpty else { return "" }
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        let standard = (root as NSString).standardizingPath
        let resolved = (path as NSString).standardizingPath
        if resolved.hasPrefix(standard + "/") { return String(resolved.dropFirst(standard.count + 1)) }
        // macOS names /tmp and /private/tmp alike.
        for (from, to) in [("/private", ""), ("", "/private")] where resolved.hasPrefix(from) {
            let other = to + resolved.dropFirst(from.count)
            if other.hasPrefix(standard + "/") { return String(other.dropFirst(standard.count + 1)) }
        }
        if path.hasPrefix("/") { return path }
        return base.isEmpty ? path : base + "/" + path
    }

    /// One line of an events file.
    public func event(_ line: Data) -> RunEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let kind = object["e"] as? String else { return nil }
        let file = relative(object["file"] as? String)
        let title = (object["title"] as? [Any])?.compactMap { $0 as? String } ?? []
        let line = (object["line"] as? NSNumber)?.intValue
        let error = object["error"] as? [String: Any]
        switch kind {
        case "begin":
            return .begin(TestCase(runner: runner, file: file, title: title, line: line, state: .running))
        case "end":
            let state = TestCase.State(rawValue: object["state"] as? String ?? "") ?? .failed
            var exchanges = (object["http"] as? [[String: Any]] ?? []).compactMap { item -> HTTPExchange? in
                guard let method = item["method"] as? String, let url = item["url"] as? String else { return nil }
                return HTTPExchange(method: method, url: url, status: (item["status"] as? NSNumber)?.intValue, statusText: (item["statusText"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    request: item["request"] as? String, response: item["response"] as? String)
            }
            // Playwright's toBeOK says what the server answered.
            if let message = error?["message"] as? String, let body = Self.responseText(RunnerText.text(message)), let last = exchanges.indices.last {
                exchanges[last].response = exchanges[last].response ?? body
            }
            var test = TestCase(runner: runner, file: file, title: title, line: line, state: state, seconds: (object["ms"] as? NSNumber).map { $0.doubleValue / 1000 }, exchanges: exchanges)
            if state == .failed { test.failure = failure(error, testFile: file, exchanges: exchanges) }
            return .end(test)
        case "error":
            return .problem(file: file.isEmpty ? nil : file, failure(error, testFile: file, exchanges: []))
        default:
            return nil
        }
    }

    /// The body after "Response text:" in a failure of Playwright's toBeOK.
    static func responseText(_ message: String) -> String? {
        guard let start = message.range(of: "Response text:") else { return nil }
        let rest = message[start.upperBound...]
        let body = rest.components(separatedBy: "\n\n").first ?? String(rest)
        let clean = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    func failure(_ error: [String: Any]?, testFile: String, exchanges: [HTTPExchange]) -> TestFailure {
        let message = RunnerText.text(error?["message"] as? String ?? "")
        let stack = RunnerText.text(error?["stack"] as? String ?? "")
        var place: SourcePlace?
        if let file = error?["file"] as? String, let line = (error?["line"] as? NSNumber)?.intValue {
            place = SourcePlace(file: relative(file), line: line, column: (error?["column"] as? NSNumber)?.intValue)
        }
        place = place ?? FailureWords.place(in: stack + "\n" + message, root: root, prefer: testFile, reader: self)
        let detail = stack.isEmpty || stack.contains(message.prefix(80)) ? (stack.isEmpty ? message : stack) : message + "\n\n" + stack
        return FailureWords.failure(message: message, expected: error?["expected"] as? String, actual: error?["actual"] as? String, place: place, detail: detail, exchanges: exchanges)
    }
}

/// Text of a terminal, as words: no colors, no carriage returns.
enum RunnerText {
    static let escapes = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]")

    static func text(_ text: String) -> String {
        let clean = escapes.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return clean.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
