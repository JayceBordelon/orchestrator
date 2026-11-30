import AppKit
import XCTest

@testable import BuildCore
@testable import BuildUI

/// VoiceOver may start an answer. Only a key of the keyboard can finish it.
@MainActor
final class VoiceOverTests: XCTestCase {
    private func key(_ text: String, at time: TimeInterval, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: time,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: 19)!
    }

    private func make() -> (NSWindow, KeyView, () -> [InputSource]) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = KeyView()
        window.contentView = view
        final class Box { var sources: [InputSource] = [] }
        let box = Box()
        view.digit = 2
        view.since = 10
        view.confirm = { box.sources.append($0) }
        return (window, view, { box.sources })
    }

    func testOnlyTheDigitOfTheChoiceConfirms() {
        let (window, view, sources) = make()
        for wrong in ["1", "3", "\r", " ", "y"] {
            view.keyDown(with: key(wrong, at: 20, window: window))
        }
        XCTAssertTrue(sources().isEmpty)
        view.keyDown(with: key("2", at: 20, window: window))
        XCTAssertEqual(sources().count, 1)
    }

    func testTheKeyStillHasToPassTheGuard() {
        let (window, view, sources) = make()
        view.keyDown(with: key("2", at: 20, window: window))
        var answers = AnswerGuard()
        answers.show("p", fingerprint: "q", at: 1)
        // This window is not key, so even the right digit is refused.
        XCTAssertNotEqual(
            answers.judge("p", fingerprint: "q", source: sources()[0]), .allowed)
    }

    func testAQuestionThatChangesCancelsTheConfirmation() {
        let pictures = PictureTests()
        let model = pictures.model()
        let row = PictureTests.rows()[0]
        model.askAloud(row, option: 0)
        XCTAssertNotNil(model.pendingAnswer)
        XCTAssertTrue(model.pendingAnswer!.spoken.contains("cargo nextest run"))
        var changed = PictureTests.rows()
        changed[0].question = Question(text: ["rm -rf /"], options: ["Yes", "No"])
        model.store.show(
            phase: .live, rows: changed, journal: [], master: PictureTests.master, masterState: .idle)
        XCTAssertNil(model.pendingAnswer)
    }

    func testWithoutVoiceOverAPressDoesNothing() throws {
        try XCTSkipIf(NSWorkspace.shared.isVoiceOverEnabled)
        let view = ChoiceView()
        var asked = false
        view.ask = { asked = true }
        XCTAssertFalse(view.accessibilityPerformPress())
        XCTAssertFalse(asked)
    }
}
