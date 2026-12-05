import Foundation

/// Says a failure in plain words: what was expected and what came, where, and for an
/// API test the status that came back.
enum FailureWords {
    static func failure(message: String, expected: String?, actual: String?, place: SourcePlace?, detail: String, exchanges: [HTTPExchange]) -> TestFailure {
        var expected = expected.map(trim)
        var actual = actual.map(trim)
        if expected == nil || actual == nil, let pair = pair(in: message) {
            expected = expected ?? pair.expected
            actual = actual ?? pair.actual
        }
        if let given = expected, let came = actual, given.isEmpty && came.isEmpty {
            expected = nil
            actual = nil
        }
        return TestFailure(summary: summary(message, expected: expected, actual: actual, exchanges: exchanges), expected: expected, actual: actual, place: place, detail: detail)
    }

    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The first sentence that says something, without the runner's prefixes.
    static func summary(_ message: String, expected: String?, actual: String?, exchanges: [HTTPExchange]) -> String {
        let lines = message.split(separator: "\n").map { trim(String($0)) }.filter { !$0.isEmpty }
        var first = lines.first ?? "The test failed."
        for prefix in ["AssertionError: ", "Error: ", "AssertionError [ERR_ASSERTION]: ", "E   ", "E       "] where first.hasPrefix(prefix) {
            first = String(first.dropFirst(prefix.count))
        }
        // Matcher calls say nothing to a person: say what came instead.
        if first.hasPrefix("expect(") || first.hasPrefix("Expected values to be") || first.hasPrefix("assert ") || first.contains("Object.is equality") || first.hasPrefix("expected ") {
            if first.contains(".toBeOK()"), let status = exchanges.last(where: { $0.status != nil })?.status ?? status(in: message) {
                return "The request answered \(status) instead of a success."
            }
            if let expected, let actual, !expected.contains("\n"), !actual.contains("\n"), expected.count < 60, actual.count < 60 {
                return "Expected \(expected), got \(actual)."
            }
            if expected != nil || actual != nil { return "The value is not what the test expects." }
        }
        if first.lowercased().contains("timeout") || first.lowercased().contains("timed out") { return "It took too long: " + first }
        if first.count > 160 { first = String(first.prefix(157)) + "…" }
        return first
    }

    static func status(in message: String) -> Int? {
        guard let match = message.range(of: "(?:\u{2190}|<-)\\s*(\\d{3})", options: .regularExpression) else { return nil }
        return Int(message[match].filter(\.isNumber))
    }

    /// Expected and actual as runners print them in a message.
    static func pair(in message: String) -> (expected: String, actual: String)? {
        let patterns: [(String, Bool)] = [
            // jest, Playwright, vitest's toEqual: Expected / Received, actual second.
            ("Expected(?: value)?:\\s*(.+?)\\n\\s*Received(?: value)?:\\s*(.+?)(?:\\n|$)", true),
            // chai: expected 500 to be 200
            ("expected (.+?) to (?:be|equal|deeply equal|strictly equal|eql|have status) (.+?)(?: //.*)?$", false),
            // cargo: left / right, the left is what came.
            ("left:\\s*(.+?)\\n\\s*right:\\s*(.+?)(?:\\n|$)", false),
            // go: got / want
            ("got:?\\s*(.+?),?\\s+want(?:ed)?:?\\s*(.+?)$", false),
            // pytest and plain asserts: assert left == right, the left is what came.
            ("assert (.+?) == (.+?)(?:\\n|$)", false),
            // node:assert: 500 !== 200
            ("^\\s*(.+?) !== (.+?)\\s*$", false),
        ]
        for (pattern, expectedFirst) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
                let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
                let one = Range(match.range(at: 1), in: message), let two = Range(match.range(at: 2), in: message)
            else { continue }
            let first = trim(String(message[one])), second = trim(String(message[two]))
            return expectedFirst ? (first, second) : (second, first)
        }
        return nil
    }

    static let frames = try! NSRegularExpression(pattern: "(?:file://)?((?:/|\\.{0,2}/?)[^\\s():'\"]+?\\.[A-Za-z]{1,5}):(\\d+)(?::(\\d+))?")

    /// The first place of the directory in a stack, the test's own file first.
    static func place(in stack: String, root: String, prefer: String, reader: RunReader) -> SourcePlace? {
        var places: [SourcePlace] = []
        for match in frames.matches(in: stack, range: NSRange(stack.startIndex..., in: stack)) {
            guard let path = Range(match.range(at: 1), in: stack), let line = Range(match.range(at: 2), in: stack).flatMap({ Int(stack[$0]) }) else { continue }
            let file = reader.relative(String(stack[path]))
            guard !file.hasPrefix("/"), !file.contains("node_modules/"), !file.hasPrefix("..") else { continue }
            let column = Range(match.range(at: 3), in: stack).flatMap { Int(stack[$0]) }
            places.append(SourcePlace(file: file, line: line, column: column))
        }
        return places.first { $0.file == prefer } ?? places.first
    }
}

/// `go test -json`: one object a line, with the tests' output in between.
public struct GoTestLines: Sendable {
    let reader: RunReader
    /// What each test printed, by package and name.
    var output: [String: String] = [:]
    /// The module's name in go.mod of the folder it runs in.
    let module: String?

    public init(reader: RunReader) {
        self.reader = reader
        let folder = reader.base.isEmpty ? reader.root : (reader.root as NSString).appendingPathComponent(reader.base)
        module = ProjectFacts.packages(in: folder, relative: reader.base, files: ["go.mod"]).first { $0.language == .go }?.name
    }

