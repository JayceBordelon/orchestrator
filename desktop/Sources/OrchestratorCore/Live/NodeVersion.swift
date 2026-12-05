import Foundation

/// The Node an app asks for (`.nvmrc`, `.node-version`, `engines.node`) and where an
/// installed one of that version is (nvm, fnm, Homebrew's node@N). The dev server runs
/// with that Node first on its PATH, so an app that needs Node 24 runs on 24 also where
/// the shell's own node is 20. Nothing is installed here.
public enum NodeVersion {
    public struct Version: Comparable, Equatable, Sendable, CustomStringConvertible {
        public let major: Int, minor: Int, patch: Int
        public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        /// "v24.6.0", "24", "22.22".
        public init?(_ text: String) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            let parts = clean.split(separator: ".").map { Int($0) }
            guard let first = parts.first, let major = first else { return nil }
            self.init(major, parts.count > 1 ? parts[1] ?? 0 : 0, parts.count > 2 ? parts[2] ?? 0 : 0)
        }

        public static func < (a: Version, b: Version) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        public var description: String { "\(major).\(minor).\(patch)" }
    }

    /// What an app asks for: a major (from .nvmrc) and a least version (from engines).
    public struct Need: Equatable, Sendable {
        public var major: Int?
        public var least: Version?
        /// Where the need was read, for the words.
        public var source: String

        public func allows(_ version: Version) -> Bool {
            if let major, version.major != major { return false }
            if let least, version < least { return false }
            return true
        }

        public var words: String {
            if let major { return "Node \(major)" + (least.map { " (\($0.major).\($0.minor) or newer)" } ?? "") }
            if let least { return "Node \(least.major).\(least.minor) or newer" }
            return "Node"
        }
    }

    public enum Miss: Error, Equatable, Sendable {
        case notInstalled(Need)

        public var words: String {
            switch self {
            case let .notInstalled(need):
                "This app needs \(need.words), from \(need.source), and that is not installed on this Mac."
                    + (need.major.map { " nvm install \($0) would install it." } ?? "")
            }
        }
    }

    /// The need of the app, read from its folder up to `top`.
    public static func need(_ folder: URL, top: URL) -> Need? {
        var need = Need(major: nil, least: nil, source: "")
        var at = folder.standardizedFileURL
        let top = top.standardizedFileURL
        while true {
            for name in [".nvmrc", ".node-version"] where need.major == nil {
                if let text = try? String(contentsOf: at.appendingPathComponent(name), encoding: .utf8),
                    let line = text.components(separatedBy: .newlines).first, let version = Version(line)
                {
                    need.major = version.major
                    need.source = name
                }
            }
            if need.least == nil, let json = StackDetector.readJSON(at.appendingPathComponent("package.json")),
                let engines = json["engines"] as? [String: Any], let node = engines["node"] as? String,
                let range = node.range(of: #">=?\s*v?\d+(\.\d+)?(\.\d+)?"#, options: .regularExpression)
            {
                need.least = Version(String(node[range]).trimmingCharacters(in: CharacterSet(charactersIn: ">= ")))
                if need.source.isEmpty { need.source = "engines in package.json" }
            }
            if at.path == top.path || at.path.count <= top.path.count || at.path == "/" { break }
            at.deleteLastPathComponent()
        }
        return need.major == nil && need.least == nil ? nil : need
    }

    /// The bin folders of the Nodes installed for this user, with their versions.
    public static func installed(home: String = NSHomeDirectory(), environment: [String: String] = [:]) -> [(Version, String)] {
        let fm = FileManager.default
        var found: [(Version, String)] = []
        let nvm = environment["NVM_DIR"] ?? "\(home)/.nvm"
        for name in (try? fm.contentsOfDirectory(atPath: "\(nvm)/versions/node")) ?? [] {
            if let version = Version(name) { found.append((version, "\(nvm)/versions/node/\(name)/bin")) }
        }
        for base in ["\(home)/.local/share/fnm/node-versions", "\(home)/Library/Application Support/fnm/node-versions"] {
            for name in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                if let version = Version(name) { found.append((version, "\(base)/\(name)/installation/bin")) }
            }
        }
        for prefix in ["/opt/homebrew/opt", "/usr/local/opt"] {
            for name in (try? fm.contentsOfDirectory(atPath: prefix)) ?? [] where name.hasPrefix("node@") {
                // Homebrew's node@N: the major from the name, the rest unknown.
                if let major = Int(name.dropFirst(5)) { found.append((Version(major, 99, 99), "\(prefix)/\(name)/bin")) }
            }
        }
        return found.filter { fm.isExecutableFile(atPath: "\($0.1)/node") }
    }

    /// The version of the node first on a PATH.
    public static func onPath(_ environment: [String: String]) -> Version? {
        guard let node = DevCommand.find("node", path: environment["PATH"] ?? ""),
            let data = Shell.output(node, ["--version"], environment: environment, timeout: 5)
        else { return nil }
        return Version(String(decoding: data, as: UTF8.self))
    }

    /// The environment with the Node the app needs first on PATH. Unchanged where the app
    /// asks for nothing or the PATH's node already does.
    public static func environment(for stack: LiveStack, _ base: [String: String], installed: [(Version, String)]? = nil) -> Result<[String: String], Miss> {
        let top = stack.installRoot.path.count < stack.root.path.count ? stack.installRoot : stack.root
        guard let need = need(stack.root, top: top) else { return .success(base) }
        if need.major == nil, let current = onPath(base), need.allows(current) { return .success(base) }
        let candidates = (installed ?? Self.installed(environment: base)).filter { need.allows($0.0) }.sorted { $0.0 > $1.0 }
        guard let best = candidates.first else {
            if let current = onPath(base), need.allows(current) { return .success(base) }
            return .failure(.notInstalled(need))
        }
        var environment = base
        environment["PATH"] = best.1 + ":" + (base["PATH"] ?? "/usr/bin:/bin")
        return .success(environment)
    }
}

/// The dev server Vite 8 says runs for a folder: each running `vite` writes a record
/// with its address under `node_modules/.vite/lock`, and refuses a second one. The
/// preview then shows the agent's own server.
public enum ViteLock {
    public static func running(in folders: [URL]) -> URL? {
        for folder in folders {
            let lock = folder.appendingPathComponent("node_modules/.vite/lock")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: lock.path)) ?? [] where name.hasSuffix(".json") {
                guard let json = StackDetector.readJSON(lock.appendingPathComponent(name)), json["command"] as? String == "dev",
                    let pid = json["pid"] as? Int, pid > 1, kill(pid_t(pid), 0) == 0,
                    let urls = json["urls"] as? [String: Any], let local = (urls["local"] as? [String])?.first, let url = URL(string: local)
                else { continue }
                return url
            }
        }
        return nil
    }
}
