import CoreServices
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// What changed in a project on disk: what is ignored, what is skipped and why, how a
/// file that goes, comes or is replaced is seen, and that a burst is one batch.
final class FileWatcherTests: XCTestCase {
    private let modified = UInt32(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
    private let created = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
    private let removed = UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemIsFile)
    private let renamed = UInt32(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsFile)
    private let modeOnly = UInt32(kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemIsFile)

    private func project(git: Bool = false) throws -> URL {
        let made = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("watch-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: PathKey.canonical(made.path))
        if git { try run(root, "init", "-q") }
        return root
    }

    private func run(_ root: URL, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }

    private func write(_ root: URL, _ name: String, _ text: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func kinds(_ batch: DiskBatch, _ root: URL) -> [String] {
        batch.changes.map { change in
            let name = PathKey.relative(change.path, to: root.path) ?? change.path
            switch change.kind {
            case let .text(_, diff): return "\(name): \(diff.edits.map { "\($0.start)-\($0.remove)+\($0.lines.count)" }.joined(separator: " "))"
            case .gone: return "\(name): gone"
            case .touched: return "\(name): touched"
            case .refused: return "\(name): refused"
            }
        }
    }

    func testAnOpenFileThatChangesComesAsHunksFromTheTextThatWasKnown() throws {
        let story = Story()
        let root = try project()
        try write(root, "src/a.ts", "one\ntwo\nthree\n")
        let path = root.appendingPathComponent("src/a.ts").path
        let watcher = ProjectWatcher(root: root.path) { _ in }
        story.given("src/a.ts open with three lines")
        watcher.track(path, text: "one\ntwo\nthree\n")
        story.when("line 2 is changed on disk and the system says the file was modified")
        try write(root, "src/a.ts", "one\nTWO\nthree\n")
        let batch = watcher.process([FileEvent(path: path, flags: modified)])
        story.expect(kinds(batch, root), ["src/a.ts: 1-1+1"], "the change is one hunk that replaces line 2")
        story.expect(watcher.knownText(path) ?? "", "one\nTWO\nthree\n", "and the new text is what is known now")
        story.when("the system says it again and nothing is different on disk")
        story.expect(kinds(watcher.process([FileEvent(path: path, flags: modified)]), root), [], "it is no change")
        story.when("the app writes the file itself and says so before")
        watcher.expect(path, text: "one\nTWO\nthree\nfour\n")
        try write(root, "src/a.ts", "one\nTWO\nthree\nfour\n")
        story.expect(kinds(watcher.process([FileEvent(path: path, flags: modified)]), root), [], "its own write is no change that comes back to it")
    }

    func testWhatToolsKeepForThemselvesAndWhatGitIgnoresIsNotWatched() throws {
        let story = Story()
        let root = try project(git: true)
        for name in [".git/notes-of-a-test", "node_modules/pkg/index.js", "target/debug/out.o", ".build/x.swiftmodule", "dist/bundle.js", "sub/node_modules/a.js", "deep/.DS_Store"] {
            try write(root, name, "x\n")
        }
        try write(root, ".gitignore", "*.log\nsecret/\n")
        try write(root, "nested/.gitignore", "generated.ts\n")
        for name in ["debug.log", "secret/key.txt", "nested/generated.ts", "nested/kept.ts", "src/kept.ts", "nested/deeper/generated.ts"] { try write(root, name, "x\n") }
        let watcher = ProjectWatcher(root: root.path) { _ in }
        story.given("a repository with .git, node_modules, target, .build and dist, a .gitignore with *.log and secret/, and a nested .gitignore with generated.ts")
        let names = [".git/notes-of-a-test", "node_modules/pkg/index.js", "target/debug/out.o", ".build/x.swiftmodule", "dist/bundle.js", "sub/node_modules/a.js", "deep/.DS_Store",
            "debug.log", "secret/key.txt", "nested/generated.ts", "nested/deeper/generated.ts", "nested/kept.ts", "src/kept.ts"]
        story.when("the system says that each of \(names.count) files was modified")
        let batch = watcher.process(names.map { FileEvent(path: root.appendingPathComponent($0).path, flags: modified) })
        story.expect(kinds(batch, root).sorted(), ["nested/kept.ts: touched", "src/kept.ts: touched"], "only the two files that nothing ignores are changes")
        story.expect(IgnoreRules.byName("a/b/node_modules/c.js"), true, "node_modules is left out wherever it is")
        story.expect(IgnoreRules.byName("src/targets/a.rs"), false, "a folder whose name only starts like one of them is not")
    }

    func testGitIsAskedInBatchesAndEachAnswerIsKept() throws {
        let story = Story()
        let root = try project(git: true)
        try write(root, ".gitignore", "*.tmp\n")
        let paths = try (0..<450).map { index -> String in
            let name = "files/f\(index).\(index % 3 == 0 ? "tmp" : "ts")"
            try write(root, name, "x\n")
            return root.appendingPathComponent(name).path
        }
        let rules = IgnoreRules(root: root.path)
        story.given("450 files of which every third is ignored by *.tmp")
        story.when("they are all asked about at once")
        let ignored = rules.ignored(paths)
        story.expect(ignored.count, 150, "the 150 .tmp files are ignored")
        story.expect(rules.asks, 3, "git was started 3 times for 450 paths, 200 at a time, not once for each")
        story.when("they are asked about again")
        story.expect(rules.ignored(paths).count, 150, "the answer is the same")
        story.expect(rules.asks, 3, "and git was not started again: every answer was kept")
    }

    func testBinaryFilesAndFilesOverTwoMegabytesAreSkippedWithTheReasonLogged() throws {
        let story = Story()
        let root = try project()
        try Data([0x89, 0x50, 0x00, 0x01]).write(to: root.appendingPathComponent("logo.png"))
        try Data(count: FileText.most + 1).write(to: root.appendingPathComponent("huge.txt"))
        try write(root, "fine.txt", "x\n")
        let watcher = ProjectWatcher(root: root.path) { _ in }
        story.when("a binary file, a file over 2 MB and a text file change")
        let batch = watcher.process(["logo.png", "huge.txt", "fine.txt"].map { FileEvent(path: root.appendingPathComponent($0).path, flags: modified) })
        story.expect(kinds(batch, root), ["fine.txt: touched"], "only the text file is a change")
        story.expect(batch.skipped.sorted(), ["huge.txt: This file has 2.1 MB, more than the editor opens.", "logo.png: This file is not text, so it is not shown."],
            "the other two are skipped, each with its reason for the log")
        story.when("an open text file becomes binary on disk")
        let path = root.appendingPathComponent("fine.txt").path
        watcher.track(path, text: "x\n")
        try Data([0x00, 0x01]).write(to: URL(fileURLWithPath: path))
        let after = watcher.process([FileEvent(path: path, flags: modified)])
        story.expect(kinds(after, root), ["fine.txt: refused"], "it is said, so the tab can say why it shows no more")
        story.expect(watcher.knownText(path) ?? "", "x\n", "and the text that was known is kept")
    }

    func testAFileThatIsDeletedRenamedCreatedOrOnlyChangedInModeIsSeenForWhatItIs() throws {
        let story = Story()
        let root = try project()
        try write(root, "a.ts", "a\n")
        try write(root, "b.ts", "b\n")
        let a = root.appendingPathComponent("a.ts").path, b = root.appendingPathComponent("b.ts").path, c = root.appendingPathComponent("c.ts").path
        let watcher = ProjectWatcher(root: root.path) { _ in }
        watcher.track(a, text: "a\n")
        watcher.track(b, text: "b\n")
        story.given("a.ts and b.ts open")
        story.when("only the mode of a.ts changes (chmod)")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: a)
        let mode = watcher.process([FileEvent(path: a, flags: modeOnly)])
        story.expect(kinds(mode, root), [], "it is no change of what the file holds")
        story.expect(mode.folders, [], "and the tree has nothing to show")
        story.when("a.ts is deleted")
        try FileManager.default.removeItem(atPath: a)
        let gone = watcher.process([FileEvent(path: a, flags: removed)])
        story.expect(kinds(gone, root), ["a.ts: gone"], "it is gone")
        story.expect(gone.folders, [root.path], "and its folder is to be read again for the tree")
        story.expect(watcher.knownText(a) ?? "", "a\n", "the text he had open is still known, so nothing of it is lost")
        story.when("b.ts is renamed to c.ts")
        try FileManager.default.moveItem(atPath: b, toPath: c)
        let moved = watcher.process([FileEvent(path: b, flags: renamed), FileEvent(path: c, flags: renamed)])
        story.expect(kinds(moved, root).sorted(), ["b.ts: gone", "c.ts: touched"], "the old name is gone and the new name is a file that changed")
        story.expect(moved.folders, [root.path], "the folder is read again once")
        story.when("a new file is created")
        try write(root, "new/d.ts", "d\n")
        let made = watcher.process([
            FileEvent(path: root.appendingPathComponent("new").path, flags: UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsDir)),
            FileEvent(path: root.appendingPathComponent("new/d.ts").path, flags: created),
        ])
        story.expect(kinds(made, root), ["new/d.ts: touched"], "the file is a change, the folder itself is not")
        story.expect(made.folders, [root.path, root.appendingPathComponent("new").path], "the folders that got a new entry are read again")
    }

