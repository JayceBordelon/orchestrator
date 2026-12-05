import Foundation

/// How one stack's dev server is started on a port of its own, bound to 127.0.0.1 only,
/// with no browser of its own. Pure: it reads the folder and the environment it is given.
public struct DevCommand: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String: String]
    public let directory: URL
    /// The address the preview loads.
    public let url: URL

    /// The binaries a dev script starts with that are run straight from node_modules/.bin,
    /// so the port goes in the framework's own way and no package manager stands between.
    static let binaries: [String: Set<LiveStack.Framework>] = [
        "vite": [.vite, .svelteKit, .reactRouter, .remix], "next": [.next], "astro": [.astro], "nuxt": [.nuxt], "nuxi": [.nuxt],
        "react-router": [.reactRouter], "remix": [.remix],
    ]

    /// Flags of the script that this command says itself, with whether a value follows.
    static let owned: [String: Bool] = [
        "--port": true, "-p": true, "--host": true, "-H": true, "--hostname": true, "--open": false, "-o": false, "--strictPort": false,
    ]

    public enum Miss: Error, Equatable, Sendable {
        /// The package manager the lock file names is not on PATH.
        case missingTool(String)
        case noScript

        public var words: String {
            switch self {
            case let .missingTool(name): "\(name) is not installed on this Mac. It is needed to run this app."
            case .noScript: "There is no dev script to run."
            }
        }
    }

    /// The flags that give the framework its port and keep it on this Mac only.
    public static func portArguments(_ framework: LiveStack.Framework, port: Int) -> [String] {
        switch framework {
        case .vite, .svelteKit, .reactRouter, .remix: ["--port", "\(port)", "--strictPort", "--host", "127.0.0.1"]
        case .next: ["--port", "\(port)", "--hostname", "127.0.0.1"]
        case .astro, .nuxt: ["--port", "\(port)", "--host", "127.0.0.1"]
        case .staticHTML: []
        }
    }

    /// What starts `stack` on `port`. `environment` is the login shell's, so PATH has node.
    public static func make(_ stack: LiveStack, port: Int, apiPort: Int? = nil, environment base: [String: String]) -> Result<DevCommand, Miss> {
        guard let script = stack.script, let text = stack.scriptText else { return .failure(.noScript) }
        var environment = base
        environment["PORT"] = "\(port)"
        environment["BROWSER"] = "none"
        // Colors are taken out when the output is read. NO_COLOR beside a FORCE_COLOR a
        // script sets makes Node warn on every start.
        environment["FORCE_COLOR"] = "0"
        environment["NEXT_TELEMETRY_DISABLED"] = "1"
        environment["ASTRO_TELEMETRY_DISABLED"] = "1"
        environment["NUXT_TELEMETRY_DISABLED"] = "1"
        environment.removeValue(forKey: "NODE_ENV")
        let bins = [stack.root, stack.installRoot].map { $0.appendingPathComponent("node_modules/.bin").path }
        environment["PATH"] = (bins + [base["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        // The workspace starts web and API together, each on the port it is given.
        if let workspace = stack.workspaceDev {
            let manager = stack.packageManager ?? .npm
            guard let tool = find(manager.rawValue, path: environment["PATH"] ?? "") else { return .failure(.missingTool(manager.rawValue)) }
            environment["WEB_PORT"] = "\(port)"
            environment["API_PORT"] = "\(apiPort ?? FreePort.pick() ?? port + 1)"
            environment.removeValue(forKey: "PORT")
            return .success(DevCommand(executable: tool, arguments: manager.run("dev", []), environment: environment, directory: workspace, url: url))
        }
        var ports = portArguments(stack.framework, port: port)
        // Vite 8 refuses a second server in one checkout, and its lock would refuse the
        // agent's own after ours: the preview's server takes no lock.
        if [.vite, .svelteKit, .reactRouter, .remix].contains(stack.framework), (viteMajor(stack) ?? 0) >= 8 { ports.append("--bypass-lock") }
        // A plain script ("vite", "next dev --turbopack") is run straight from .bin.
        if let words = plainWords(text), let first = words.first, binaries[first]?.contains(stack.framework) == true,
            let binary = bins.map({ "\($0)/\(first)" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        {
            let kept = strip(Array(words.dropFirst()))
            return .success(DevCommand(executable: binary, arguments: kept + ports, environment: environment, directory: stack.root, url: url))
        }
        // Anything else runs through the package manager, with the port after the script.
        let manager = stack.packageManager ?? .npm
        guard let tool = find(manager.rawValue, path: environment["PATH"] ?? "") else { return .failure(.missingTool(manager.rawValue)) }
        return .success(
            DevCommand(executable: tool, arguments: manager.run(script, ports), environment: environment, directory: stack.root, url: url))
    }

    /// The command that installs what is missing, in the folder the lock file is in.
    public static func install(_ stack: LiveStack, environment: [String: String]) -> Result<DevCommand, Miss> {
        let manager = stack.packageManager ?? .npm
        guard let tool = find(manager.rawValue, path: environment["PATH"] ?? "") else { return .failure(.missingTool(manager.rawValue)) }
        var env = environment
        env["NO_COLOR"] = "1"
        env["CI"] = "1"
        return .success(
            DevCommand(
                executable: tool, arguments: manager.install, environment: env, directory: stack.installRoot, url: URL(string: "http://127.0.0.1/")!))
    }

    /// The words of a script that is one plain command, nil for one with shell syntax,
    /// variables or several commands.
    static func plainWords(_ text: String) -> [String]? {
        if text.contains(where: { "&|;<>$`\"'(){}\\".contains($0) }) { return nil }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if words.first?.contains("=") == true { return nil }
        return words.isEmpty ? nil : words
    }

    /// The script's own arguments without those this command says itself.
    static func strip(_ words: [String]) -> [String] {
        var kept: [String] = [], index = 0
        while index < words.count {
            let word = words[index]
            let name = word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word
            if let takesValue = owned[name] {
                index += (takesValue && !word.contains("=") && index + 1 < words.count && !words[index + 1].hasPrefix("-")) ? 2 : 1
                continue
            }
            kept.append(word)
            index += 1
        }
        return kept
    }

    /// The major version of the Vite the app has installed.
    static func viteMajor(_ stack: LiveStack) -> Int? {
        for folder in [stack.root, stack.installRoot] {
            if let json = StackDetector.readJSON(folder.appendingPathComponent("node_modules/vite/package.json")),
                let version = json["version"] as? String, let major = version.split(separator: ".").first.flatMap({ Int($0) })
            {
                return major
            }
        }
        return nil
    }

    static func find(_ tool: String, path: String) -> String? {
        for folder in path.split(separator: ":") {
            let candidate = "\(folder)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
