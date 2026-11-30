import AppKit
import SwiftUI

/// Few settings, each with an effect one can see while it is open.
struct SettingsView: View {
    @State private var density = Preferences.terminalDensity
    @State private var textScale = Double(Preferences.textScale)
    @State private var fontSize = Double(Preferences.fontSize)
    @State private var glow = Preferences.glow
    @State private var strands = Preferences.strands
    @State private var columns = Double(Preferences.maxColumns)
    @State private var solid = Preferences.defaults.bool(forKey: "opaque")

    var body: some View {
        VStack(alignment: .leading, spacing: 2 * Theme.unit) {
            group("Panes") {
                Slider(value: $density, in: Preferences.Clarity.clear.rawValue...1)
                    .accessibilityLabel("How dense the terminal panes are")
                WrapLayout(spacing: Theme.unit) {
                    ForEach(Preferences.Clarity.allCases) { stop in
                        Button(stop.name) { density = stop.rawValue }
                    }
                }
                Toggle("Solid surfaces everywhere", isOn: $solid)
                Toggle("Light circles what works", isOn: $glow)
                Toggle("Show what master and agents send each other", isOn: $strands)
            }
            group("Text") {
                Fit("Interface, \(Int((textScale * 100).rounded())) percent")
                Slider(value: $textScale, in: 0.85...1.6)
                    .accessibilityLabel("Size of the interface text")
                Fit("Terminals, \(Int(fontSize)) points")
                Slider(value: $fontSize, in: 8...32, step: 1)
                    .accessibilityLabel("Size of the terminal text")
                Fit("Longest line at master, \(Int(columns)) characters")
                Slider(value: $columns, in: 60...240, step: 10)
                    .accessibilityLabel("Longest line at master")
            }
        }
        .padding(3 * Theme.unit)
        .frame(width: 420)
        .onChange(of: density) { Preferences.terminalDensity = density; apply() }
        .onChange(of: textScale) { Preferences.textScale = textScale; apply() }
        .onChange(of: fontSize) { Preferences.fontSize = fontSize; apply() }
        .onChange(of: glow) { Preferences.glow = glow; apply() }
        .onChange(of: strands) { Preferences.strands = strands; apply() }
        .onChange(of: columns) { Preferences.maxColumns = Int(columns); apply() }
        .onChange(of: solid) { Preferences.defaults.set(solid, forKey: "opaque"); apply() }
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

    static func show() {
        let window = open ?? NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        if open == nil {
            window.title = TestRun.isOn ? "TEST settings" : "Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView())
            window.center()
            open = window
        }
        if !TestRun.isHidden { window.makeKeyAndOrderFront(nil) }
    }
}
