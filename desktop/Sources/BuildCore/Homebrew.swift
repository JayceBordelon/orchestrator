import Foundation

/// Upgrades Homebrew packages before a new runtime starts. It never decides
/// whether the runtime starts: every way out of here leads on.
public final class Homebrew: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case upgraded, missing, skipped, silent
        case failed(Int32)
    }

    static let places = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    private let lock = NSLock()
    private var process: Process?
    private var skipped = false
    private let binary: String?
    private let silence: TimeInterval
    private let environment: @Sendable () -> [String: String]

    public init(
        binary: String?,
        silence: TimeInterval = 300,
        environment: @escaping @Sendable () -> [String: String] = {
            ServerLauncher.loginEnvironment(base: ProcessInfo.processInfo.environment)
        }
    ) {
        self.binary = binary
        self.silence = silence
        self.environment = environment
    }

    /// The installed one, unless this is a test run. A test run names its own
    /// or has none, so it can never upgrade this Mac.
    public static func forThisRun(environment: [String: String]) -> Homebrew {
        if bundledTestDirectory != nil { return Homebrew(binary: nil) }
        if environment["BUILD_RT_DESKTOP_DIR"] != nil {
            return Homebrew(binary: environment["BUILD_RT_DESKTOP_BREW"])
        }
        return Homebrew(
            binary: places.first(where: FileManager.default.isExecutableFile(atPath:)))
    }

    /// `onLine` gets what Homebrew does now, cleaned for the interface.
    public func upgrade(onLine: @escaping @Sendable (String) -> Void) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.run(onLine))
            }
        }
    }

    /// Goes on now. Homebrew gets an interrupt, which it ends cleanly on, and
    /// is not waited for or killed, because a killed install stays broken.
    public func skip() {
        lock.lock()
        skipped = true
        let process = self.process
        lock.unlock()
        process?.interrupt()
        done.signal()
    }

    private let done = DispatchSemaphore(value: 0)

    private func run(_ onLine: @escaping @Sendable (String) -> Void) -> Outcome {
        guard let binary else { return .missing }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["upgrade", "--yes"]
        process.environment = environment().merging([
            "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "NONINTERACTIVE": "1",
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let state = State()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // Keeps reading after a skip, so a pipe that fills or closes does
            // not stop an install halfway.
            guard !data.isEmpty else { return handle.readabilityHandler = nil }
            state.heard()
            let line = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                .map { Text.clean(String($0)).trimmingCharacters(in: .whitespaces) }
                .last { $0.contains(where: \.isLetter) }
            if let line { onLine(Self.words(line)) }
        }
        process.terminationHandler = { [done] _ in done.signal() }
        lock.lock()
        if skipped {
            lock.unlock()
            return .skipped
        }
        do {
            try process.run()
        } catch {
            lock.unlock()
            return .missing
        }
        self.process = process
        lock.unlock()
        while done.wait(timeout: .now() + 1) == .timedOut {
            if state.silentFor > silence { return .silent }
        }
        lock.lock()
        let wasSkipped = skipped
        lock.unlock()
        if wasSkipped { return .skipped }
        return process.terminationStatus == 0 ? .upgraded : .failed(process.terminationStatus)
    }

    static func words(_ line: String) -> String {
        let text = line.drop { "=>🍺 ".contains($0) }
        return text.count <= 80 ? String(text) : String(text.prefix(79)) + "…"
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date()
        func heard() {
            lock.lock()
            last = Date()
            lock.unlock()
        }
        var silentFor: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return Date().timeIntervalSince(last)
        }
    }
}
