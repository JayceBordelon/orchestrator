import AppKit
import BuildUI

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let quiet = ProcessInfo.processInfo.environment["BUILD_RT_DESKTOP_QUIET"] == "1"
    app.setActivationPolicy(quiet ? .accessory : .regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
