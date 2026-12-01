import AppKit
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
            for fault in Oracles.places(rig) where !found.contains(where: { $0.kind == fault.kind }) { found.append(fault) }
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
}