    func testAFileReplacedThroughATemporaryFileAndARenameIsOneChangeOfThatFile() throws {
        let story = Story()
        let root = try project()
        try write(root, "a.ts", "one\ntwo\n")
        let a = root.appendingPathComponent("a.ts").path, temp = root.appendingPathComponent("a.ts.tmp.4711").path
        let watcher = ProjectWatcher(root: root.path) { _ in }
        watcher.track(a, text: "one\ntwo\n")
        story.given("a.ts open, and an editor or agent that writes a temporary file and renames it over a.ts")
        try Data("one\ntwo\nthree\n".utf8).write(to: URL(fileURLWithPath: temp))
        try FileManager.default.removeItem(atPath: a)
        try FileManager.default.moveItem(atPath: temp, toPath: a)
        story.when("the system names the temporary file as created and renamed, and a.ts as renamed")
        let batch = watcher.process([FileEvent(path: temp, flags: created), FileEvent(path: temp, flags: renamed), FileEvent(path: a, flags: renamed)])
        story.expect(kinds(batch, root), ["a.ts: 2-0+1", "a.ts.tmp.4711: gone"], "a.ts changed by one added line, first in the batch as it is open, and the temporary file is gone")
        story.when("Swift's own atomic write does the same")
        try "one\ntwo\nthree\nfour\n".write(toFile: a, atomically: true, encoding: .utf8)
        story.expect(kinds(watcher.process([FileEvent(path: a, flags: renamed)]), root), ["a.ts: 3-0+1"], "it is one more added line")
    }

