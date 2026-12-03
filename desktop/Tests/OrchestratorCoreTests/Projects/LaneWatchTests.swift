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
