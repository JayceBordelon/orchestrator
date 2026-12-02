import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Opening an agent: its page in place of the conversation, at once, and back.
@MainActor
final class OpenAgentTests: XCTestCase {
    private func rig() throws -> BreakerRig {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        rig.model.store.show(phase: .live, rows: PictureTests.rows(), journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(4)
        return rig
    }

    /// A second press on its row, and one that ends, both close it.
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
