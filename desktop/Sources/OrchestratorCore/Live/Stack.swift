import Foundation

/// What a folder is, as a frontend: its framework, the package manager its lock file
/// names, and how its dev server is started on a port of its own. Pure reading of
/// files, no process is started here.
public struct LiveStack: Equatable, Sendable {
    public enum Framework: String, Equatable, Sendable, CaseIterable {
        case next, vite, reactRouter, remix, svelteKit, astro, nuxt, staticHTML

        /// The name a person knows it by.
        public var title: String {
            switch self {
            case .next: "Next.js"
            case .vite: "Vite"
            case .reactRouter: "React Router"
            case .remix: "Remix"
            case .svelteKit: "SvelteKit"
            case .astro: "Astro"
            case .nuxt: "Nuxt"
            case .staticHTML: "static HTML"
            }
        }
    }

    public enum PackageManager: String, Equatable, Sendable {
        case npm, pnpm, yarn, bun

        /// The lock file that names it, in the order they are looked for.
        static let locks: [(String, PackageManager)] = [
            ("bun.lockb", .bun), ("bun.lock", .bun), ("pnpm-lock.yaml", .pnpm), ("yarn.lock", .yarn), ("package-lock.json", .npm),
            ("npm-shrinkwrap.json", .npm),
        ]

        /// The arguments that install what the lock file says, in the folder only.
        public var install: [String] {
            switch self {
            case .npm: ["install", "--no-audit", "--no-fund"]
            case .pnpm: ["install"]
            case .yarn: ["install"]
            case .bun: ["install"]
            }
        }

        /// `run <script>` with arguments that reach the script. npm needs `--` before them,
        /// the others pass them on as they are (pnpm and bun would give `--` to the script).
        public func run(_ script: String, _ arguments: [String]) -> [String] {
            if arguments.isEmpty { return ["run", script] }
            return self == .npm ? ["run", script, "--"] + arguments : ["run", script] + arguments
        }
    }

    /// The folder of the frontend's package.json (or of its index.html when static).
    public let root: URL
    public let framework: Framework
    public let packageManager: PackageManager?
    /// The script of package.json that starts the dev server, nil for static HTML.
    public let script: String?
    /// The script's own text, as package.json has it.
    public let scriptText: String?
    /// Whether node_modules is there, in the package or in a workspace root above it.
    public let isInstalled: Bool
    /// The folder the lock file and install belong to (a workspace root in a monorepo).
    public let installRoot: URL
    /// A workspace root whose own `dev` script starts the whole app (web and API) on the
    /// ports it is given in `WEB_PORT` and `API_PORT`. It is run there instead of the
    /// frontend's script, so the frontend has its backend.
    public internal(set) var workspaceDev: URL?

    public init(
        root: URL, framework: Framework, packageManager: PackageManager?, script: String?, scriptText: String?, isInstalled: Bool, installRoot: URL,
        workspaceDev: URL? = nil
    ) {
        self.workspaceDev = workspaceDev
        self.root = root
        self.framework = framework
        self.packageManager = packageManager
        self.script = script
        self.scriptText = scriptText
        self.isInstalled = isInstalled
        self.installRoot = installRoot
    }
}

/// Why a folder has no frontend to show.
public enum LiveStackMiss: Error, Equatable, Sendable {
    case noFolder
    /// A package.json with nothing a browser can show (a library, a backend).
    case noFrontend(String)
    /// A frontend with no script that starts a dev server.
    case noDevScript(LiveStack.Framework)

    public var words: String {
        switch self {
        case .noFolder: "This folder is not there."
        case let .noFrontend(name): "\(name) has no frontend to preview."
        case let .noDevScript(framework): "This \(framework.title) app has no dev script in package.json."
        }
    }
}

public enum StackDetector {
    /// Folders that are never a package of a workspace and never searched.
    static let skipped: Set<String> = ["node_modules", ".git", ".next", ".nuxt", ".svelte-kit", ".astro", "dist", "build", "out", ".output", ".turbo", ".vercel"]

    /// The frontend of a folder. In a monorepo it is the package the agent works in:
    /// the one holding `near` (a file it changed) if that is a frontend, else the one
    /// folder of `apps/` or `packages/` that is a frontend, the web looking ones first.
    public static func detect(_ folder: URL, near: URL? = nil) -> Result<LiveStack, LiveStackMiss> {
        let found = member(folder, near: near)
        guard case var .success(stack) = found else { return found }
        let top = folder.resolvingSymlinksInPath()
        if stack.root.path != top.path, startsWholeApp(top) { stack.workspaceDev = top }
        return .success(stack)
    }

