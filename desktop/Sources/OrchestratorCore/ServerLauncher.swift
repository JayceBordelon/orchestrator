import Foundation

/// Starts the server that ships inside the app, with the environment of a
/// login shell, because an app from the Dock has almost none.
public final class ServerLauncher: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case ready
        case failed(String)
    }

    private let binary: URL?
    private let queue = DispatchQueue(label: "orchestrator.launcher", qos: .userInitiated)

    public init(binary: URL?) { self.binary = binary }

    /// The binary beside the app's own, in the bundle.
    public static func bundledBinary(_ bundle: Bundle = .main) -> URL? {
        // A test bundle never starts a server of its own.
        guard bundledTestDirectory == nil else { return nil }
        let url = bundle.bundleURL.appendingPathComponent("Contents/Helpers/orchestrator")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    public func start(location: RuntimeLocation) async -> Outcome {
        if isPreview { return .failed("This preview starts no runtime. It shows the one that runs.") }
        if location.isWatched { return .failed("The runtime is not there. This app only watches it and does not start it.") }
        guard let binary else { return .failed("The app has no server inside it.") }
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.startBlocking(binary, location: location))
            }
        }
    }

    /// Whether agents run without permission questions.
    public enum Bypass: String, Sendable { case on, off, unset }

    /// Nil when the bundled runtime can not say.
    public func bypass() async -> Bypass? { await config([]) }

    /// What it is after that, or nil when it was not written.
    public func setBypass(_ on: Bool) async -> Bypass? { await config([on ? "on" : "off"]) }

    private func config(_ arguments: [String]) async -> Bypass? {
        if isPreview { return nil }
        guard let binary else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                let process = Process()
                process.executableURL = binary
                process.arguments = ["config", "bypass-permissions"] + arguments
                process.environment = ProcessInfo.processInfo.environment.filter { !Self.isOurs($0.key) }
                let output = Pipe()
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: process.terminationStatus == 0 ? Bypass(rawValue: said) : nil)
            }
        }
    }

    /// What a person can read of what a server said when it did not start: its last
    /// line that is a sentence, not a screen of a terminal. All of it is in the log.
    static func words(_ said: String) -> String {
        let lines = said.split(whereSeparator: \.isNewline).map { Text.clean(String($0)).trimmingCharacters(in: .whitespaces) }
        // What would end a runtime is never offered here: one that does not answer yet
        // may hold the person's sessions.
        func ends(_ line: String) -> Bool {
            let words = line.lowercased()
            return ["teardown", "tear down", "server stop", "kill", "--force"].contains { words.contains($0) }
        }
        let line = lines.last { !ends($0) && $0.filter(\.isLetter).count > 8 && $0.contains(" ") && !$0.contains("\u{2500}") && !$0.hasPrefix("at ") } ?? ""
        guard !line.isEmpty else { return "The server did not start. Show Logs in the Help menu says why." }
        let short = line.count > 240 ? String(line.prefix(240)) + " and more, see Show Logs in the Help menu." : line
        return "The server did not start. It said: \(short)"
    }

    private static func startBlocking(_ binary: URL, location: RuntimeLocation) -> Outcome {
        var environment = loginEnvironment(base: ProcessInfo.processInfo.environment)
        environment["ORCHESTRATOR_RT_SOCKET_PATH"] = location.apiSocket
        let process = Process()
        process.executableURL = binary
        process.arguments = ["runtime", "start"]
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus == 0 { return .ready }
        Log.shared.error("server start failed: \(text)")
        return .failed(words(text))
    }

    /// Variables that would point a new server or its agents at another runtime.
    static func isOurs(_ name: String) -> Bool {
        name.hasPrefix("ORCHESTRATOR_RT_") || name.hasPrefix("HERDR_") || name == "XPC_SERVICE_NAME"
            || name == "__CFBundleIdentifier" || name.hasPrefix("DYLD_")
    }

    public static func parse(environment data: Data) -> [String: String] {
        var found: [String: String] = [:]
        for part in data.split(separator: 0) {
            let text = String(decoding: part, as: UTF8.self)
            guard let equals = text.firstIndex(of: "="), equals != text.startIndex else { continue }
            let name = String(text[..<equals])
            guard !name.contains(where: \.isWhitespace) else { continue }
            found[name] = String(text[text.index(after: equals)...])
        }
        return found
    }

    /// What `env` prints in the user's interactive login shell. Falls back to
    /// the app's own environment when the shell does not answer in time.
    public static func loginEnvironment(
        base: [String: String], timeout: Double = 15
    ) -> [String: String] {
        let clean = base.filter { !isOurs($0.key) }
        let shell = clean["SHELL"] ?? "/bin/zsh"
        let marker = "orchestrator-env-\(UUID().uuidString)"
        // Startup files may print. What counts stands between two markers.
        let edge = Data(marker.utf8) + [0]
        let data = Shell.output(
            shell, ["-ilc", "printf '%s\\0' \(marker); /usr/bin/env -0; printf '%s\\0' \(marker)"],
            environment: clean.merging(["TERM": "dumb"]) { _, new in new }, timeout: timeout
        ) { data in
            data.range(of: edge).map { data.range(of: edge, in: $0.upperBound..<data.endIndex) != nil } ?? false
        }
        guard let data else { return clean }
        guard let start = data.range(of: edge),
            let end = data.range(of: edge, in: start.upperBound..<data.endIndex)
        else { return clean }
        var found = parse(environment: data.subdata(in: start.upperBound..<end.lowerBound))
        for name in ["SHLVL", "_", "TERM", "PWD", "OLDPWD"] { found[name] = nil }
        return found.filter { !isOurs($0.key) }
    }
}
