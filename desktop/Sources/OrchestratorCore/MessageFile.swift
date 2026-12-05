import Foundation

/// What the person wrote and did not send yet, in a file only they can read.
/// It is gone as soon as there is nothing in it.
public struct MessageFile: Sendable {
    public struct Content: Codable, Equatable, Sendable {
        public var draft = ""
        public var queue: [String] = []
        /// On its way when this was written. Whether it arrived is not known.
        public var sending: String?
        public var isEmpty: Bool { draft.isEmpty && queue.isEmpty && sending == nil }

        public init(draft: String = "", queue: [String] = [], sending: String? = nil) {
            self.draft = draft
            self.queue = queue
            self.sending = sending
        }

        /// All of it as one text, in the order it was written.
        public var all: String {
            // Each queued message is a line of its own, not a paragraph (Dec 2).
            ([sending].compactMap { $0 } + queue + [draft]).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    private let url: URL

    public init(directory: URL) { url = directory.appendingPathComponent("message.json") }

    /// The folder of a test run, from its bundle or its environment, nil for the person's
    /// own app. Every store of the app asks this one, so none writes into the real
    /// Library in a run another store keeps out of it (UX-42).
    public static func testRun(environment: [String: String], bundled: String? = bundledTestDirectory) -> String? {
        bundled ?? environment["ORCHESTRATOR_RT_DESKTOP_DIR"] ?? environment["ORCHESTRATOR_RT_TEST_RUN"]
    }

    /// Where the app keeps its state in this process.
    public static func directory(environment: [String: String]) -> URL {
        directory(testRun: testRun(environment: environment))
    }

    /// Beside its runtime in a test run, else in the app's support folder.
    public static func directory(testRun: String?) -> URL {
        if let testRun { return URL(fileURLWithPath: testRun).appendingPathComponent("desktop-state") }
        if let unitTestDirectory { return unitTestDirectory.appendingPathComponent("desktop-state") }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(Identity.bundleID)")
    }

    public func load() -> Content {
        guard let data = try? Data(contentsOf: url) else { return Content() }
        return (try? JSONDecoder().decode(Content.self, from: data)) ?? Content()
    }

    public func save(_ content: Content) throws {
        guard !content.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Made private before anything is in it, then put in place at once.
        let fresh = folder.appendingPathComponent("message.\(getpid()).tmp")
        try? FileManager.default.removeItem(at: fresh)
        guard FileManager.default.createFile(
            atPath: fresh.path, contents: try JSONEncoder().encode(content), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: fresh)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
