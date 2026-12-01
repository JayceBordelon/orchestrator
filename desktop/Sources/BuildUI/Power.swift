import AppKit
import IOKit.ps

/// Whether the Mac should be spared. Read now and then, not for each picture.
@MainActor
enum Power {
    private static var read = 0.0
    private static var saving = false

    static var isSaving: Bool {
        let now = CACurrentMediaTime()
        guard now - read > 5 else { return saving }
        read = now
        let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?
        saving = ProcessInfo.processInfo.isLowPowerModeEnabled || source == kIOPMBatteryPowerKey
        return saving
    }
}
