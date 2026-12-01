import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Opening an agent: a sheet over the orchestrator alone, at once, and back.
@MainActor
final class OpenAgentTests: XCTestCase {
    private func rig() throws -> BreakerRig {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(4)
        return rig
    }

    func testItOpensAtOnceOverTheOrchestratorAloneAndGoes() throws {
        let rig = try rig()
        defer { rig.close() }
        let before = rig.stage.frames, ids = rig.model.store.rows.map(\.id)
        var slowest = 0.0
        for id in ids + ids.reversed() {
            let began = CACurrentMediaTime()
            rig.model.select(id)
            rig.stage.layoutSubtreeIfNeeded()
            rig.turn(1)
            slowest = max(slowest, CACurrentMediaTime() - began)
            XCTAssertEqual(rig.model.openRows.map(\.id), [id], "one at a time")
            XCTAssertNotNil(rig.model.pool.existing(id)?.window, "its terminal is there")
            XCTAssertEqual(rig.stage.frames.row, before.row, "the row stays")
            XCTAssertEqual(rig.stage.frames.bar, before.bar, "the bar stays")
            let host = try XCTUnwrap(rig.model.pool.existing(id))
            let frame = host.convert(host.bounds, to: rig.stage)
            XCTAssertTrue(rig.stage.frames.pane.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) in \(rig.stage.frames.pane)")
            XCTAssertEqual(rig.stage.window?.firstResponder is MessageText, true, "the cursor stays in the message")
        }
        print("open slowest \(Int(slowest * 1000)) ms")
        rig.model.escape()
        rig.turn(2)
        XCTAssertTrue(rig.model.openRows.isEmpty)
        XCTAssertTrue(rig.stage.window?.firstResponder is MessageText)
        XCTAssertEqual(ids.filter { rig.model.pool.existing($0) != nil }, [], "no terminal of an agent is kept")
    }

    /// A second press on its card, and one that ends, both close it.
    func testItsCardClosesItAndSoDoesItsEnd() throws {
        let rig = try rig()
        defer { rig.close() }
        let id = rig.model.store.rows[1].id
        rig.model.toggle(id)
        XCTAssertEqual(rig.model.openRows.count, 1)
        rig.model.toggle(id)
        XCTAssertTrue(rig.model.openRows.isEmpty)
        rig.model.select(id)
        let left = rig.model.store.rows.filter { $0.id != id }
        rig.model.store.show(phase: .live, rows: left, journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(2)
        XCTAssertTrue(rig.model.openRows.isEmpty)
    }

    func testARenameIsOneLineAndTextIsClean() {
        let data = Data("R  new name.txt\0old.txt\0 M a.swift\0?? b\u{1b}[31m.txt\0RM x\0y\0".utf8)
        let lines = Changes.listed(data)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "R  new name.txt, was old.txt")
        XCTAssertFalse(lines[2].unicodeScalars.contains { $0.value < 32 })
        XCTAssertEqual(lines[3], "RM x, was y")
    }
}
