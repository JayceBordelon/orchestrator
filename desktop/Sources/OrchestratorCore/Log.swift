import Foundation

/// A log file that stays small: at `limit` bytes it becomes the `.1` file.
/// Nothing that was typed or shown in a terminal is written to it.
public final class Log: @unchecked Sendable {
    public static let shared: Log = {
        // A test run keeps its log beside its runtime.
        if let directory = bundledTestDirectory ?? ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_DESKTOP_DIR"] {
            return Log(directory: URL(fileURLWithPath: directory).appendingPathComponent("desktop-logs"))
        }
        if let unitTestDirectory { return Log(directory: unitTestDirectory.appendingPathComponent("desktop-logs")) }
        return Log(
            directory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/\(Identity.bundleID)"))
    }()

    private let queue = DispatchQueue(label: "orchestrator.log", qos: .utility)
    private let limit: Int
    private let keep: Int
    private var handle: FileHandle?
    private var size = 0
    public let directory: URL

    public init(directory: URL, limit: Int = 1024 * 1024, keep: Int = 3) {
        self.directory = directory
        self.limit = limit
        self.keep = keep
    }

    public var file: URL { directory.appendingPathComponent("desktop.log") }

    /// Only used on the log's own queue.
    private nonisolated(unsafe) static let stamp = ISO8601DateFormatter()

    public func info(_ text: String) { write("INFO", text) }
    public func error(_ text: String) { write("ERROR", text) }
    public func flush() { queue.sync { try? handle?.synchronize() } }

    private func write(_ level: String, _ text: String) {
        let now = Date()
        queue.async { [self] in
            let stamp = Self.stamp.string(from: now)
            // What another program said may be in it.
            let clean = Masked.text(text).replacingOccurrences(of: "\n", with: " ")
            let line = Data("\(stamp) \(level) \(clean)\n".utf8)
            if handle == nil { open() }
            if size + line.count > limit { rotate() }
            try? handle?.write(contentsOf: line)
            size += line.count
        }
    }

    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(
                atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: file)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        func numbered(_ index: Int) -> URL { directory.appendingPathComponent("desktop.\(index).log") }
        try? manager.removeItem(at: numbered(keep))
        for index in stride(from: keep - 1, through: 1, by: -1) {
            try? manager.moveItem(at: numbered(index), to: numbered(index + 1))
        }
        try? manager.moveItem(at: file, to: numbered(1))
        open()
    }
}
