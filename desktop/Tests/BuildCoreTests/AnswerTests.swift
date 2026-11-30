import XCTest

@testable import BuildCore

/// An agent's question is only ever answered by a person who saw it.
final class AnswerTests: XCTestCase {
    func click(
        at time: TimeInterval, released: TimeInterval? = nil, active: Bool = true, key: Bool = true,
        since: TimeInterval = 0, process: Int64 = 0
    ) -> InputSource {
        InputSource(
            kind: .click, pressedAt: time, releasedAt: released ?? time + 0.05, process: process,
            appActive: active, windowKey: key, keySince: since)
    }

    func key(at time: TimeInterval, focus: TimeInterval?, isRepeat: Bool = false) -> InputSource {
        InputSource(
            kind: .key, pressedAt: time, releasedAt: time, isRepeat: isRepeat, appActive: true,
            windowKey: true, keySince: 0, focusSince: focus)
    }

    func shown(_ fingerprint: String = "q", at time: TimeInterval = 10) -> AnswerGuard {
        var answers = AnswerGuard()
        answers.show("p", fingerprint: fingerprint, at: time)
        return answers
    }

    func assertRefused(
        _ answers: AnswerGuard, _ source: InputSource, _ fingerprint: String = "q",
        line: UInt = #line
    ) {
        if answers.judge("p", fingerprint: fingerprint, source: source) == .allowed {
            XCTFail("was allowed", line: line)
        }
    }

    func testARealClickOnAQuestionThatWasSeen() {
        XCTAssertEqual(
            shown().judge("p", fingerprint: "q", source: click(at: 10.5)), .allowed)
    }

    func testAWindowThatOpensUnderThePointer() {
        // The person clicks where another app was. The window is key only
        // from that click on.
        assertRefused(shown(at: 10), click(at: 10.0, since: 10.0))
        assertRefused(shown(at: 10), click(at: 10.9, since: 10.8))
        // The press was before the window came, only the release landed.
        assertRefused(shown(at: 10), click(at: 9.9, released: 12, since: 10))
        // A window that never became key.
        assertRefused(shown(at: 10), click(at: 20, since: .infinity))
    }

    func testTheQuestionChangesAsItIsClicked() {
        var answers = shown("old")
        answers.show("p", fingerprint: "new", at: 19.9)
        assertRefused(answers, click(at: 20), "new")
        // The person pressed on the old one.
        assertRefused(answers, click(at: 20), "old")
        XCTAssertEqual(answers.judge("p", fingerprint: "new", source: click(at: 20.4)), .allowed)
    }

    func testAQuestionThatComesBackStartsAnew() {
        var answers = shown("a")
        answers.show("p", fingerprint: "b", at: 11)
        answers.show("p", fingerprint: "a", at: 12)
        assertRefused(answers, click(at: 12.2), "a")
        answers.hide("p")
        assertRefused(answers, click(at: 30), "a")
    }

    func testACardThatSlidesUnderThePointer() {
        var answers = shown(at: 10)
        answers.moved("p", at: 19.8)
        assertRefused(answers, click(at: 20))
        XCTAssertEqual(answers.judge("p", fingerprint: "q", source: click(at: 20.3)), .allowed)
        // A card that is not shown does not become shown by moving.
        var none = AnswerGuard()
        none.moved("p", at: 1)
        assertRefused(none, click(at: 20))
    }

    func testTimeOnScreen() {
        assertRefused(shown(at: 10), click(at: 10.49))
        assertRefused(AnswerGuard(), click(at: 100))
        var gone = shown()
        gone.hideAll()
        assertRefused(gone, click(at: 100))
    }

    func testAWindowInTheBack() {
        assertRefused(shown(), click(at: 20, active: false))
        assertRefused(shown(), click(at: 20, key: false))
    }

    func testEventsThatArePosted() {
        assertRefused(shown(), click(at: 20, process: 4711))
        assertRefused(
            shown(),
            InputSource(
                kind: .none, pressedAt: 20, releasedAt: 20, appActive: true, windowKey: true,
                keySince: 0))
    }

    func testKeys() {
        assertRefused(shown(), key(at: 20, focus: nil))
        assertRefused(shown(), key(at: 20, focus: 19.8))
        assertRefused(shown(), key(at: 20, focus: 12, isRepeat: true))
        XCTAssertEqual(
            shown().judge("p", fingerprint: "q", source: key(at: 20, focus: 12)), .allowed)
    }

    /// Every line that can send something to a program. A new one has to be
    /// looked at and added here by hand.
    func testEveryPathThatCanSendInputIsKnown() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let sends = [
            "stream?.input(", "stream?.send(", "send(.input", "send(.mouse", "send(.scroll",
            "send(.clipboardImage", "\"pane.send_text\"", "\"pane.send_keys\"", "\"pane.send_input\"",
            "\"agent.prompt\"", "\"agent.answer\"", "\"agent.send_keys\"", "\"agent.start\"",
        ]
        var found: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.hasPrefix("//"), sends.contains(where: text.contains) {
                    found.append("\(file.lastPathComponent): \(text)")
                }
            }
        }
        XCTAssertEqual(
            found.sorted(),
            [
                // Master only, or `agent.prompt`, which the server refuses for
                // an agent that asks something.
                "SessionStore.swift: \"Ask master\", \"agent.prompt\", [\"target\": master.paneID, \"text\": text])",
                "SessionStore.swift: await perform(\"Reply to \\(row.name)\", \"agent.prompt\", [\"target\": row.id, \"text\": text])",
                // Checked to be working, in a fresh snapshot.
                "SessionStore.swift: await perform(\"Stop \\(row.name)\", \"pane.send_keys\", [\"pane_id\": row.id, \"keys\": [\"esc\"]])",
                // Behind AnswerGuard.
                "SessionStore.swift: \"agent.answer\",",
                // Behind mayInput, which asks AnswerGuard.
                "TerminalHost.swift: self.stream?.send(.clipboardImage(ext: \"png\", $0))",
                "TerminalHost.swift: stream?.input(Self.bracketed(text))",
                "TerminalHost.swift: stream?.input(data)",
                "TerminalHost.swift: stream?.send(.mouse(action, column: column, row: row, modifiers: modifiers(event)))",
                "TerminalHost.swift: stream?.send(.scroll(",
                // The stream itself. Only master keeps keys while it is away.
                "TerminalStream.swift: if !pending.isEmpty { send(.input(pending)) }",
                "TerminalStream.swift: send(.input(data.subdata(in: offset..<end)))",
            ].sorted())
    }
}
