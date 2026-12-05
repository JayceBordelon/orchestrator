import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// Which directory an agent's window shows.
final class AgentPlaceTests: XCTestCase {
    func testAWriteOpensTheCheckoutTheAgentStandsInAndNothingElseDoes() {
        let story = Story()
        story.given("a clone /code/shop, its worktree /code/shop-lane, and a home folder /Users/j")
        let checkouts: Set<String> = ["/code/shop/.git", "/code/shop-lane/.git"]
        let exists: (String) -> Bool = { checkouts.contains($0) }
        func place(_ cwd: String?, _ wrote: String) -> String? { AgentPlace.directory(cwd: cwd, wrote: wrote, home: "/Users/j", exists: exists) }
        story.expect(place("/code/shop-lane", "/code/shop-lane/src/cart.ts"), "/code/shop-lane", "an agent in its worktree that writes there gets a window on the worktree")
        story.expect(place("/code/shop-lane/src/api", "/code/shop-lane/README.md"), "/code/shop-lane", "standing in a folder inside it, the window is still on the whole checkout")
        story.expect(place("/code/shop-lane", "/Users/j/.local/state/notes.md"), nil, "notes it keeps elsewhere open no window")
        story.expect(place("/code/shop-lane", "/code/shop/src/cart.ts"), nil, "a write in another checkout opens none either")
        story.expect(place("/scratch/try", "/scratch/try/a.py"), "/scratch/try", "a folder that is no checkout is shown as it is")
        story.expect(place("/Users/j", "/code/shop/src/cart.ts"), "/code/shop", "an agent that stands in the home folder gets the checkout of what it wrote")
        story.expect(place("/Users/j", "/Users/j/notes.md"), nil, "and never a window on the whole home folder")
        story.expect(place(nil, "/code/shop/src/cart.ts"), "/code/shop", "an agent whose folder is not known gets the checkout of what it wrote")
        story.expect(place("/", "/etc/hosts"), nil, "nothing shows a whole disk")
    }

    func testWhatAnAgentAsksForByNameIsTakenAsItIs() {
        let story = Story()
        story.expect(AgentPlace.asked("/code/shop/web", cwd: "/code/shop"), "/code/shop/web", "a whole path is taken as it is, also a folder inside a checkout")
        story.expect(AgentPlace.asked("web/../api", cwd: "/code/shop"), "/code/shop/api", "a relative one is taken from where the agent stands")
        story.expect(AgentPlace.asked(nil, cwd: "/code/shop/"), "/code/shop", "without a name it is where the agent stands")
        story.expect(AgentPlace.asked("", cwd: nil), nil, "an agent that stands nowhere and names nothing gets none")
    }

    func testTheBranchIsReadFromACloneAndFromAWorktree() throws {
        let story = Story()
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("place-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        let clone = base.appendingPathComponent("shop"), lane = base.appendingPathComponent("shop-lane")
        let inside = clone.appendingPathComponent(".git/worktrees/lane")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lane, withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: clone.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/feature/tax\n".write(to: inside.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "gitdir: \(inside.path)\n".write(to: lane.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        story.expect(AgentPlace.branch(of: clone.path), "main", "a clone says its branch")
        story.expect(AgentPlace.branch(of: lane.path), "feature/tax", "a worktree says its own, with a slash in its name")
        try "3f2a9c0000000000000000000000000000000000\n".write(to: clone.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        story.expect(AgentPlace.branch(of: clone.path), nil, "a detached head has none")
        story.expect(AgentPlace.branch(of: base.path), nil, "a folder that is no checkout has none")
        story.expect(AgentPlace.checkout(of: lane.appendingPathComponent("src/api").path), lane.path, "the checkout of a folder is found upward")
    }
}
