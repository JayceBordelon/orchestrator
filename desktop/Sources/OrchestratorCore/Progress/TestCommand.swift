import Darwin
import Foundation

/// The program a step runs, where, with what, and how its results are read.
public struct TestCommand: Equatable, Sendable {
    public enum Reading: Equatable, Sendable { case events, goJSON, cargoLines }

    public var executable: String
    public var arguments: [String]
    /// Absolute.
    public var directory: String
    public var environment: [String: String]
    public var reading: Reading
    /// Folders put before the PATH it gets, as the bin of the Node that `.nvmrc` names.
    public var pathFirst: [String] = []

    /// As a person would type it, for the log and the pane.
    public var line: String {
        let words = [executable == "/usr/bin/env" ? nil : executable].compactMap { $0 } + arguments
        return words.enumerated().map { index, word in
            // The tool by its name, and the run's own files by theirs.
            var said = index == 0 && word.hasPrefix("/") ? (word as NSString).lastPathComponent : word
            if let equals = said.firstIndex(of: "="), said[said.index(after: equals)...].hasPrefix("/"), said.contains("/orch-tests-") {
                said = String(said[...equals]) + (String(said[said.index(after: equals)...]) as NSString).lastPathComponent
            }
            return said.contains(" ") || said.isEmpty ? "'\(said)'" : said
        }.joined(separator: " ")
    }

    /// Builds the command of a step. `folder` is the run's own, where its reporter, its
    /// temporary files and its database go.
    public static func make(_ step: RunStep, root: String, folder: URL, events: URL, port: Int) throws -> TestCommand {
        let runner = step.runner
        let directory = runner.path.isEmpty ? root : (root as NSString).appendingPathComponent(runner.path)
        let reporter = try Reporters.write(runner.kind, into: folder)?.path
        let local: ([String]) -> [String] = { files in
            files.map { file in
                let inside = runner.path.isEmpty ? file : String(file.dropFirst(min(file.count, runner.path.count + 1)))
                return inside
            }
        }
        var environment = Isolation.environment(root: root, directory: directory, folder: folder, port: port)
        environment[Reporters.eventsVariable] = events.path
        var command = TestCommand(executable: "/usr/bin/env", arguments: [], directory: directory, environment: environment, reading: .events)
        func node(_ tool: String) -> [String] {
            if let found = Isolation.nodeBinary(tool, from: directory, root: root) { return [found] }
            return ["npx", "--no-install", tool]
        }
        switch runner.kind {
        case .vitest:
            var arguments = node("vitest")
            switch step.scope {
            case .related(let files): arguments += ["related", "--run"] + local(files)
            case .files(let files): arguments += ["run"] + local(files)
            case .project(let name): arguments += ["run", "--project", name]
            default: arguments += ["run"]
            }
            arguments += ["--reporter=\(reporter ?? "")", "--passWithNoTests", "--watch=false"]
            command.arguments = arguments
        case .jest:
            var arguments = node("jest") + ["--ci", "--reporters=\(reporter ?? "")", "--passWithNoTests", "--testLocationInResults"]
            switch step.scope {
            case .related(let files): arguments += ["--findRelatedTests"] + local(files)
            case .files(let files): arguments += ["--runTestsByPath"] + local(files)
            default: break
            }
            command.arguments = arguments
        case .playwright:
            // The project's own script when it has one: it may set ports and a database first.
            var arguments = runner.script.map { ["npm", "run", "--silent", $0, "--"] } ?? (node("playwright") + ["test"])
            arguments += ["--reporter=\(reporter ?? "")"]
            if case .files(let files) = step.scope { arguments += local(files) }
            command.arguments = arguments
            // Playwright writes each API request to the test's output with this on.
            command.environment["DEBUG"] = "pw:api"
        case .nodeTest:
            var arguments = ["node", "--test", "--test-reporter=\(reporter ?? "")"]
            if case .files(let files) = step.scope { arguments += local(files) }
            command.arguments = arguments
        case .pytest:
            command.arguments = [Isolation.python(from: directory, root: root), "-m", "pytest", "-p", "orchestrator_pytest", "-p", "no:cacheprovider", "-q"]
            if case .files(let files) = step.scope { command.arguments += local(files) }
            command.environment["PYTHONPATH"] = [folder.path, environment["PYTHONPATH"]].compactMap { $0 }.joined(separator: ":")
            command.environment["PYTHONDONTWRITEBYTECODE"] = "1"
        case .goTest:
            command.arguments = ["go", "test", "-json"]
            if case .packages(let folders) = step.scope { command.arguments += folders } else { command.arguments += ["./..."] }
            command.reading = .goJSON
        case .cargoTest:
            command.arguments = ["cargo", "test", "--no-fail-fast"]
            if case .packages(let crates) = step.scope { command.arguments += crates.flatMap { ["-p", $0] } }
            command.reading = .cargoLines
            command.environment["CARGO_TARGET_DIR"] = nil
        }
        command.pathFirst = NodeVersion.bin(from: directory, root: root).map { [$0] } ?? []
        return command
    }
}

