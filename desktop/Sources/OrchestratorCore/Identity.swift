import Foundation

/// Every user visible name in one place, like `src/fork_identity.rs`.
public enum Identity {
    public static let productName = "Orchestrator"
    public static let bundleID = Bundle.main.bundleIdentifier.flatMap { $0.hasPrefix("dev.orchestrator.") ? $0 : nil } ?? "dev.orchestrator.desktop"
    /// Protocol of the client socket this app was written for.
    public static let clientProtocol: UInt32 = 22
    public static let maxFrame = 32 * 1024 * 1024
}

/// The runtime a test bundle is bound to, from its Info.plist.
public let bundledTestDirectory = Bundle.main.object(forInfoDictionaryKey: "OrchestratorTestRuntime") as? String

/// Where a unit test keeps what the app would write into the person's Library. A test
/// runs in the person's own home, so without this its log landed in theirs (Dec 2).
public let unitTestDirectory: URL? = NSClassFromString("XCTestCase") == nil ? nil
    : FileManager.default.temporaryDirectory.appendingPathComponent("orchestrator-unit-\(ProcessInfo.processInfo.processIdentifier)")

/// A copy made to be looked at first: it never starts a runtime.
public let isPreview = Bundle.main.object(forInfoDictionaryKey: "OrchestratorPreview") as? Bool == true

/// Which runtime the app talks to. A debug or test run never shares the
/// directory of the installed one.
public struct RuntimeLocation: Equatable, Sendable {
    public let directory: URL
    /// A runtime from before the rename listens under its old names.
    public let usesOldNames: Bool

    /// The app only watches a runtime from before the rename. It takes no terminal
    /// over, asks only what changes nothing and writes nothing, until it was switched.
    public var isWatched: Bool { usesOldNames }

    public init(directory: URL, usesOldNames: Bool = false) {
        self.directory = directory
        self.usesOldNames = usesOldNames
    }

    public var apiSocket: String {
        directory.appendingPathComponent(usesOldNames ? "build.sock" : "orchestrator.sock").path
    }

    public var clientSocket: String {
        directory.appendingPathComponent(usesOldNames ? "build-client.sock" : "orchestrator-client.sock").path
    }

    /// `ORCHESTRATOR_RT_DESKTOP_DIR` wins, so tests name their own runtime. The
    /// inherited `ORCHESTRATOR_RT_SOCKET_PATH` is ignored on purpose: an app started
    /// from a pane must not silently bind to that pane's runtime.
    ///
    /// A bundle made for a test names its runtime itself and has no other, so
    /// it stays away from the installed one however it is launched.
    public static func resolve(
        environment: [String: String], home: String, bundled: String? = bundledTestDirectory,
        isUp: (String) -> Bool = { UnixSocket.accepts($0) }
    ) -> RuntimeLocation {
        if let bundled, bundled.hasPrefix("/") {
            return found(in: [bundled], isUp: isUp)
        }
        if let override = environment["ORCHESTRATOR_RT_DESKTOP_DIR"], override.hasPrefix("/") {
            return found(in: [override], isUp: isUp)
        }
        let base: String
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            base = xdg
        } else {
            base = home + "/.config"
        }
        return found(in: [base + "/orchestrator", base + "/build"], isUp: isUp)
    }

    /// The runtime that answers, one of today before one of the old name. The
    /// first directory under today's names when none does.
    private static func found(in directories: [String], isUp: (String) -> Bool) -> RuntimeLocation {
        let places = directories.map { URL(fileURLWithPath: $0) }
        for usesOldNames in [false, true] {
            for place in places {
                let location = RuntimeLocation(directory: place, usesOldNames: usesOldNames)
                if isUp(location.apiSocket) { return location }
            }
        }
        return RuntimeLocation(directory: places[0])
    }
}
