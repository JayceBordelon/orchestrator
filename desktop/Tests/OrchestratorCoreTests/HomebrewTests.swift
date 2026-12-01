import XCTest

@testable import OrchestratorCore

/// With a fake brew. The real one is never run by a test.
final class HomebrewTests: XCTestCase {
    private func brew(_ script: String, silence: TimeInterval = 30) throws -> (Homebrew, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("brew")
        try ("#!/bin/sh\n" + script).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let home = directory.path
        return (
            Homebrew(binary: file.path, silence: silence) { ["PATH": "/usr/bin:/bin", "OUT": home] },
            directory
        )
    }

    func testItRunsUpgradeWithoutStdinAndReportsLines() async throws {
        let (homebrew, directory) = try brew(
            "echo \"$@\" > $OUT/args; read x && echo stdin > $OUT/stdin; echo '==> Pouring zig'; exit 0")
        let lines = Lines()
        let outcome = await homebrew.upgrade { lines.add($0) }
        XCTAssertEqual(outcome, .upgraded)
        XCTAssertEqual(
            try String(contentsOf: directory.appendingPathComponent("args"), encoding: .utf8),
            "upgrade --yes\n")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("stdin").path))
        XCTAssertEqual(lines.all, ["Pouring zig"])
    }

    func testFailingMissingAndOfflineLeadOn() async throws {
        let (failing, _) = try brew("echo 'curl: could not resolve host'; exit 1")
        let failed = await failing.upgrade { _ in }
        XCTAssertEqual(failed, .failed(1))
        let none = await Homebrew(binary: nil).upgrade { _ in }
        XCTAssertEqual(none, .missing)
        let gone = await Homebrew(binary: "/nonexistent/brew") { [:] }.upgrade { _ in }
        XCTAssertEqual(gone, .missing)
    }

    func testSkipGoesOnAtOnceEvenWhenBrewDoesNot() async throws {
        let (homebrew, _) = try brew("trap '' INT; sleep 5")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { homebrew.skip() }
        let start = Date()
        let outcome = await homebrew.upgrade { _ in }
        XCTAssertEqual(outcome, .skipped)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testSilenceLeadsOn() async throws {
        let (homebrew, _) = try brew("sleep 6", silence: 0.5)
        let outcome = await homebrew.upgrade { _ in }
        XCTAssertEqual(outcome, .silent)
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }
}
