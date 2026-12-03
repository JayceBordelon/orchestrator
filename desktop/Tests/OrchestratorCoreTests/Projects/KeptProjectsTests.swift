import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// Which folders are open and which were, kept over a restart of the app.
final class KeptProjectsTests: XCTestCase {
    func testOpeningKeepsTheOrderOfTheOpenOnesAndPutsTheNewestRecentFirst() {
        let story = Story()
        var kept = KeptProjects()
        story.when("alpha, beta and then alpha again are opened")
        kept.opened("/p/alpha")
        kept.opened("/p/beta")
        kept.opened("/p/alpha")
        story.expect(kept.open, ["/p/alpha", "/p/beta"], "open: each folder once, in the order it was first opened")
        story.expect(kept.recent, ["/p/alpha", "/p/beta"], "recent: the one opened last is first, and none twice")
        story.when("the window of alpha is closed")
        kept.closed("/p/alpha")
        story.expect(kept.open, ["/p/beta"], "open: alpha is not open any more")
        story.expect(kept.recent, ["/p/alpha", "/p/beta"], "recent: a closed folder stays recent")
    }

    func testAFolderThatHasAWindowIsBroughtForwardHoweverItIsWritten() throws {
        let story = Story()
        story.given("a folder under /tmp, which has two spellings on macOS, and a link to it")
        let base = "/tmp/kept-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base + "/alpha/src", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: base + "/beta", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: base + "/link", withDestinationPath: base + "/alpha")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let alpha = PathKey.canonical(base + "/alpha"), beta = PathKey.canonical(base + "/beta")
        var kept = KeptProjects()
        story.when("alpha is asked for the first time")
        story.expect(kept.ask(base + "/alpha"), .open(alpha), "a new window on alpha, under its canonical path")
        for (written, what) in [(alpha, "as the kernel names it"), (base + "/alpha/src/..", "with .."), (base + "/link", "through a link"), (base + "/alpha/", "with a slash at its end")] {
            story.expect(kept.ask(written), .focus(alpha), "alpha asked for again, written \(what): its window comes forward")
        }
        story.expect(kept.ask(base + "/beta"), .open(beta), "beta is another folder and gets a window of its own")
        story.expect(kept.open, [alpha, beta], "two windows, one per folder")
        story.when("alpha's window is closed and alpha is asked for again")
        kept.closed(alpha)
        story.expect(kept.ask(base + "/alpha"), .open(alpha), "it is opened anew")
        story.expect(kept.open, [beta, alpha], "and is the last of the open ones now")
    }

    func testOnlyTheTwelveMostRecentAreKept() {
        let story = Story()
        var kept = KeptProjects()
        story.when("fifteen folders are opened and closed one after the other")
        for number in 1...15 {
            kept.opened("/p/\(number)")
            kept.closed("/p/\(number)")
        }
        story.expect(kept.recent, (4...15).reversed().map { "/p/\($0)" }, "recent: the twelve newest, newest first")
        story.expect(kept.open, [], "none is open")
    }

    func testClearingTheRecentOnesKeepsWhatIsOpen() {
        let story = Story()
        var kept = KeptProjects(open: ["/p/a", "/p/b"], recent: ["/p/old", "/p/b", "/p/a"])
        kept.clearRecent()
        story.expect(kept, KeptProjects(open: ["/p/a", "/p/b"], recent: ["/p/b", "/p/a"]), "after Clear Menu only the open folders are recent")
    }

    func testAtLaunchAFolderThatIsGoneOpensNothingAndIsNamed() {
        let story = Story()
        let kept = KeptProjects(open: ["/p/here", "/p/gone", "/p/also-here"], recent: [])
        let restore = kept.toRestore { $0 != "/p/gone" }
        story.expect(restore.open, ["/p/here", "/p/also-here"], "the folders that are still there are opened, in their order")
        story.expect(restore.gone, ["/p/gone"], "the folder that is gone is named and opens no window")
    }

    func testTheFileIsWrittenWholeForThePersonAloneAndReadBackTheSame() throws {
        let story = Story()
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kept-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = KeptProjectsFile(url: folder.appendingPathComponent("state/projects.json"))
        story.given("no file, in a folder that is not there yet")
        story.expect(file.load(), KeptProjects(), "nothing kept is nothing open")
        let kept = KeptProjects(open: ["/p/alpha", "/p/b é 木"], recent: ["/p/b é 木", "/p/alpha", "/p/old"])
        story.when("it is saved")
        story.expect(file.save(kept), true, "the save says it was written")
        story.expect(file.load(), kept, "what is read back is what was saved")
        let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int
        story.expect(mode, 0o600, "only the person can read the file")
        let left = try FileManager.default.contentsOfDirectory(atPath: file.url.deletingLastPathComponent().path)
        story.expect(left, ["projects.json"], "no temporary file is left beside it")
    }

    func testAFileThatIsBrokenOrOfANewerAppIsReadAsFarAsItGoes() throws {
        let story = Story()
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kept-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = KeptProjectsFile(url: folder.appendingPathComponent("projects.json"))
        for (text, expected, what) in [
            ("{ half", KeptProjects(), "a file that is no JSON is nothing open"),
            (#"{"open":["/p/a"],"later":{"x":1}}"#, KeptProjects(open: ["/p/a"], recent: []), "an unknown field is ignored and a missing list is empty"),
            (#"{"recent":["/p/r"]}"#, KeptProjects(open: [], recent: ["/p/r"]), "only the recent list"),
        ] {
            try Data(text.utf8).write(to: file.url)
            story.expect(file.load(), expected, what)
        }
    }
}
