import AppKit
import OrchestratorUI

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let quiet = AppDelegate.quiet || AppDelegate.hidden
    app.setActivationPolicy(quiet ? .accessory : .regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
