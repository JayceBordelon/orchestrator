import CoreServices
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// The folders of lanes are watched beside the project's own, from the moment an
/// agent works there, and what changes in them is told like any other change.
final class LaneWatchTests: XCTestCase {
    private var base = ""

    override func setUpWithError() throws {
        base = PathKey.canonical(NSTemporaryDirectory()) + "/lanewatch-\(UUID().uuidString.prefix(8))"
        for folder in ["shop/src", "shop-scout/src", "shop-scout/node_modules/pkg", "shop-fixer/src"] {
            try FileManager.default.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: base) }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var _paths: [String] = []
        var paths: [String] { lock.withLock { _paths } }
        func add(_ batch: DiskBatch) { lock.withLock { _paths.append(contentsOf: batch.changes.map(\.path)) } }
    }

    private func wait(_ story: Story, for what: String, seconds: Double = 5, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { Thread.sleep(forTimeInterval: 0.02) }
        story.expect(done(), "waited up to \(seconds) s for \(what)", actual: "it did not come")
    }

    func testALanesFolderIsWatchedFromWhenItIsNamedAndNotBefore() throws {
        let story = Story()
        let heard = Heard()
        let watcher = ProjectWatcher(root: base + "/shop") { heard.add($0) }
        watcher.start()
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.6)
        story.given("the project is watched, and scout's worktree beside it is not yet")
        story.expect(watcher.alsoWatched, [], "nothing is watched beside the project")
        try "one\n".write(toFile: base + "/shop-scout/src/a.ts", atomically: false, encoding: .utf8)
        try "mine\n".write(toFile: base + "/shop/src/a.ts", atomically: false, encoding: .utf8)
        wait(story, for: "the project's own change") { heard.paths.contains(base + "/shop/src/a.ts") }
        story.expect(heard.paths.contains(base + "/shop-scout/src/a.ts"), false, "a change in a folder that is not watched is not told")

        story.when("scout's worktree is named as a lane")
        watcher.also([base + "/shop-scout"])
        story.expect(watcher.alsoWatched, [base + "/shop-scout"], "it is watched beside the project now")
        Thread.sleep(forTimeInterval: 0.6)
        try "two\n".write(toFile: base + "/shop-scout/src/a.ts", atomically: false, encoding: .utf8)
        try "x\n".write(toFile: base + "/shop-scout/node_modules/pkg/index.js", atomically: false, encoding: .utf8)
        try "mine again\n".write(toFile: base + "/shop/src/a.ts", atomically: false, encoding: .utf8)
        wait(story, for: "the change in scout's lane") { heard.paths.contains(base + "/shop-scout/src/a.ts") }
        wait(story, for: "the project's own second change") { heard.paths.filter { $0 == self.base + "/shop/src/a.ts" }.count >= 2 }
        story.expect(heard.paths.contains { $0.contains("node_modules") }, false, "what tools keep for themselves is left out in a lane too")

        story.when("the lane is fixer's instead")
        watcher.also([base + "/shop-fixer"])
        Thread.sleep(forTimeInterval: 0.6)
        let before = heard.paths.count
        try "three\n".write(toFile: base + "/shop-scout/src/a.ts", atomically: false, encoding: .utf8)
        try "fix\n".write(toFile: base + "/shop-fixer/src/b.ts", atomically: false, encoding: .utf8)
        wait(story, for: "the change in fixer's lane") { heard.paths.contains(base + "/shop-fixer/src/b.ts") }
        Thread.sleep(forTimeInterval: 0.3)
        story.expect(heard.paths.dropFirst(before).contains(base + "/shop-scout/src/a.ts"), false, "scout's folder is not watched any more")
    }

    @discardableResult
    private func git(_ folder: String, _ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@t.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": base, "GIT_CONFIG_NOSYSTEM": "1"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        process.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) in \(folder) failed: \(text)")
        return text
    }

    func testWhatALanesOwnGitignoreLeavesOutIsNotToldAndALaneUnderAFolderNamedTargetIsNotLeftOutWhole() throws {
        let story = Story()
        story.given("a repository with *.log ignored, and a worktree of it that lies under a folder called target")
        let repo = base + "/repo", lane = base + "/target/repo-scout"
        try FileManager.default.createDirectory(atPath: repo + "/src", withIntermediateDirectories: true)
        try "*.log\nout/\n".write(toFile: repo + "/.gitignore", atomically: false, encoding: .utf8)
        try "one\n".write(toFile: repo + "/src/a.ts", atomically: false, encoding: .utf8)
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "add", ".")
        try git(repo, "commit", "-q", "-m", "first")
        try FileManager.default.createDirectory(atPath: base + "/target", withIntermediateDirectories: true)
        try git(repo, "worktree", "add", "-q", "-b", "scout", lane)
        for name in ["build.log", "out/bundle.js", "src/b.ts", "node_modules/pkg/i.js"] {
            try FileManager.default.createDirectory(atPath: ((lane + "/" + name) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "x\n".write(toFile: lane + "/" + name, atomically: false, encoding: .utf8)
        }
        let watcher = ProjectWatcher(root: repo) { _ in }
        watcher.also([lane])
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        story.when("the system says that five files of the lane changed: a log, a bundle in out, a module, src/a.ts and a new src/b.ts")
        let names = ["build.log", "out/bundle.js", "node_modules/pkg/i.js", "src/a.ts", "src/b.ts"]
        let batch = watcher.process(names.map { FileEvent(path: lane + "/" + $0, flags: modified) })
        story.expect(batch.changes.map { String($0.path.dropFirst(lane.count + 1)) }.sorted(), ["src/a.ts", "src/b.ts"], "only the two source files are changes: the lane's .gitignore and the names tools keep are honored, and the folder target above the lane leaves nothing out")
        story.when("the lane's .gitignore stops ignoring logs")
        try "out/\n".write(toFile: lane + "/.gitignore", atomically: false, encoding: .utf8)
        _ = watcher.process([FileEvent(path: lane + "/.gitignore", flags: modified)])
        try "y\n".write(toFile: lane + "/build.log", atomically: false, encoding: .utf8)
        let after = watcher.process([FileEvent(path: lane + "/build.log", flags: modified)])
        story.expect(after.changes.map { String($0.path.dropFirst(lane.count + 1)) }, ["build.log"], "the log is a change now: what git said before is forgotten when a .gitignore changes")
    }

    func testAnOpenFileOfALaneComesAsHunksLikeAFileOfTheProject() throws {
        let story = Story()
        let watcher = ProjectWatcher(root: base + "/shop") { _ in }
        let path = base + "/shop-scout/src/a.ts"
        try "one\ntwo\nthree\n".write(toFile: path, atomically: false, encoding: .utf8)
        story.given("scout's copy of src/a.ts open with three lines")
        watcher.track(path, text: "one\ntwo\nthree\n")
        story.when("scout changes line 2")
        try "one\nTWO\nthree\n".write(toFile: path, atomically: false, encoding: .utf8)
        let batch = watcher.process([FileEvent(path: path, flags: UInt32(kFSEventStreamEventFlagItemModified))])
        guard case let .text(new, diff)? = batch.changes.first?.kind else { return XCTFail("expected a change with its text, got \(batch.changes)") }
        story.expect(batch.changes.map(\.path), [path], "one change, at the lane's own path")
        story.expect(new, "one\nTWO\nthree\n", "with the new text")
        story.expect(diff.edits.count, 1, "as one hunk")
        story.expect(batch.folders, [], "and no folder of the project's tree is read again for it")
    }
}
