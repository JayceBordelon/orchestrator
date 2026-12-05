import Foundation

/// One command of a run: a runner, what of it runs, and why.
public struct RunStep: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        /// The whole suite of the runner.
        case all
        /// The tests that import these files (relative to the directory), or are them.
        case related([String])
        /// These test files.
        case files([String])
        /// These packages of Go, or crates of Rust, by folder or name.
        case packages([String])
        /// One project of the runner's config, whole (Vitest's `--project`).
        case project(String)
    }

    public var runner: TestRunner
    public var scope: Scope
    /// Said under the run: "Tests that use src/routes/todos.ts".
    public var reason: String

    public init(runner: TestRunner, scope: Scope, reason: String) {
        self.runner = runner
        self.scope = scope
        self.reason = reason
    }
}

/// Chooses the tests for the files an agent changed: the related tests of each unit
/// runner first, then the end to end tests that touch the changed routes, or the whole
/// end to end suite when that can not be told.
public enum TestPlanner {
    public static func plan(changed: [String], facts: ProjectFacts, runners: [TestRunner]) -> [RunStep] {
        let kinds = Dictionary(changed.map { ($0, ChangeKind.of($0, in: facts)) }) { first, _ in first }
        let relevant = changed.filter { kinds[$0]?.runsTests == true }
        guard !relevant.isEmpty else { return [] }
        var steps: [RunStep] = []
        for runner in runners where runner.role == .unit {
            let mine = relevant.filter { file in
                runner.path.isEmpty || file.hasPrefix(runner.path + "/")
            }.filter { language(of: $0) == language(of: runner.kind) }
            guard !mine.isEmpty else { continue }
            steps.append(unit(runner, mine, facts: facts))
            // Tests that ask a running server import none of its files: a server change runs them whole.
            let serves = mine.contains { kinds[$0] == .backend || kinds[$0] == .shared }
            for project in runner.projects where serves && apiProjects.contains(project.lowercased()) {
                steps.append(RunStep(runner: runner, scope: .project(project), reason: "The \(project) tests, against a running server"))
            }
        }
        for runner in runners where runner.role == .e2e {
            let inside = relevant.filter { runner.path.isEmpty || $0.hasPrefix(runner.path + "/") || facts.packages.count > 1 }
            guard !inside.isEmpty else { continue }
            steps.append(e2e(runner, changed: inside, kinds: kinds, facts: facts))
        }
        return steps
    }

    /// Names of Vitest projects that test a server over HTTP.
    static let apiProjects: Set<String> = ["api", "http", "server", "integration", "int", "backend"]

    enum Language { case script, python, go, rust, other }

    static func language(of file: String) -> Language {
        switch (file as NSString).pathExtension.lowercased() {
        case "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts", "vue", "svelte", "json": .script
        case "py": .python
        case "go": .go
        case "rs": .rust
        case "sql", "prisma": .script
        default: .other
        }
    }

    static func language(of kind: TestRunner.Kind) -> Language {
        switch kind {
        case .vitest, .jest, .playwright, .nodeTest: .script
        case .pytest: .python
        case .goTest: .go
        case .cargoTest: .rust
        }
    }

    static func unit(_ runner: TestRunner, _ files: [String], facts: ProjectFacts) -> RunStep {
        let named = files.count == 1 ? files[0] : "\(files.count) changed files"
        switch runner.kind {
        case .vitest, .jest:
            // A schema or migration is imported by nothing: everything may use it.
            if files.contains(where: { ["sql", "prisma"].contains(($0 as NSString).pathExtension) }) {
                return RunStep(runner: runner, scope: .all, reason: "All unit tests, the database changed")
            }
            return RunStep(runner: runner, scope: .related(files), reason: "Tests that use \(named)")
        case .nodeTest, .pytest:
            let tests = TestFiles.related(to: files, runner: runner, facts: facts)
            if tests.isEmpty { return RunStep(runner: runner, scope: .all, reason: "All tests, none names \(named)") }
            return RunStep(runner: runner, scope: .files(tests), reason: "Tests that use \(named)")
        case .goTest:
            let folders = Set(files.map { ($0 as NSString).deletingLastPathComponent }).map { folder -> String in
                let inside = runner.path.isEmpty ? folder : String(folder.dropFirst(min(folder.count, runner.path.count + 1)))
                return inside.isEmpty ? "." : "./" + inside
            }.sorted()
            return RunStep(runner: runner, scope: .packages(folders), reason: folders.count == 1 ? "The package \(folders[0])" : "\(folders.count) packages")
        case .cargoTest:
            let crates = Set(files.compactMap { facts.package(of: $0, language: .rust)?.name }).sorted()
            return RunStep(runner: runner, scope: crates.isEmpty ? .all : .packages(crates), reason: crates.count == 1 ? "The crate \(crates[0])" : "All crates")
        case .playwright:
            return RunStep(runner: runner, scope: .all, reason: "All tests")
        }
    }

