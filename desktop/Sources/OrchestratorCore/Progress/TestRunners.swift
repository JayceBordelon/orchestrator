import Foundation

/// A test runner a directory uses, and where it runs.
public struct TestRunner: Equatable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case vitest, jest, playwright, nodeTest = "node-test", pytest, goTest = "go-test", cargoTest = "cargo-test"

        public var title: String {
            switch self {
            case .vitest: "Vitest"
            case .jest: "Jest"
            case .playwright: "Playwright"
            case .nodeTest: "node:test"
            case .pytest: "pytest"
            case .goTest: "go test"
            case .cargoTest: "cargo test"
            }
        }
    }

    /// Unit and integration tests run first, the end to end suite after them.
    public enum Role: String, Codable, Sendable { case unit, e2e }

    public var kind: Kind
    public var role: Role
    /// The package folder it runs in, relative to the directory ("" for itself).
    public var path: String
    /// Its config file in that folder, when it has one.
    public var config: String?
    /// The package script that runs it, when there is one.
    public var script: String?

    /// The names of the projects its config declares (Vitest's `projects`).
    public var projects: [String] = []

    public init(kind: Kind, role: Role, path: String, config: String? = nil, script: String? = nil) {
        self.kind = kind
        self.role = role
        self.path = path
        self.config = config
        self.script = script
    }

    /// Finds every runner of a directory, units first.
    public static func detect(_ facts: ProjectFacts) -> [TestRunner] {
        var found: [TestRunner] = []
        for package in facts.packages {
            switch package.language {
            case .node: found += node(package)
            case .python:
                if package.has("pytest") || package.files.contains("conftest.py") || hasPythonTests(facts.root, package.path) {
                    found.append(TestRunner(kind: .pytest, role: .unit, path: package.path, config: package.files.contains("pytest.ini") ? "pytest.ini" : nil))
                }
            case .go: found.append(TestRunner(kind: .goTest, role: .unit, path: package.path))
            case .rust:
                // A crate inside a workspace runs with the workspace, by its name.
                found.append(TestRunner(kind: .cargoTest, role: .unit, path: package.path))
            }
        }
        // One runner of a kind per folder, units before the end to end suite.
        var seen = Set<String>()
        found = found.filter { seen.insert("\($0.kind.rawValue)@\($0.path)").inserted }
        return found.sorted { ($0.role == .unit ? 0 : 1, $0.path) < ($1.role == .unit ? 0 : 1, $1.path) }
    }

    static func node(_ package: ProjectFacts.Package) -> [TestRunner] {
        var found: [TestRunner] = []
        func script(_ pattern: String) -> String? {
            let names = package.scripts.keys.sorted { ($0.count, $0) < ($1.count, $1) }
            return names.first { package.scripts[$0]?.range(of: pattern, options: .regularExpression) != nil }
        }
        let vitestConfig = package.file(startingWith: "vitest.config.") ?? package.file(startingWith: "vitest.workspace.")
        let vitestScript = script("(^|[ ;&])vitest\\b")
        if package.has("vitest") || vitestConfig != nil || vitestScript != nil {
            var runner = TestRunner(kind: .vitest, role: .unit, path: package.path, config: vitestConfig ?? package.file(startingWith: "vite.config."), script: vitestScript)
            runner.projects = vitestProjects(package, config: runner.config)
            found.append(runner)
        }
        let jestConfig = package.file(startingWith: "jest.config.")
        let jestScript = script("(^|[ ;&])jest\\b")
        if package.has("jest") || jestConfig != nil || jestScript != nil {
            found.append(TestRunner(kind: .jest, role: .unit, path: package.path, config: jestConfig, script: jestScript))
        }
        let playwrightConfig = package.file(startingWith: "playwright.config.")
        // A wrapper the project runs its end to end tests with (ports, a database) is
        // how they are run here too.
        let playwrightScript = script("playwright +test") ?? package.scripts.keys.filter { name in
            let lower = name.lowercased()
            let body = package.scripts[name] ?? ""
            return (lower.contains("e2e") || lower.contains("playwright")) && !lower.contains("json") && !lower.contains("ui") && !lower.contains("debug")
                && !body.contains("--reporter") && !body.contains("vitest")
        }.sorted { ($0.count, $0) < ($1.count, $1) }.first
        if package.has("@playwright/test") || playwrightConfig != nil || playwrightScript != nil {
            found.append(TestRunner(kind: .playwright, role: .e2e, path: package.path, config: playwrightConfig, script: playwrightScript))
        }
        let nodeScript = script("node +(--[a-z-]+ +)*--test\\b")
        if found.filter({ $0.role == .unit }).isEmpty, let nodeScript {
            found.append(TestRunner(kind: .nodeTest, role: .unit, path: package.path, script: nodeScript))
        }
        return found
    }

    /// The names in a Vitest config's projects, read from its text.
    static func vitestProjects(_ package: ProjectFacts.Package, config: String?) -> [String] {
        guard let config, let root = package.root,
            let text = try? String(contentsOfFile: (root as NSString).appendingPathComponent(config), encoding: .utf8),
            text.contains("projects") || text.contains("workspace")
        else { return [] }
        let regex = try! NSRegularExpression(pattern: "\\bname\\s*:\\s*['\"`]([\\w:.-]+)['\"`]")
        var names: [String] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let range = Range(match.range(at: 1), in: text), !names.contains(String(text[range])) { names.append(String(text[range])) }
        }
        return names
    }

    static func hasPythonTests(_ root: String, _ path: String) -> Bool {
        let folder = path.isEmpty ? root : (root as NSString).appendingPathComponent(path)
        for sub in ["tests", "test", ""] {
            let place = sub.isEmpty ? folder : (folder as NSString).appendingPathComponent(sub)
            if let names = try? FileManager.default.contentsOfDirectory(atPath: place), names.contains(where: { $0.hasPrefix("test_") && $0.hasSuffix(".py") }) {
                return true
            }
        }
        return false
    }
}
