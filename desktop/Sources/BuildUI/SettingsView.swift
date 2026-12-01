import AppKit
import SwiftUI

/// Few settings, each with an effect one can see while it is open.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var textScale = Double(Preferences.textScale)
    @State private var lights = Preferences.lights
    @State private var badge = Preferences.badge

    var body: some View {
        VStack(alignment: .leading, spacing: 2 * Theme.unit) {
            if let bypass = model.bypass {
                group("Agents") {
                    Toggle(
                        "Run without permission questions",
                        isOn: Binding(get: { bypass == .on }, set: { model.setBypass($0) }))
                    Fit(
                        "For the orchestrator and every agent from its next start on. They can then run any command.",
                        .small, color: Theme.muted)
                }
            }
            group("Text") {
                Slider(value: $textScale, in: 0.8...2, step: 0.1) { Fit("Size") } minimumValueLabel: {
                    Fit("80 percent", .small, color: Theme.muted, whole: true)
                } maximumValueLabel: {
                    Fit("200", .small, color: Theme.muted, whole: true)
                }
                .labelsHidden()
                .accessibilityLabel("Size of all text")
            }
            group("Look") {
                Toggle("Light between agents", isOn: $lights)
                Toggle("Number of agents that need you in the Dock", isOn: $badge)
            }
        }
        .padding(3 * Theme.unit)
        .frame(width: 420)
        .onChange(of: textScale) { Preferences.textScale = textScale; apply() }
        .onChange(of: lights) { Preferences.lights = lights; apply() }
        .onChange(of: badge) { Preferences.badge = badge; apply() }
    }

    private func group(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.unit) {
            Fit(title, .title)
            content()
        }
    }

    private func apply() { NotificationCenter.default.post(name: SolidSurfaces.changed, object: nil) }
}

@MainActor
enum SettingsWindow {
    private static var open: NSWindow?

    static func show(_ model: AppModel) {
        let window = open ?? NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        if open == nil {
            window.title = TestRun.isOn ? "TEST settings" : "Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.center()
            open = window
        }
        if !TestRun.isHidden { window.makeKeyAndOrderFront(nil) }
    }
}