    static func e2e(_ runner: TestRunner, changed: [String], kinds: [String: ChangeKind], facts: ProjectFacts) -> RunStep {
        let specs = TestFiles.e2eSpecs(runner, facts: facts)
        let changedSpecs = changed.filter { specs.contains($0) }
        let routes = changed.filter { kinds[$0] != .test }.flatMap { ServerRoutes.of($0, root: facts.root) }
        var touching = Set(changedSpecs)
        if !routes.isEmpty {
            for spec in specs {
                guard let text = try? String(contentsOfFile: (facts.root as NSString).appendingPathComponent(spec), encoding: .utf8) else { continue }
                if routes.contains(where: { ServerRoutes.mentions(text, $0) }) { touching.insert(spec) }
            }
        }
        // A change that is not a route (a model, the db) may reach any of them.
        let onlyRoutes = changed.allSatisfy { kinds[$0] == .test || !ServerRoutes.of($0, root: facts.root).isEmpty }
        if !touching.isEmpty, onlyRoutes {
            let list = touching.sorted()
            let said = routes.isEmpty ? "The changed end to end tests" : "End to end tests of " + Set(routes).sorted().prefix(3).joined(separator: ", ")
            return RunStep(runner: runner, scope: .files(list), reason: said)
        }
        return RunStep(runner: runner, scope: .all, reason: "The end to end suite")
    }
}

/// Test files of a directory, and which of them name a changed file.
enum TestFiles {
    static func all(in folder: String, root: String, matching: (String) -> Bool) -> [String] {
        let base = folder.isEmpty ? root : (root as NSString).appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(atPath: base) else { return [] }
        var found: [String] = []
        while let next = walker.nextObject() as? String {
            let name = (next as NSString).lastPathComponent
            if ProjectFacts.skipped.contains(name) || name.hasPrefix(".") {
                walker.skipDescendants()
                continue
            }
            let relative = folder.isEmpty ? next : folder + "/" + next
            if matching(relative) { found.append(relative) }
            if found.count > 2000 { break }
        }
        return found.sorted()
    }

    static func isTest(_ path: String, _ facts: ProjectFacts) -> Bool { ChangeKind.of(path, in: facts) == .test && !path.contains("fixtures/") && !path.contains("__mocks__/") }

    /// Test files that import one of the changed files, by its name without ending.
    static func related(to files: [String], runner: TestRunner, facts: ProjectFacts) -> [String] {
        let wanted: (String) -> Bool = { path in
            switch runner.kind {
            case .pytest: return path.hasSuffix(".py") && isTest(path, facts)
            default: return TestPlanner.language(of: path) == .script && isTest(path, facts)
            }
        }
        let tests = all(in: runner.path, root: facts.root, matching: wanted)
        var found = Set(files.filter { tests.contains($0) })
        for file in files where !tests.contains(file) {
            let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            guard stem.count > 1, stem != "index", stem != "__init__" else { continue }
            let module = runner.kind == .pytest
                ? (file as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: ".")
                : stem
            for test in tests {
                guard let text = try? String(contentsOfFile: (facts.root as NSString).appendingPathComponent(test), encoding: .utf8) else { continue }
                let pattern = runner.kind == .pytest
                    ? "(from|import)\\s+[\\w.]*\\b\(NSRegularExpression.escapedPattern(for: stem))\\b|\(NSRegularExpression.escapedPattern(for: module))"
                    : "(from|require\\(|import\\()\\s*['\"][^'\"]*\\b\(NSRegularExpression.escapedPattern(for: stem))(\\.[a-z]+)?['\"]"
                if text.range(of: pattern, options: .regularExpression) != nil { found.insert(test) }
            }
        }
        return found.sorted()
    }

    /// The spec files of a Playwright runner, in its testDir when the config names one.
    static func e2eSpecs(_ runner: TestRunner, facts: ProjectFacts) -> [String] {
        var folder = runner.path
        if let config = runner.config,
            let text = try? String(contentsOfFile: (facts.root as NSString).appendingPathComponent(runner.path.isEmpty ? config : runner.path + "/" + config), encoding: .utf8),
            let match = text.range(of: "testDir\\s*:\\s*['\"`]([^'\"`]+)['\"`]", options: .regularExpression)
        {
            let value = text[match].split(whereSeparator: { "'\"`".contains($0) }).dropFirst().first.map(String.init) ?? ""
            let clean = (value as NSString).standardizingPath.replacingOccurrences(of: "./", with: "")
            if !clean.isEmpty, clean != "." { folder = folder.isEmpty ? clean : folder + "/" + clean }
        }
        return all(in: folder, root: facts.root) { path in
            let name = (path as NSString).lastPathComponent
            return TestPlanner.language(of: path) == .script && (name.contains(".spec.") || name.contains(".test.") || name.contains(".e2e."))
        }
    }
}

