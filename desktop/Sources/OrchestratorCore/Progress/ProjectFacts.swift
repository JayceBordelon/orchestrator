import Foundation

/// What a directory says about itself that counts for its tests: its packages (with
/// their dependencies, scripts and config files) and the toolchains it names. Read
/// from files only, nothing is run.
public struct ProjectFacts: Equatable, Sendable {
    /// One package.json, Python project, Go module or Rust crate.
    public struct Package: Equatable, Sendable {
        public enum Language: String, Sendable { case node, python, go, rust }
        public var language: Language
        /// Relative to the directory, "" for the directory itself.
        public var path: String
        public var name: String
        public var dependencies: Set<String> = []
        public var scripts: [String: String] = [:]
        /// The files directly in the package's folder.
        public var files: Set<String> = []
        /// The package's folder, whole.
        public var root: String?

        public init(language: Language, path: String, name: String, dependencies: Set<String> = [], scripts: [String: String] = [:], files: Set<String> = []) {
            self.language = language
            self.path = path
            self.name = name
            self.dependencies = dependencies
            self.scripts = scripts
            self.files = files
        }

        public func has(_ dependency: String) -> Bool { dependencies.contains(dependency) }
        /// A file of the folder whose name starts with this, as `vitest.config.` for any ending.
        public func file(startingWith start: String) -> String? { files.sorted().first { $0.hasPrefix(start) } }
    }

    public var root: String
    public var packages: [Package]

    public init(root: String, packages: [Package]) {
        self.root = root
        self.packages = packages
    }

    /// Folders never looked into.
    static let skipped: Set<String> = [
        "node_modules", ".git", "dist", "build", "out", ".next", ".svelte-kit", ".turbo", "target", ".venv", "venv",
        "__pycache__", "coverage", "playwright-report", "test-results", ".cache", "vendor",
    ]
    static let depth = 3

    /// Reads the directory and its folders a few levels down.
    public static func read(_ root: String) -> ProjectFacts {
        var packages: [Package] = []
        let manager = FileManager.default
        func visit(_ relative: String, _ level: Int) {
            let folder = relative.isEmpty ? root : (root as NSString).appendingPathComponent(relative)
            guard let names = try? manager.contentsOfDirectory(atPath: folder) else { return }
            let files = Set(names.filter { name in
                var isFolder: ObjCBool = false
                return manager.fileExists(atPath: (folder as NSString).appendingPathComponent(name), isDirectory: &isFolder) && !isFolder.boolValue
            })
            packages += Self.packages(in: folder, relative: relative, files: files)
            guard level < depth else { return }
            for name in names.sorted() where !skipped.contains(name) && !name.hasPrefix(".") && !files.contains(name) {
                visit(relative.isEmpty ? name : relative + "/" + name, level + 1)
            }
        }
        visit("", 0)
        return ProjectFacts(root: root, packages: packages)
    }

    static func packages(in folder: String, relative: String, files: Set<String>) -> [Package] {
        var found: [Package] = []
        let base = (relative as NSString).lastPathComponent
        func text(_ name: String) -> String? {
            guard files.contains(name) else { return nil }
            return try? String(contentsOfFile: (folder as NSString).appendingPathComponent(name), encoding: .utf8)
        }
        if let json = text("package.json"), let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
            var dependencies = Set<String>()
            for key in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
                dependencies.formUnion((object[key] as? [String: Any])?.keys ?? [String: Any]().keys)
            }
            let scripts = (object["scripts"] as? [String: String]) ?? [:]
            var package = Package(language: .node, path: relative, name: object["name"] as? String ?? base, dependencies: dependencies, scripts: scripts, files: files)
            package.root = folder
            found.append(package)
        }
        let python = [text("pyproject.toml"), text("requirements.txt"), text("requirements-dev.txt"), text("setup.cfg"), text("Pipfile")].compactMap { $0 }
        if !python.isEmpty || files.contains("pytest.ini") || files.contains("conftest.py") {
            var dependencies = Set<String>()
            for body in python {
                for name in ["pytest", "fastapi", "django", "flask", "starlette", "sqlalchemy", "httpx", "requests"] where body.range(of: "\\b\(name)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
                    dependencies.insert(name)
                }
            }
            if files.contains("pytest.ini") || files.contains("conftest.py") || python.contains(where: { $0.contains("[tool.pytest") || $0.contains("[tool:pytest]") }) {
                dependencies.insert("pytest")
            }
            found.append(Package(language: .python, path: relative, name: base, dependencies: dependencies, files: files))
        }
        if let mod = text("go.mod") {
            let name = mod.split(separator: "\n").first { $0.hasPrefix("module ") }.map { String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) } ?? base
            found.append(Package(language: .go, path: relative, name: name, files: files))
        }
        if let cargo = text("Cargo.toml"), let name = cargoName(cargo) {
            found.append(Package(language: .rust, path: relative, name: name, files: files))
        }
        return found
    }

    /// The name in `[package]`, nil for a workspace that is no crate itself.
    static func cargoName(_ toml: String) -> String? {
        var inPackage = false
        for raw in toml.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inPackage = line == "[package]"
                continue
            }
            if inPackage, line.hasPrefix("name"), let quote = line.firstIndex(of: "\"") {
                let rest = line[line.index(after: quote)...]
                return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
            }
        }
        return nil
    }

    /// The package a file belongs to: the deepest one whose folder holds it.
    public func package(of path: String, language: Package.Language? = nil) -> Package? {
        packages.filter { package in
            (language == nil || package.language == language) && (package.path.isEmpty || path == package.path || path.hasPrefix(package.path + "/"))
        }.max { $0.path.count < $1.path.count }
    }

    /// Every Node dependency of the directory together, for what a whole repository is.
    public var nodeDependencies: Set<String> {
        packages.filter { $0.language == .node }.reduce(into: Set()) { $0.formUnion($1.dependencies) }
    }
}
