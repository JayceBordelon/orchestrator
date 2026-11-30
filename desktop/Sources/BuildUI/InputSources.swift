import AppKit
import BuildCore
import SwiftUI

/// Reads what the current event really is.
@MainActor
enum InputSources {
    /// When each window last became key. A window not in here never did.
    static var keySince: [ObjectIdentifier: TimeInterval] = [:]
    static var lastPress: (window: ObjectIdentifier, at: TimeInterval)?

    static func windowBecameKey(_ window: NSWindow) {
        keySince[ObjectIdentifier(window)] = ProcessInfo.processInfo.systemUptime
    }

    static func windowResignedKey(_ window: NSWindow) {
        keySince[ObjectIdentifier(window)] = nil
    }

    static func current(for window: NSWindow?, focusSince: TimeInterval?) -> InputSource {
        guard let window, let event = NSApp.currentEvent, event.window === window else {
            return InputSource(
                kind: .none, pressedAt: 0, releasedAt: 0, appActive: NSApp.isActive,
                windowKey: window?.isKeyWindow ?? false, keySince: .infinity)
        }
        return of(event, window: window, pressedAt: event.timestamp, focusSince: focusSince)
    }

    static func of(
        _ event: NSEvent, window: NSWindow, pressedAt: TimeInterval, focusSince: TimeInterval?
    ) -> InputSource {
        let kind: InputSource.Kind
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
            .scrollWheel: kind = .click
        case .keyDown: kind = .key
        default: kind = .none
        }
        return InputSource(
            kind: kind, pressedAt: pressedAt, releasedAt: event.timestamp,
            isRepeat: event.type == .keyDown && event.isARepeat,
            process: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0,
            appActive: NSApp.isActive, windowKey: window.isKeyWindow,
            keySince: keySince[ObjectIdentifier(window)] ?? .infinity, focusSince: focusSince)
    }
}

/// One choice of a question. Not a SwiftUI button, because that one also
/// answers to focus, accessibility presses and the click that activates the
/// window. This takes a press and a release of the mouse on itself.
struct ChoiceArea: NSViewRepresentable {
    let label: String
    let fingerprint: String
    let choose: (InputSource) -> Void

    func makeNSView(context: Context) -> ChoiceView { ChoiceView() }

    func updateNSView(_ view: ChoiceView, context: Context) {
        // A press on one question never counts for the next one.
        if view.fingerprint != fingerprint { view.pressed = nil }
        view.fingerprint = fingerprint
        view.choose = choose
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityLabel(label)
    }
}

final class ChoiceView: NSView {
    var fingerprint = ""
    var choose: ((InputSource) -> Void)?
    var pressed: TimeInterval?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        pressed = event.clickCount == 1 ? event.timestamp : nil
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, let window,
            bounds.contains(convert(event.locationInWindow, from: nil))
        else { return }
        choose?(InputSources.of(event, window: window, pressedAt: pressed, focusSince: nil))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
