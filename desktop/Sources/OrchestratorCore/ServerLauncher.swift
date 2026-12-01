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
        return .failed(text.trimmingCharacters(in: .whitespacesAndNewlines))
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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // Startup files may print. What counts stands between two markers.
        process.arguments = [
            "-ilc", "printf '%s\\0' \(marker); /usr/bin/env -0; printf '%s\\0' \(marker)",
        ]
        process.environment = clean.merging(["TERM": "dumb"]) { _, new in new }
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return clean }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { process.terminate() }
        timer.resume()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        let edge = Data(marker.utf8) + [0]
        guard let start = data.range(of: edge),
            let end = data.range(of: edge, in: start.upperBound..<data.endIndex)
        else { return clean }
        var found = parse(environment: data.subdata(in: start.upperBound..<end.lowerBound))
        for name in ["SHLVL", "_", "TERM", "PWD", "OLDPWD"] { found[name] = nil }
        return found.filter { !isOurs($0.key) }
    }
}
