import AppKit
import XCTest

@testable import BuildCore
@testable import BuildUI

/// One small failing test for each bug in BUGS.md, by its number.
@MainActor
final class BreakerBugTests: XCTestCase {
    private func rig(
        _ events: [BreakerWorld.Event], size: CGSize = CGSize(width: 1440, height: 900), dark: Bool = true, screen: String = ""
    ) throws -> (BreakerRig, BreakerWorld) {
        let rig = try BreakerRig(size: size, scale: 1, dark: dark, moves: false, screen: screen)
        var world = BreakerWorld()
        for event in events { world.apply(event) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(4)
        for _ in 0..<60 { _ = rig.frame(0.05) }
        rig.turn(2)
        return (rig, world)
    }

    /// B1. Claude wraps its prose. A note is the sentence and not its first row.
    func testB1ANoteIsTheWholeSentence() throws {
        let said = "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width."
        let (rig, _) = try rig([.join("tests", "Run"), .say(0, said), .idle(0)])
        defer { rig.close() }
        XCTAssertEqual(rig.model.store.rows.first?.activity, said)
    }

    /// B3. The text of a card is not sliced at its foot.
    func testB3NoTextIsSlicedAtTheFootOfACard() throws {
        let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + [BreakerSceneTests.asks(7)], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        XCTAssertEqual(Oracles.cardInk(rig), [])
    }

    /// B5. The bar and the card show the line that asks, as it was asked.
    func testB5TheLineThatAsksIsShown() throws {
        let (rig, _) = try rig([.join("tests", "Run"), BreakerSceneTests.asks(0)])
        defer { rig.close() }
        let gist = try XCTUnwrap(rig.model.store.rows.first?.question?.gist)
        XCTAssertFalse(gist.hasSuffix(".?"), gist)
        XCTAssertEqual(gist, "Which of the three shall I build?")
    }

    /// B6. Wide characters take two cells, the second is no space.
    func testB6WideTextInAPillHasNoSpacesOfItsOwn() throws {
        let (rig, _) = try rig([], screen: "\u{1b}[48;5;237m> 日本語と絵文字 \u{1b}[0m\n")
        defer { rig.close() }
        XCTAssertEqual(rig.terminal?.saidTexts, ["日本語と絵文字"])
    }

    /// B7. An emoji the person sent is in what they said.
    func testB7EmojiInAPillStay() throws {
        let (rig, _) = try rig([], screen: "\u{1b}[48;5;237m> ship it 🚀 now \u{1b}[0m\n\n\u{1b}[48;5;237m> e\u{301}te 👩‍👩‍👧‍👦 \u{1b}[0m\n")
        defer { rig.close() }
        XCTAssertEqual(rig.terminal?.saidTexts.first.map { $0.contains("🚀") }, true, "\(rig.terminal?.saidTexts ?? [])")
        XCTAssertEqual(rig.terminal?.saidTexts.last.map { $0.contains("👩‍👩‍👧‍👦") }, true, "\(rig.terminal?.saidTexts ?? [])")
    }

    /// B9. Every text on a narrow card keeps 4.5 on what is drawn behind it.
    func testB9ContrastOnNarrowCards() throws {
        for dark in [true, false] {
            let (rig, _) = try rig(
                BreakerSceneTests.day.map { .join($0.0, $0.1) } + [.ask(7, ["Run it?"], ["Yes", "No"]), .finish(1), .fail(6), .fail(3)], dark: dark)
            defer { rig.close() }
            XCTAssertEqual(Oracles.contrast(rig), [])
        }
    }

    /// B4. When some leave, the cards that stay keep inside the window.
    func testB4CardsStayInTheWindowWhileOthersLeave() throws {
        var motion = RowMotion()
        let ids = (0..<10).map { "a\($0)" }, inner: CGFloat = 1402
        motion.follow(ids, inner: inner, height: 122, animated: true)
        motion.follow(Array(ids.suffix(4)), inner: inner, height: 122, animated: true)
        var worst: CGFloat = 0
        for _ in 0..<600 {
            _ = motion.advance(1.0 / 120)
            for place in motion.places(inner: inner, full: 122) { worst = max(worst, place.frame.maxX - inner, -place.frame.minX) }
        }
        XCTAssertLessThan(worst, 0.5, "a card is \(worst) pt outside the row")
    }

    /// B8. What an agent said last before its program ended is its note.
    func testB8AGoneAgentKeepsItsLastWords() throws {
        let runtime = ScriptedRuntime()
        defer { runtime.end() }
        runtime.change { $0.join("tests", "Run") }
        runtime.start()
        let store = SessionStore(location: runtime.location, launcher: ServerLauncher(binary: nil))
        store.start()
        defer { store.stop() }
        let end = Date().addingTimeInterval(2)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        runtime.change { world in
            world.apply(.say(0, "error: could not parse session.json"))
            world.apply(.fail(0))
        }
        let later = Date().addingTimeInterval(3)
        while Date() < later { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(store.rows.first?.state, .failed)
        XCTAssertEqual(store.rows.first?.activity, "error: could not parse session.json")
    }
}
