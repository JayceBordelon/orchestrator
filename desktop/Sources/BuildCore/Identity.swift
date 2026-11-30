import Foundation

/// Every user visible name in one place, like `src/fork_identity.rs`.
public enum Identity {
    public static let productName = "build"
    public static let bundleID = "dev.build.desktop"
    /// Protocol of the client socket this app was written for.
    public static let clientProtocol: UInt32 = 22
    public static let maxFrame = 32 * 1024 * 1024
}

/// The runtime a test bundle is bound to, from its Info.plist.
public let bundledTestDirectory = Bundle.main.object(forInfoDictionaryKey: "BuildTestRuntime") as? String

/// Which runtime the app talks to. A debug or test run never shares the
/// directory of the installed one.
public struct RuntimeLocation: Equatable, Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public var apiSocket: String { directory.appendingPathComponent("build.sock").path }
    public var clientSocket: String { directory.appendingPathComponent("build-client.sock").path }

    /// `ORCHESTRATOR_RT_DESKTOP_DIR` wins, so tests name their own runtime. The
    /// inherited `ORCHESTRATOR_RT_SOCKET_PATH` is ignored on purpose: an app started
    /// from a pane must not silently bind to that pane's runtime.
    ///
    /// A bundle made for a test names its runtime itself and has no other, so
    /// it stays away from the installed one however it is launched.
    public static func resolve(
        environment: [String: String], home: String, bundled: String? = bundledTestDirectory
    ) -> RuntimeLocation {
        if let bundled, bundled.hasPrefix("/") {
            return RuntimeLocation(directory: URL(fileURLWithPath: bundled))
        }
        if let override = environment["ORCHESTRATOR_RT_DESKTOP_DIR"], override.hasPrefix("/") {
            return RuntimeLocation(directory: URL(fileURLWithPath: override))
        }
        let base: String
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            base = xdg
        } else {
            base = home + "/.config"
        }
        return RuntimeLocation(directory: URL(fileURLWithPath: base + "/" + Identity.productName))
    }
}