    /// Whether a workspace root's `dev` script starts the app on the ports it is given:
    /// the script, or the file of node it runs, names WEB_PORT.
    static func startsWholeApp(_ root: URL) -> Bool {
        guard let json = readJSON(root.appendingPathComponent("package.json")), let scripts = json["scripts"] as? [String: String],
            let dev = scripts["dev"]
        else { return false }
        if dev.contains("WEB_PORT") { return true }
        let words = dev.split(separator: " ").map(String.init)
        guard words.first == "node", let file = words.dropFirst().first(where: { !$0.hasPrefix("-") }),
            let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        else { return false }
        return text.contains("WEB_PORT")
    }

    static func member(_ folder: URL, near: URL? = nil) -> Result<LiveStack, LiveStackMiss> {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return .failure(.noFolder) }
        let folder = folder.resolvingSymlinksInPath()
        // The package the changed file is in, when it is inside this folder.
        if let near {
            var at = near.resolvingSymlinksInPath().deletingLastPathComponent()
            while at.path.hasPrefix(folder.path), at.path.count >= folder.path.count {
                if let found = package(at, workspace: folder), case .success = found { return found }
                if at.path == folder.path { break }
                at.deleteLastPathComponent()
            }
        }
        let own = package(folder, workspace: folder)
        if let own, case .success = own { return own }
        let members = workspaceMembers(folder)
        let ranked = members.sorted { rank($0) < rank($1) || (rank($0) == rank($1) && $0.path < $1.path) }
        for member in ranked {
            if case let .success(stack) = package(member, workspace: folder) { return .success(stack) }
        }
        return own ?? .failure(.noFrontend(folder.lastPathComponent))
    }

    /// Web looking names come first among the members of a workspace.
    static func rank(_ member: URL) -> Int {
        let name = member.lastPathComponent.lowercased()
        if ["web", "www", "frontend", "site", "app", "client", "ui"].contains(name) { return 0 }
        if member.deletingLastPathComponent().lastPathComponent == "apps" { return 1 }
        return 2
    }

    /// The packages of a workspace: package.json `workspaces` and pnpm-workspace.yaml,
    /// with a single trailing `*` (the shape nearly every monorepo has), else the folders
    /// of `apps/` and `packages/`.
    static func workspaceMembers(_ root: URL) -> [URL] {
        var patterns: [String] = []
        if let json = readJSON(root.appendingPathComponent("package.json")) {
            if let list = json["workspaces"] as? [String] { patterns += list }
            if let object = json["workspaces"] as? [String: Any], let list = object["packages"] as? [String] { patterns += list }
        }
        if let yaml = try? String(contentsOf: root.appendingPathComponent("pnpm-workspace.yaml"), encoding: .utf8) {
            for line in yaml.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("-") else { continue }
                let value = trimmed.dropFirst().trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if !value.hasPrefix("!") { patterns.append(value) }
            }
        }
        if patterns.isEmpty { patterns = ["apps/*", "packages/*"] }
        let fm = FileManager.default
        var found: [URL] = []
        for pattern in patterns {
            let clean = pattern.hasPrefix("./") ? String(pattern.dropFirst(2)) : pattern
            if clean.hasSuffix("/*") || clean.hasSuffix("/**") {
                let parent = root.appendingPathComponent(String(clean.prefix(upTo: clean.range(of: "/*")!.lowerBound)))
                let names = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
                for name in names.sorted() where !skipped.contains(name) && !name.hasPrefix(".") {
                    let member = parent.appendingPathComponent(name)
                    if fm.fileExists(atPath: member.appendingPathComponent("package.json").path) { found.append(member) }
                }
            } else if !clean.contains("*") {
                let member = root.appendingPathComponent(clean)
                if fm.fileExists(atPath: member.appendingPathComponent("package.json").path) { found.append(member) }
            }
        }
        return found
    }

    /// The stack of one package folder, nil where the folder has neither package.json
    /// nor index.html.
    static func package(_ folder: URL, workspace: URL) -> Result<LiveStack, LiveStackMiss>? {
        let fm = FileManager.default
        let manifest = folder.appendingPathComponent("package.json")
        guard let json = readJSON(manifest) else {
            // Plain static HTML: an index.html and no package.json.
            for place in ["index.html", "public/index.html"] where fm.fileExists(atPath: folder.appendingPathComponent(place).path) {
                let root = place == "index.html" ? folder : folder.appendingPathComponent("public")
                return .success(LiveStack(root: root, framework: .staticHTML, packageManager: nil, script: nil, scriptText: nil, isInstalled: true, installRoot: root))
            }
            return nil
        }
        var names = Set<String>()
        for key in ["dependencies", "devDependencies", "peerDependencies"] {
            if let deps = json[key] as? [String: Any] { names.formUnion(deps.keys) }
        }
        let scripts = (json["scripts"] as? [String: String]) ?? [:]
        guard let framework = framework(names, scripts: scripts, folder: folder) else {
            if fm.fileExists(atPath: folder.appendingPathComponent("index.html").path), scripts.isEmpty {
                return .success(LiveStack(root: folder, framework: .staticHTML, packageManager: nil, script: nil, scriptText: nil, isInstalled: true, installRoot: folder))
            }
            return .failure(.noFrontend((json["name"] as? String) ?? folder.lastPathComponent))
        }
        guard let script = devScript(scripts, framework: framework) else { return .failure(.noDevScript(framework)) }
        let (manager, installRoot) = packageManager(folder, workspace: workspace, json: json)
        let installed = [folder, installRoot].contains { fm.fileExists(atPath: $0.appendingPathComponent("node_modules").path) }
        return .success(
            LiveStack(
                root: folder, framework: framework, packageManager: manager, script: script, scriptText: scripts[script], isInstalled: installed,
                installRoot: installRoot))
    }

    /// The framework from the dependencies, the most specific first: a meta framework
    /// that runs on Vite is that framework, not Vite.
    static func framework(_ deps: Set<String>, scripts: [String: String], folder: URL) -> LiveStack.Framework? {
        if deps.contains("next") { return .next }
        if deps.contains("nuxt") || deps.contains("nuxt3") { return .nuxt }
        if deps.contains("@sveltejs/kit") { return .svelteKit }
        if deps.contains("astro") { return .astro }
        if deps.contains("@react-router/dev") { return .reactRouter }
        if deps.contains(where: { $0.hasPrefix("@remix-run/") }) && (deps.contains("@remix-run/dev") || deps.contains("@remix-run/react")) { return .remix }
        // "vitest run" is no Vite app: the first word must be vite itself.
        if deps.contains("vite") || scripts.values.contains(where: { $0.split(separator: " ").first == "vite" }) { return .vite }
        return nil
    }

    /// `dev` first, then `start` when it runs the dev server, then `serve`.
    static func devScript(_ scripts: [String: String], framework: LiveStack.Framework) -> String? {
        if scripts["dev"] != nil { return "dev" }
        if let start = scripts["start"], !start.contains("next start"), !start.contains("remix-serve"), !start.contains("react-router-serve"),
            !start.contains("node build"), !start.contains("vite preview")
        {
            return "start"
        }
        if scripts["serve"] != nil { return "serve" }
        if scripts["develop"] != nil { return "develop" }
        return nil
    }

    /// The lock file's package manager, looked for from the package up to the workspace
    /// root, else `packageManager` of package.json, else npm.
    static func packageManager(_ folder: URL, workspace: URL, json: [String: Any]) -> (LiveStack.PackageManager, URL) {
        let fm = FileManager.default
        var at = folder
        while true {
            for (lock, manager) in LiveStack.PackageManager.locks where fm.fileExists(atPath: at.appendingPathComponent(lock).path) {
                return (manager, at)
            }
            if at.path == workspace.path || at.path.count < workspace.path.count || at.path == "/" { break }
            at.deleteLastPathComponent()
        }
        let declared = (json["packageManager"] as? String) ?? (readJSON(workspace.appendingPathComponent("package.json"))?["packageManager"] as? String)
        if let declared, let name = declared.split(separator: "@").first, let manager = LiveStack.PackageManager(rawValue: String(name)) {
            return (manager, folder.path.hasPrefix(workspace.path) && workspaceMembers(workspace).contains(folder) ? workspace : folder)
        }
        return (.npm, folder)
    }

    static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
