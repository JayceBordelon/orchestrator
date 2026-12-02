import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Changes as they are seen, the stage and SwiftUI's fades on one clock.
@MainActor
final class BreakerMotionTests: XCTestCase {
    private func play(_ name: String, agents: Int, size: CGSize = CGSize(width: 1440, height: 900), _ prepare: (inout BreakerWorld) -> Void = { _ in }, _ change: (inout BreakerWorld) -> Void) throws -> [Violation] {
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        let rig = try BreakerRig(size: size, scale: 1, dark: true, moves: true, eases: true, screen: BreakerSceneTests.talk)
        defer { rig.close() }
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day.prefix(agents) { world.apply(.join(name, prompt)) }
        prepare(&world)
        func show() {
            rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .working)
        }
        show()
        try rig.live(3)
        change(&world)
        show()
        var found: [Violation] = [], next = 0.05, last = rig.stage.frames.pane, lastAt = 0.0
        try rig.live(2.5) { at in
            for fault in Oracles.places(rig) + Oracles.inside(rig) where !found.contains(where: { $0.kind == fault.kind }) { found.append(fault) }
            let pane = rig.stage.frames.pane
            // 7 pt in a frame of 120 a second, by the time that really passed.
            let room = max(7, 7 * (at - lastAt) * 120)
            for (edge, moved) in [("top", abs(pane.minY - last.minY)), ("foot", abs(pane.maxY - last.maxY))] where moved > room + 0.5 {
                let kind = "the \(edge) of the pane jumps"
                if !found.contains(where: { $0.kind == kind }) { found.append(Violation(kind: kind, detail: "\(moved) pt in \(Int((at - lastAt) * 1000)) ms, \(Int(at * 1000)) ms after")) }
            }
            (last, lastAt) = (pane, at)
            if at >= next, let out {
                next = at + 0.15
                try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                try MockupGateTests.write(try rig.picture(1), "\(out)/\(name)-\(String(format: "%04d", Int(at * 1000)))ms.png")
            }
        }
        return found
    }

    func testFewerAgentsGrowTheCards() throws {
        let found = try play("fewer", agents: 10) { world in for _ in 0..<6 { world.apply(.leave(0)) } }
        XCTAssertEqual(found, [])
    }

    func testMoreAgentsShrinkTheCards() throws {
        let found = try play("more", agents: 4) { world in for index in 0..<6 { world.apply(.join("new-\(index)", "Look into it.")) } }
        XCTAssertEqual(found, [])
    }

    /// A row that gets taller opens softly. The gaps around it stay.
    func testATallerRowDoesNotJump() throws {
        let found = try play("taller", agents: 10) { $0.apply(.ask(7, ["Shall I run the whole suite with all features on every target and then write the report?"], ["Yes", "No"])) }
        XCTAssertEqual(found, [])
    }

    func testAnAnsweredQuestionDoesNotJump() throws {
        let found = try play("answered", agents: 10, { $0.apply(.ask(7, ["Run it?"], ["Yes", "No"])) }) { $0.apply(.work(7, "Running")) }
        XCTAssertEqual(found, [])
    }

    func testANewNoteCrossesOver() throws {
        let found = try play("note", agents: 3, { world in
            world.apply(.say(0, "I looked at the whole file and moved the lock."))
            world.apply(.idle(0))
        }) { $0.apply(.say(0, "Both tests pass now and the report is in the folder.")) }
        XCTAssertEqual(found, [])
    }

    /// While one leaves, the others stay as strong as they were. A row that counts the
    /// one that leaves takes itself for too wide and fades its edges until it is gone.
    func testWhileOneLeavesTheOthersStay() throws {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1180, height: 760)] {
            let rig = try BreakerRig(size: size, scale: 1, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
            func show() { rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle) }
            show()
            rig.turn(3)
            for _ in 0..<200 where rig.frame(0.05) { }
            let room = rig.stage.frames.row
            XCTAssertEqual(rig.stage.counts.left + rig.stage.counts.right, 0, "all fit at \(Int(size.width))")
            world.apply(.leave(4))
            show()
            rig.turn(1)
            let stay = Set(rig.model.store.rows.map(\.id))
            var worst = 1.0, counted = 0
            for step in 0..<60 {
                _ = rig.frame(1.0 / 60)
                counted = max(counted, rig.stage.counts.left + rig.stage.counts.right)
                if ProcessInfo.processInfo.environment["BREAKER_PRINT"] != nil, step % 3 == 0 { print("frame \(step): \(rig.cards.count) cards, counts \(rig.stage.counts), widths \(rig.cards.prefix(3).map { Int($0.frame.width) }), least pane \(rig.stage.shownPanes.map(\.opacity).min() ?? 0), room \(rig.stage.frames.row.width)") }
                // Only the glass of cards, not of the ones that go.
                for card in rig.cards where stay.contains(card.id) && card.frame.minX >= room.minX - 1 && card.frame.maxX <= room.maxX + 1 {
                    guard let pane = rig.stage.shownPanes.first(where: { abs($0.frame.midX - card.frame.midX) < 0.5 && abs($0.frame.width - card.frame.width) < 0.5 }) else { continue }
                    worst = min(worst, pane.opacity)
                }
            }
            XCTAssertEqual(counted, 0, "a count stands at an edge while all fit, \(Int(size.width))")
            print("leave: \(Int(size.width)) least strength of a card that stays \(worst)")
            XCTAssertGreaterThan(worst, 0.99, "a card at the edge fades while another leaves, \(Int(size.width))")
        }
    }

    // MARK: The real window on 79dc1004

    /// All that is judged of a still window.
    private func still(_ rig: BreakerRig) -> [Violation] {
        Oracles.places(rig) + Oracles.inside(rig) + Oracles.words(rig) + Oracles.inSight(rig) + Oracles.shortened(rig) + Oracles.lastLine(rig)
            + Oracles.askedElsewhere(rig) + Oracles.form(rig) + Oracles.cardInk(rig) + BreakerReader.check(rig)
    }

    /// The window goes through `sizes`, each held for `hold` seconds. Frames come by
    /// the wall's clock, or one a `tick` as in the real run. The rules for motion look
    /// at every frame, all of them at the end of each hold, as the real pictures did,
    /// and once more when all has long settled.
    private func sizes(_ name: String, from: CGSize, _ sizes: [CGSize], scale: CGFloat = 1, hold: Double = 3, tick: Double? = nil) throws -> [String] {
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        let rig = try BreakerRig(size: from, scale: scale, dark: true, moves: true, eases: true, screen: BreakerSceneTests.talk)
        defer { rig.close() }
        var world = BreakerWorld()
        for (name, prompt) in [("docs", "Update the config reference."), ("tests", "Run the whole suite."), ("renderer", "Draw the strands."), ("audit", "Look through the socket code for races.")] { world.apply(.join(name, prompt)) }
        world.apply(.work(0, "Editing src/main.rs"))
        world.apply(.ask(1, ["touch /tmp/from-the-agent?"], ["Yes", "No"]))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .working)
        try rig.live(3)
        var found: [String] = []
        func note(_ faults: [Violation], _ when: String) {
            for fault in faults where !found.contains(where: { $0.hasPrefix(fault.kind) }) { found.append("\(fault.kind) (\(when)): \(fault.detail)") }
        }
        for (index, size) in sizes.enumerated() {
            rig.resize(size)
            let at = "\(Int(size.width))x\(Int(size.height))"
            if let tick {
                for step in 0..<Int((hold / tick).rounded()) { rig.tick(tick); note(Oracles.places(rig) + Oracles.inside(rig), "\(at), tick \(step + 1)") }
            } else {
                try rig.live(hold) { _ in note(Oracles.places(rig) + Oracles.inside(rig), "\(at), moving") }
            }
            note(still(rig), "\(at), \(hold) s after")
            if let out { try MockupGateTests.write(try rig.picture(1), "\(out)/\(name)-\(index)-\(at).png") }
        }
        if let tick { for _ in 0..<Int((10 / tick).rounded()) { rig.tick(tick) } } else { try rig.live(4) }
        note(still(rig), "settled")
        if let out { try MockupGateTests.write(try rig.picture(1), "\(out)/\(name)-settled.png") }
        for line in found { print("\(name): \(line)") }
        return found
    }

    static let wide = CGSize(width: 1608, height: 1004), half = CGSize(width: 864, height: 1084), full = CGSize(width: 1728, height: 1117)

    /// resized, half-left, half-right, state-fullscreen: the cards narrow under the
    /// width that shows a task and widen again.
    func testTheCardsWidenAfterANarrowStep() throws {
        XCTAssertEqual(try sizes("widen", from: Self.wide, [Self.half, Self.full, Self.wide]), [])
    }

    func testTheCardsWidenAfterANarrowStepOneTickASecond() throws {
        XCTAssertEqual(try sizes("widen-ticks", from: Self.wide, [Self.half, Self.full, Self.wide], tick: 1), [])
    }

    /// look-dark-photo: the window is set to its size and pictured 2.8 s later.
    func testTheWindowGrowsAtTheStart() throws {
        XCTAssertEqual(try sizes("grow", from: CGSize(width: 900, height: 600), [Self.wide], hold: 2.8), [])
    }

    func testTheWindowGrowsAtTheStartOneTickASecond() throws {
        XCTAssertEqual(try sizes("grow-ticks", from: CGSize(width: 900, height: 600), [Self.wide], hold: 3, tick: 1), [])
    }

    /// text-200: four cards in the real window with text at twice its size.
    func testTwiceTheTextInTheRealWindow() throws {
        XCTAssertEqual(try sizes("text-200", from: Self.wide, [Self.wide], scale: 2), [])
    }

    /// Cards scrolled away are not moved for nothing.
    func testCardsScrolledAwayAreHidden() throws {
        let rig = try BreakerMatrixTests.rig(CGSize(width: 1180, height: 800), 24, 1, .empty)
        defer { rig.close() }
        let row = rig.stage.frames.row
        // All the hosts of cards, hidden ones included.
        let hosts = MockupGateTests.findAll(NSHostingView<Staged<AgentCard>>.self, in: rig.root)
        func away() -> [(away: Bool, hidden: Bool)] {
            hosts.compactMap { host in
                guard let around = host.superview else { return nil }
                let frame = around.convert(around.bounds, to: rig.stage)
                let isAway = frame.maxX < row.minX - 40 || frame.minX > row.maxX + 40
                return (isAway, around.isHidden)
            }
        }
        let found = away()
        XCTAssertTrue(found.contains { $0.away }, "nothing is out of sight, nothing is tested")
        for (index, card) in found.enumerated() {
            if card.away { XCTAssertTrue(card.hidden, "card \(index) is out of sight and not hidden") }
            else { XCTAssertFalse(card.hidden, "card \(index) is in sight and hidden") }
        }
    }
}
