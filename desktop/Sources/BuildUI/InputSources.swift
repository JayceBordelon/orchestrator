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
    let ask: () -> Void
    let choose: (InputSource) -> Void

    func makeNSView(context: Context) -> ChoiceView { ChoiceView() }

    func updateNSView(_ view: ChoiceView, context: Context) {
        // A press on one question never counts for the next one.
        if view.fingerprint != fingerprint { view.pressed = nil }
        view.fingerprint = fingerprint
        view.choose = choose
        view.ask = ask
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(label)
        view.setAccessibilityHelp("Asks you to confirm with a key.")
    }
}

final class ChoiceView: NSView {
    var fingerprint = ""
    var choose: ((InputSource) -> Void)?
    var ask: (() -> Void)?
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

    /// A press from VoiceOver comes from another process, and so could any
    /// other. It never answers. It opens a confirmation that only a key of
    /// the keyboard can give.
    override func accessibilityPerformPress() -> Bool {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return false }
        ask?()
        return true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The confirmation of an answer, spoken by VoiceOver.
struct ConfirmAnswer: View {
    @ObservedObject var model: AppModel
    let pending: AppModel.PendingAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5 * Theme.unit) {
            Fit("Answer \(pending.row.name)?", .big)
            Fit(pending.spoken, lines: 12)
            Fit("Press \(pending.option + 1) to send it, Escape to keep it open.", color: Theme.muted, lines: 4)
        }
        .padding(2.5 * Theme.unit)
        .frame(width: 440, alignment: .leading)
        .background(Panel(opacity: 0.96) { Color.clear })
        .background(KeyCatcher(digit: pending.option + 1, since: pending.since) { source in
            model.confirmAnswer(source)
        } cancel: {
            model.cancelAnswer()
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            NSAccessibility.post(
                element: NSApp.keyWindow ?? NSApp as Any, notification: .announcementRequested,
                userInfo: [
                    .announcement: "Answer \(pending.row.name)? \(pending.spoken) Press \(pending.option + 1) to send it, Escape to keep it open.",
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }
}

private struct KeyCatcher: NSViewRepresentable {
    let digit: Int
    let since: TimeInterval
    let confirm: (InputSource) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.digit = digit
        view.since = since
        view.confirm = confirm
        view.cancel = cancel
    }
}

final class KeyView: NSView {
    var digit = 0
    var since: TimeInterval = 0
    var confirm: ((InputSource) -> Void)?
    var cancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let window else { return }
        if event.keyCode == 53 { return cancel?() ?? () }
        guard event.charactersIgnoringModifiers == "\(digit)",
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return NSSound.beep() }
        confirm?(InputSources.of(event, window: window, pressedAt: event.timestamp, focusSince: since))
    }
}