    public mutating func read(_ line: Data) -> [RunEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let action = object["Action"] as? String else { return [] }
        let package = object["Package"] as? String ?? ""
        let folder = folderOf(package)
        guard let name = object["Test"] as? String else {
            if action == "fail", let text = output[package], !text.isEmpty {
                return [.problem(file: folder.isEmpty ? nil : folder, failure(text, folder: folder))]
            }
            if action == "output" { output[package, default: ""] += object["Output"] as? String ?? "" }
            return []
        }
        let key = package + "\u{1F}" + name
        let title = name.split(separator: "/").map(String.init)
        let file = folder.isEmpty ? package : folder
        switch action {
        case "run":
            return [.begin(TestCase(runner: .goTest, file: file, title: title, state: .running))]
        case "output":
            output[key, default: ""] += object["Output"] as? String ?? ""
            return []
        case "pass", "fail", "skip":
            let text = output[key] ?? ""
            var test = TestCase(runner: .goTest, file: file, title: title, state: action == "pass" ? .passed : action == "skip" ? .skipped : .failed, seconds: (object["Elapsed"] as? NSNumber)?.doubleValue)
            if action == "fail" {
                test.failure = failure(text, folder: folder)
                if let place = test.failure?.place { test.file = place.file }
            }
            output[key] = nil
            return [.end(test)]
        default:
            return []
        }
    }

    /// The folder of a package of the module, by the module's name in go.mod.
    func folderOf(_ package: String) -> String {
        guard let module else { return "" }
        if package == module { return reader.base }
        if package.hasPrefix(module + "/") {
            let inside = String(package.dropFirst(module.count + 1))
            return reader.base.isEmpty ? inside : reader.base + "/" + inside
        }
        return ""
    }

    func failure(_ text: String, folder: String) -> TestFailure {
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("=== ") && !$0.hasPrefix("--- ") && !$0.hasPrefix("FAIL") && !$0.hasPrefix("ok ") }
        let body = lines.joined(separator: "\n")
        var place: SourcePlace?
        var message = body
        // "    users_test.go:21: got 500, want 200"
        if let match = body.range(of: "([A-Za-z0-9_./-]+_test\\.go|[A-Za-z0-9_./-]+\\.go):(\\d+):", options: .regularExpression) {
            let found = String(body[match]).dropLast()
            let parts = found.split(separator: ":")
            if parts.count == 2, let line = Int(parts[1]) {
                let name = String(parts[0])
                place = SourcePlace(file: folder.isEmpty ? name : folder + "/" + (name as NSString).lastPathComponent, line: line)
            }
            message = String(body[match.upperBound...])
        }
        return FailureWords.failure(message: FailureWords.trim(message), expected: nil, actual: nil, place: place, detail: body, exchanges: [])
    }
}

/// The plain lines of `cargo test`: `test name ... ok` as tests end, and each failure's
/// output after the run.
public struct CargoLines: Sendable {
    let reader: RunReader
    var failing: [String: TestCase] = [:]
    var current: String?
    var buffer = ""

    public init(reader: RunReader) { self.reader = reader }

    public mutating func read(_ text: String) -> [RunEvent] {
        let line = RunnerText.text(text)
        if let current {
            if line.hasPrefix("---- ") || line == "failures:" || line.hasPrefix("test result:") {
                let events = finish(current)
                self.current = nil
                return events + read(text)
            }
            buffer += line + "\n"
            return []
        }
        if line.hasPrefix("---- "), line.hasSuffix(" stdout ----") {
            current = String(line.dropFirst(5).dropLast(12))
            buffer = ""
            return []
        }
        guard line.hasPrefix("test "), let dots = line.range(of: " ... ") else { return [] }
        let name = String(line[line.index(line.startIndex, offsetBy: 5)..<dots.lowerBound])
        let verdict = String(line[dots.upperBound...]).trimmingCharacters(in: CharacterSet.whitespaces)
        let title = name.components(separatedBy: "::")
        let file = reader.base.isEmpty ? "src" : reader.base + "/src"
        let state: TestCase.State = verdict.hasPrefix("ok") ? .passed : verdict.hasPrefix("ignored") ? .skipped : .failed
        let test = TestCase(runner: .cargoTest, file: file, title: title, state: state)
        if state == .failed {
            failing[name] = test
            return []
        }
        return [.end(test)]
    }

    /// What is left at the end of the output.
    public mutating func close() -> [RunEvent] {
        var events: [RunEvent] = []
        if let current { events += finish(current) }
        current = nil
        for (_, test) in failing.sorted(by: { $0.key < $1.key }) {
            var test = test
            test.failure = FailureWords.failure(message: "The test failed.", expected: nil, actual: nil, place: nil, detail: "", exchanges: [])
            events.append(.end(test))
        }
        failing = [:]
        return events
    }

    mutating func finish(_ name: String) -> [RunEvent] {
        var test = failing.removeValue(forKey: name) ?? TestCase(runner: .cargoTest, file: reader.base, title: name.components(separatedBy: "::"), state: .failed)
        let body = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        var place: SourcePlace?
        var message = body
        // thread 'tests::adds' panicked at src/lib.rs:12:9:
        if let match = body.range(of: "panicked at ([^:\\s]+):(\\d+):(\\d+)", options: .regularExpression) {
            let parts = body[match].dropFirst("panicked at ".count).split(separator: ":")
            if parts.count >= 2, let line = Int(parts[1]) {
                let file = reader.base.isEmpty ? String(parts[0]) : reader.base + "/" + parts[0]
                place = SourcePlace(file: file, line: line, column: parts.count > 2 ? Int(parts[2]) : nil)
                test.file = file
            }
            message = body[match.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ":\n "))
        }
        test.failure = FailureWords.failure(message: message, expected: nil, actual: nil, place: place, detail: body, exchanges: [])
        buffer = ""
        return [.end(test)]
    }
}
