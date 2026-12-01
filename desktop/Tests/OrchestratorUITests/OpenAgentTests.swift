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
        let lines = DetailView.listed(data)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "R  new name.txt, was old.txt")
        XCTAssertFalse(lines[2].unicodeScalars.contains { $0.value < 32 })
        XCTAssertEqual(lines[3], "RM x, was y")
    }

    /// A repository that names a command for its status does not get it run.
    func testARepositoryCanNotRunACommand() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", folder.path] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        let ran = folder.appendingPathComponent("ran")
        let hook = folder.appendingPathComponent("hook.sh")
        try Data("#!/bin/sh\necho x > '\(ran.path)'\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try git(["init", "-q"])
        try git(["config", "core.fsmonitor", hook.path])
        try Data("a".utf8).write(to: folder.appendingPathComponent("file"))
        try git(["add", "file"])
        try? FileManager.default.removeItem(at: ran)
        let found = await DetailView.changes(in: folder.path)
        XCTAssertEqual(found?.contains("A  file"), true, "\(found ?? [])")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path))
        let none = await DetailView.changes(in: "/tmp")
        XCTAssertNil(none)
    }
}