/// The Node a project asks for in `.nvmrc` or `.node-version`, among those nvm, fnm or
/// Homebrew installed. Nil where it names none or that one is not there.
public enum NodeVersion {
    public static func wanted(from directory: String, root: String) -> String? {
        var place = directory
        while true {
            for name in [".nvmrc", ".node-version"] {
                if let text = try? String(contentsOfFile: (place as NSString).appendingPathComponent(name), encoding: .utf8) {
                    let word = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    if !word.isEmpty { return word }
                }
            }
            if place == root || place == "/" || !place.hasPrefix(root) { return nil }
            place = (place as NSString).deletingLastPathComponent
        }
    }

    /// Installed Nodes: their version and bin folder.
    static func installed(home: String = NSHomeDirectory()) -> [(version: [Int], bin: String)] {
        var found: [(version: [Int], bin: String)] = []
        let manager = FileManager.default
        let places: [(String, String)] = [("\(home)/.nvm/versions/node", "bin"), ("\(home)/.local/share/fnm/node-versions", "installation/bin"), ("\(home)/Library/Application Support/fnm/node-versions", "installation/bin")]
        for (folder, inside) in places {
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
                let bin = "\(folder)/\(name)/\(inside)"
                if manager.isExecutableFile(atPath: bin + "/node") { found.append((numbers(name), bin)) }
            }
        }
        for prefix in ["/opt/homebrew/opt", "/usr/local/opt"] {
            for name in (try? manager.contentsOfDirectory(atPath: prefix)) ?? [] where name.hasPrefix("node@") {
                let bin = "\(prefix)/\(name)/bin"
                if manager.isExecutableFile(atPath: bin + "/node") { found.append((numbers(String(name.dropFirst(5))), bin)) }
            }
        }
        return found
    }

    static func numbers(_ text: String) -> [Int] {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").compactMap { Int($0) }
    }

    /// The newest installed Node that fits what the project names: "24", "v24.6", "22.22.0".
    public static func bin(from directory: String, root: String, installed: [(version: [Int], bin: String)]? = nil) -> String? {
        guard let wanted = wanted(from: directory, root: root) else { return nil }
        let asked = numbers(wanted)
        guard !asked.isEmpty else { return nil }
        let fitting = (installed ?? Self.installed()).filter { Array($0.version.prefix(asked.count)) == asked }
        return fitting.max { $0.version.lexicographicallyPrecedes($1.version) }?.bin
    }
}

/// What makes a run its own: a port chosen now, its own temporary folder, a database
/// file of its own where the project keeps one in a file, and no color or watching.
public enum Isolation {
    public static func environment(root: String, directory: String, folder: URL, port: Int) -> [String: String] {
        let temporary = folder.appendingPathComponent("tmp")
        try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        var environment: [String: String] = [
            "PORT": String(port), "HOST": "127.0.0.1", "BASE_URL": "http://127.0.0.1:\(port)", "PLAYWRIGHT_BASE_URL": "http://127.0.0.1:\(port)",
            "API_URL": "http://127.0.0.1:\(port)", "CI": "1", "FORCE_COLOR": "0", "NO_COLOR": "1", "TMPDIR": temporary.path + "/",
            "NODE_ENV": "test", "ORCHESTRATOR_RT_TEST_PORT": String(port),
        ]
        for (name, value) in databases(root: root, directory: directory, folder: folder) { environment[name] = value }
        return environment
    }

    static let fileDatabaseNames = ["DB_PATH", "DATABASE_PATH", "SQLITE_PATH", "DB_FILE", "SQLITE_FILE", "DATABASE_FILE"]

    /// Where the project's env files keep a database in a file, a fresh one in the run's
    /// folder. A server database is left as it is.
    static func databases(root: String, directory: String, folder: URL) -> [String: String] {
        var found: [String: String] = [:]
        let file = folder.appendingPathComponent("test.db").path
        for place in Set([directory, root]) {
            for name in [".env.test", ".env.test.local", ".env", ".env.local", ".env.example"] {
                guard let text = try? String(contentsOfFile: (place as NSString).appendingPathComponent(name), encoding: .utf8) else { continue }
                for raw in text.split(separator: "\n") {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
                    let key = String(line[..<equals]).replacingOccurrences(of: "export ", with: "").trimmingCharacters(in: .whitespaces)
                    let value = String(line[line.index(after: equals)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                    if fileDatabaseNames.contains(key) { found[key] = file }
                    if key == "DATABASE_URL", value.hasPrefix("file:") || value.hasPrefix("sqlite:") {
                        found[key] = value.hasPrefix("file:") ? "file:" + file : "sqlite:///" + file
                    }
                }
            }
        }
        return found
    }

    /// A tool of the package's own, in node_modules/.bin from its folder up to the root.
    static func nodeBinary(_ tool: String, from directory: String, root: String) -> String? {
        var place = directory
        while true {
            let candidate = (place as NSString).appendingPathComponent("node_modules/.bin/\(tool)")
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            if place == root || place == "/" || !place.hasPrefix(root) { return nil }
            place = (place as NSString).deletingLastPathComponent
        }
    }

    /// The project's virtual environment when it has one.
    static func python(from directory: String, root: String) -> String {
        for place in [directory, root] {
            for venv in [".venv", "venv"] {
                let candidate = (place as NSString).appendingPathComponent("\(venv)/bin/python")
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return "python3"
    }

    /// A port nobody listens on now, from the system.
    public static func freePort() -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return 0 }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0 }
        }
        return bound ? Int(UInt16(bigEndian: address.sin_port)) : 0
    }
}