/// The HTTP routes a server file declares, as paths without their parameters.
enum ServerRoutes {
    static let declared = try! NSRegularExpression(
        pattern: "\\.(?:get|post|put|patch|delete|all|route|use|options|head)\\s*\\(\\s*['\"`](/[^'\"`]*)['\"`]|@(?:app|router|api|bp|blueprint)\\.(?:get|post|put|patch|delete|route|api_route)\\(\\s*['\"](/[^'\"]*)['\"]|(?:HandleFunc|Handle|GET|POST|PUT|PATCH|DELETE)\\(\\s*\"(?:[A-Z]+ )?(/[^\"]*)\"")
    static let mounted = try! NSRegularExpression(pattern: "basePath\\(\\s*['\"`](/[^'\"`]*)['\"`]")

    static func of(_ file: String, root: String) -> [String] {
        var found: [String] = []
        // Next and Nuxt say the route by the path of the file.
        let parts = file.split(separator: "/").map(String.init)
        if let api = parts.firstIndex(of: "api"), parts.contains("app") || parts.contains("pages") || parts.contains("server") {
            var rest = Array(parts[api..<(parts.count - 1)])
            let stem = ((parts.last ?? "") as NSString).deletingPathExtension
            if stem != "route" && stem != "index" { rest.append(stem.components(separatedBy: ".").first ?? stem) }
            found.append("/" + rest.prefix { !$0.hasPrefix("[") && !$0.hasPrefix(":") }.joined(separator: "/"))
        }
        if let text = try? String(contentsOfFile: (root as NSString).appendingPathComponent(file), encoding: .utf8) {
            let base = mounted.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) } ?? ""
            for match in declared.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                for group in 1...3 {
                    guard let range = Range(match.range(at: group), in: text) else { continue }
                    found.append(staticPart(base + String(text[range])))
                }
            }
        }
        found = found.filter { $0 != "/" && !$0.isEmpty }
        if found.isEmpty, declares(file, root: root) { found = mountedAt(file, root: root) }
        return Array(Set(found)).sorted()
    }

    /// Whether the file declares a route at all, even only `/`.
    static func declares(_ file: String, root: String) -> Bool {
        guard let text = try? String(contentsOfFile: (root as NSString).appendingPathComponent(file), encoding: .utf8) else { return false }
        return declared.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Where another file of the server mounts a router of this file:
    /// `app.route('/todos', todos)` beside `import todos from './routes/todos'`.
    static func mountedAt(_ file: String, root: String) -> [String] {
        let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        let folder = (file as NSString).deletingLastPathComponent
        let near = [folder, (folder as NSString).deletingLastPathComponent, ((folder as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent]
        var found: [String] = []
        for place in Set(near) {
            let base = place.isEmpty ? root : (root as NSString).appendingPathComponent(place)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] where TestPlanner.language(of: name) == .script {
                guard let text = try? String(contentsOfFile: (base as NSString).appendingPathComponent(name), encoding: .utf8) else { continue }
                let imports = "import\\s+(?:\\{\\s*)?(\\w+)[^;\\n]*from\\s*['\"][^'\"]*\\b\(NSRegularExpression.escapedPattern(for: stem))(?:\\.[a-z]+)?['\"]|(?:const|let|var)\\s+(\\w+)\\s*=\\s*require\\(['\"][^'\"]*\\b\(NSRegularExpression.escapedPattern(for: stem))(?:\\.[a-z]+)?['\"]"
                guard let regex = try? NSRegularExpression(pattern: imports), let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
                let symbol = [1, 2].compactMap { Range(match.range(at: $0), in: text) }.first.map { String(text[$0]) } ?? ""
                guard !symbol.isEmpty, let use = try? NSRegularExpression(pattern: "\\.(?:route|use)\\(\\s*['\"`](/[^'\"`]*)['\"`]\\s*,\\s*\(symbol)\\b") else { continue }
                for mount in use.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let range = Range(mount.range(at: 1), in: text) { found.append(staticPart(String(text[range]))) }
                }
            }
        }
        return found.filter { $0 != "/" }
    }

    /// `/todos/:id` and `/todos/{id}` both say `/todos`.
    static func staticPart(_ route: String) -> String {
        let parts = route.split(separator: "/").prefix { !$0.hasPrefix(":") && !$0.hasPrefix("{") && !$0.hasPrefix("[") && !$0.hasPrefix("*") && !$0.hasPrefix("<") }
        return "/" + parts.joined(separator: "/")
    }

    /// Whether a test's text asks for the route, as a whole path segment.
    static func mentions(_ text: String, _ route: String) -> Bool {
        let pattern = "['\"`/]" + NSRegularExpression.escapedPattern(for: String(route.dropFirst())) + "(?![A-Za-z0-9_-])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}
