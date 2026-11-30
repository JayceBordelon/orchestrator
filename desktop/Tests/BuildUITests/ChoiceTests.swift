import AppKit
import XCTest

@testable import BuildCore
@testable import BuildUI

/// The view that takes the click, with events as the system would send them.
@MainActor
final class ChoiceTests: XCTestCase {
    private func event(_ type: NSEvent.EventType, in window: NSWindow, at time: TimeInterval, x: CGFloat = 10)
        -> NSEvent
    {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: 10), modifierFlags: [], timestamp: time,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: 1)!
    }

    private func make() -> (NSWindow, ChoiceView, () -> [InputSource]) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = ChoiceView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        window.contentView = view
        final class Box { var sources: [InputSource] = [] }
        let box = Box()
        view.choose = { box.sources.append($0) }
        return (window, view, { box.sources })
    }

    func testTheClickThatActivatesTheWindowIsNotTaken() {
        let (window, view, _) = make()
        XCTAssertFalse(view.acceptsFirstMouse(for: event(.leftMouseDown, in: window, at: 1)))
        XCTAssertFalse(view.acceptsFirstResponder)
    }

    func testAWindowThatIsNotKeyGivesASourceThatIsRefused() {
        let (window, view, sources) = make()
        view.mouseDown(with: event(.leftMouseDown, in: window, at: 100))
        view.mouseUp(with: event(.leftMouseUp, in: window, at: 100.1))
        XCTAssertEqual(sources().count, 1)
        var answers = AnswerGuard()
        answers.show("p", fingerprint: "q", at: 1)
        XCTAssertNotEqual(
            answers.judge("p", fingerprint: "q", source: sources()[0]), .allowed)
    }

    func testAReleaseWithoutItsPressDoesNothing() {
        let (window, view, sources) = make()
        view.mouseUp(with: event(.leftMouseUp, in: window, at: 5))
        XCTAssertTrue(sources().isEmpty)
    }

    func testAReleaseOutsideDoesNothing() {
        let (window, view, sources) = make()
        view.mouseDown(with: event(.leftMouseDown, in: window, at: 5))
        view.mouseUp(with: event(.leftMouseUp, in: window, at: 6, x: 500))
        XCTAssertTrue(sources().isEmpty)
    }

    func testAPressOnAQuestionThatIsReplacedDoesNothing() {
        let (window, view, sources) = make()
        view.fingerprint = "old"
        view.mouseDown(with: event(.leftMouseDown, in: window, at: 5))
        // What updateNSView does for a new question.
        if view.fingerprint != "new" { view.pressed = nil }
        view.mouseUp(with: event(.leftMouseUp, in: window, at: 5.1))
        XCTAssertTrue(sources().isEmpty)
    }

    func testAccessibilityCanNotPressIt() {
        let (_, view, sources) = make()
        _ = view.accessibilityPerformPress()
        XCTAssertTrue(sources().isEmpty)
    }
}