    func testABurstOfTwoHundredFilesIsOneBatchWithEachFileOnceAndTheOpenOnesFirst() throws {
        let story = Story()
        let root = try project()
        var events: [FileEvent] = []
        for index in 0..<200 {
            let name = "src/group\(index % 10)/file\(index).ts"
            try write(root, name, "line \(index)\n")
            let path = root.appendingPathComponent(name).path
            // The system often names a file more than once in a burst.
            events.append(FileEvent(path: path, flags: created))
            events.append(FileEvent(path: path, flags: modified))
        }
        let open = [17, 120].map { root.appendingPathComponent("src/group\($0 % 10)/file\($0).ts").path }
        let watcher = ProjectWatcher(root: root.path) { _ in }
        for path in open { watcher.track(path, text: "old\n") }
        story.given("200 files written at once, as a git checkout does, each named twice by the system, two of them open")
        let began = Date()
        let batch = watcher.process(events)
        let ms = Date().timeIntervalSince(began) * 1000
        story.note("the batch was made in \(String(format: "%.1f", ms)) ms")
        story.expect(batch.changes.count, 200, "each of the 200 files is in the batch once")
        story.expect(Array(batch.changes.prefix(2).map(\.path)).sorted(), open.sorted(), "the two open files come first, so they are on screen first")
        story.expect(batch.folders.count, 10, "the 10 folders that got new entries are named once each, for one update of the tree")
        story.expect(ms < 250, "200 files are looked at in under 250 ms, off the main thread", actual: "\(ms) ms")
    }

    func testAWriteIsHeardFromTheSystemWithinOneHundredMilliseconds() throws {
        let story = Story()
        let root = try project()
        try write(root, "a.ts", "one\n")
        let path = root.appendingPathComponent("a.ts").path
        let lock = NSLock()
        var batches: [(Date, DiskBatch)] = []
        let watcher = ProjectWatcher(root: root.path) { batch in lock.withLock { batches.append((Date(), batch)) } }
        watcher.track(path, text: "one\n")
        watcher.start()
        defer { watcher.stop() }
        // The system needs a moment before it listens.
        Thread.sleep(forTimeInterval: 0.5)
        story.given("the project watched by the system, a.ts open")
        var times: [Double] = []
        for round in 0..<10 {
            lock.withLock { batches.removeAll() }
            let wrote = Date()
            try Data("one\nround \(round)\n".utf8).write(to: URL(fileURLWithPath: path))
            let end = Date().addingTimeInterval(3)
            while Date() < end, lock.withLock({ batches.isEmpty }) { Thread.sleep(forTimeInterval: 0.002) }
            guard let first = lock.withLock({ batches.first }) else {
                story.expect(false, "round \(round): the write is heard within 3 s", actual: "nothing was heard")
                continue
            }
            times.append(first.0.timeIntervalSince(wrote) * 1000)
            if round == 0 { story.expect(kinds(first.1, root), ["a.ts: 1-0+1"], "what is heard is the added line") }
            Thread.sleep(forTimeInterval: 0.15)
        }
        let sorted = times.sorted()
        story.note("from the write to the hunks, 10 writes: \(sorted.map { String(format: "%.0f", $0) }.joined(separator: ", ")) ms")
        Budgets.record("disk change to hunks, worst of 10 (ms)", sorted.last ?? 999, budget: 100)
        story.expect((sorted.last ?? 999) < 100, "a write is heard, read and diffed within 100 ms, the worst of 10", actual: "\(sorted)")
    }
}
