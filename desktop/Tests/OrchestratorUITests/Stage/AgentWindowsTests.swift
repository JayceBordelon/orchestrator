import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// One window per agent on the directory it works in: opened by its work, only its
/// edits, closed with it, and back from its row.
@MainActor
final class AgentWindowsTests: XCTestCase {
    private var made: [URL] = []

    override func tearDown() async throws {
        for url in made { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        made = []
    }

    /// A checkout on disk with the fixture's files.
    private func checkout() throws -> String {
        let root = try StageFixture.make([".git/HEAD": "ref: refs/heads/tax\n"])
        made.append(root)
        return root.path
    }

    private func row(_ pane: String, _ name: String, _ cwd: String, _ state: RowState = .working) -> AgentRow {
        AgentRow(id: pane, number: 1, name: name, kind: "claude", task: "t", state: state, since: Date(), cwd: cwd)
    }

    private final class World {
        var rows: [AgentRow] = []
        var windows = 0
        var keys: [EditorKey] = []
        let defaults = UserDefaults(suiteName: "agents-\(UUID().uuidString)")!
    }

    private func windows(_ world: World) -> AgentWindows {
        AgentWindows(parts: AgentWindowParts(
            makeBridge: { nil },
            makeWindow: { _, _ in world.windows += 1; return nil },
            rows: { world.rows },
            onKey: { _, key, _ in world.keys.append(key) },
            defaults: world.defaults))
    }

    private func edited(_ seq: UInt64, _ pane: String, _ path: String, at: Date = Date()) -> JournalEntry { StageLiveTests.edited(seq, pane, path, at: at) }

    private func ide(_ seq: UInt64, _ pane: String, _ dir: String?) -> JournalEntry {
        let text = dir.map { #","text":"\#($0)""# } ?? ""
        let json = #"{"seq":\#(seq),"at_ms":\#(UInt64(Date().timeIntervalSince1970 * 1000)),"kind":"ide","pane_id":"\#(pane)"\#(text)}"#
        return try! JSONDecoder().decode(JournalEntry.self, from: Data(json.utf8))
    }

    func testAnAgentsFirstWriteOpensItsWindowOnItsCheckoutAndOnlyItsEditsAreItsOwn() throws {
        let story = Story()
        let shop = try checkout(), lane = try checkout()
        let world = World(), agents = windows(world)
        story.given("scout at work in the checkout \(Project.shown(lane)), fixer in \(Project.shown(shop))")
        world.rows = [row("w1:p2", "scout", lane + "/src"), row("w1:p3", "fixer", shop)]
        story.when("scout writes a note outside its checkout")
        agents.heard([edited(1, "w1:p2", NSTemporaryDirectory() + "notes.md")])
        story.expect(agents.sites.count, 0, "no window opens for a file outside the directory it works in")
        story.when("scout writes src/cart.ts in its checkout")
        agents.heard([edited(2, "w1:p2", lane + "/src/cart.ts")])
        let site = try XCTUnwrap(agents.site(pane: "w1:p2"))
        story.expect(agents.sites.count, 1, "one window is open")
        story.expect(site.directory, lane, "it is on the whole checkout, not the folder scout stands in")
        story.expect(site.title, "scout · tax", "it is called by the agent and its branch")
        story.expect(site.bench.tabs.map(\.id), [lane + "/src/cart.ts"], "the file it wrote is open in it")
        story.expect(site.context.changes.map { $0.relative(to: site.context.directory) }, ["src/cart.ts"], "its panes are told of the change")
        story.expect(site.context.front, .progress, "Progress is in front while no pane claims a change")
        story.when("fixer writes in its own checkout, and then into scout's")
        agents.heard([edited(3, "w1:p3", shop + "/README.md"), edited(4, "w1:p3", lane + "/README.md")])
        story.expect(agents.sites.map(\.pane), ["w1:p2", "w1:p3"], "fixer has a window of its own")
        story.expect(agents.site(pane: "w1:p3")?.directory, shop, "on its own checkout")
        story.expect(site.context.changes.count, 1, "and what fixer wrote is not told to scout's panes")
        story.expect(site.bench.isWorking("w1:p3"), false, "in scout's window only scout counts as at work")
        story.expect(site.bench.workers(), ["w1:p2"], "so a change nobody reported there is presumed scout's alone")
        story.expect(world.windows, 2, "two windows were made")
    }

    func testAWindowClosesWithItsAgentStaysClosedWhenHeClosesItAndComesBackFromTheRow() throws {
        let story = Story()
        let lane = try checkout()
        let world = World(), agents = windows(world)
        world.rows = [row("w1:p2", "scout", lane)]
        agents.heard([edited(1, "w1:p2", lane + "/src/cart.ts")])
        story.given("scout's window open")
        story.when("the agent is renamed and stops working")
        world.rows = [row("w1:p2", "scout-tax", lane, .idle)]
        agents.follow(world.rows)
        story.expect(agents.site(pane: "w1:p2")?.context.agent, "scout-tax", "the window carries the new name")
        story.expect(agents.site(pane: "w1:p2")?.context.working, false, "and says that it rests")
        story.when("he closes the window, and scout writes again")
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        agents.site(pane: "w1:p2")?.adopt(window)
        agents.closed(window: window)
        agents.heard([edited(2, "w1:p2", lane + "/src/types.ts")])
        story.expect(agents.sites.count, 0, "a window he closed does not come back by itself")
        story.expect(agents.canShow(world.rows[0]), true, "the agent's row still offers it")
        story.expect(windows(world).shut, ["w1:p2"], "also after the app was started again")
        story.when("he asks for it from the agent's row")
        story.expect(agents.show("w1:p2"), true, "it opens again")
        story.expect(agents.site(pane: "w1:p2")?.directory, lane, "on the directory the agent worked in")
        agents.heard([edited(3, "w1:p2", lane + "/src/format.ts")])
        story.expect(agents.sites.count, 1, "and its writes go to it as before")
        story.when("the agent's pane is gone")
        world.rows = []
        agents.follow([row("w1:p9", "other", lane)])
        story.expect(agents.sites.count, 0, "its window closes with it")
        story.expect(agents.shut, [], "and nothing is remembered of an agent that is gone")
    }

    func testAnAgentAsksForItsWindowByNameMovesItAndClosesIt() throws {
        let story = Story()
        let shop = try checkout()
        let world = World(), agents = windows(world)
        world.rows = [row("w1:p2", "scout", shop, .idle)]
        story.when("scout runs orchestrator ide open --dir src")
        agents.heard([ide(1, "w1:p2", "src")])
        story.expect(agents.site(pane: "w1:p2")?.directory, shop + "/src", "its window is on exactly the folder it named, from where it stands")
        story.when("the same entry is told again, as after the journal was read anew")
        agents.heard([ide(1, "w1:p2", "src")])
        story.expect(world.windows, 1, "no second window is made")
        story.when("it asks for the whole checkout")
        agents.heard([ide(2, "w1:p2", shop)])
        story.expect(agents.sites.map(\.directory), [shop], "its one window moved there")
        story.when("it asks for a folder that is not there")
        agents.heard([ide(3, "w1:p2", shop + "/gone")])
        story.expect(agents.sites.map(\.directory), [shop], "nothing changes")
        story.when("it runs orchestrator ide close")
        agents.heard([ide(4, "w1:p2", nil)])
        story.expect(agents.sites.count, 0, "the window closes")
        story.expect(agents.shut, [], "and is not taken as closed by him: its next write opens it again")
        world.rows = [row("w1:p2", "scout", shop, .working)]
        agents.heard([edited(5, "w1:p2", shop + "/src/cart.ts")])
        story.expect(agents.sites.count, 1, "as it does")
    }

    func testWhatRanForAWindowIsToldToEndHoweverTheWindowGoes() throws {
        let story = Story()
        let shop = try checkout(), lane = try checkout()
        let world = World(), agents = windows(world)
        var ended: [String] = []
        agents.onEnd = { ended.append($0) }
        world.rows = [row("w1:p2", "scout", lane), row("w1:p3", "fixer", shop), row("w1:p4", "docs", shop + "/src")]
        agents.heard([edited(1, "w1:p2", lane + "/src/cart.ts"), edited(2, "w1:p3", shop + "/README.md"), ide(3, "w1:p4", shop + "/src")])
        story.given("three agents with a window each")
        story.expect(agents.sites.count, 3, "three windows are open")
        story.when("scout's pane is gone")
        world.rows.removeFirst()
        agents.follow(world.rows)
        story.expect(ended, ["w1:p2"], "what ran for its window (its dev server, its tests) is told to end")
        story.when("fixer asks to close its window")
        agents.heard([ide(4, "w1:p3", nil)])
        story.expect(ended, ["w1:p2", "w1:p3"], "the same for a window its agent closes")
        story.when("the app ends")
        agents.stopAll()
        story.expect(ended, ["w1:p2", "w1:p3", "w1:p4"], "and for every window that is still open then")
    }

    func testAnOldReportOpensAWindowOnlyForAnAgentStillAtWork() throws {
        let story = Story()
        let shop = try checkout(), lane = try checkout()
        let world = World(), agents = windows(world)
        world.rows = [row("w1:p2", "scout", lane, .working), row("w1:p3", "fixer", shop, .done)]
        story.when("the app starts and reads reports of an hour ago")
        let old = Date().addingTimeInterval(-3600)
        agents.heard([edited(1, "w1:p2", lane + "/src/cart.ts", at: old), edited(2, "w1:p3", shop + "/src/cart.ts", at: old)])
        story.expect(agents.sites.map(\.pane), ["w1:p2"], "the agent that still works gets its window back, the one that is done does not")
        story.expect(agents.site(pane: "w1:p2")?.bench.tabs.count, 0, "and no file is opened for a write of long ago")
    }

    func testAgentWindowsStandBesideTheConversationAndStepDownOneByOne() {
        let story = Story()
        let screen = NSRect(x: 0, y: 0, width: 2560, height: 1400)
        story.given("a screen 2560 wide, the conversation 900 wide at its left")
        let chat = NSRect(x: 40, y: 200, width: 900, height: 1000)
        let first = AgentWindows.frame(chat: chat, screen: screen, index: 0)
        story.expect(first.minX >= chat.maxX, true, "the first window stands to the right of the conversation and does not cover it")
        story.expect(first.maxY, screen.maxY, "at the top of the screen")
        let second = AgentWindows.frame(chat: chat, screen: screen, index: 1)
        story.expect(second.maxY, first.maxY - Stage.cascade, "the second stands a step lower, so both titles are in reach")
        story.expect(second.minX >= chat.maxX, true, "and still beside the conversation")
        story.when("the conversation is at the right")
        let right = NSRect(x: 1600, y: 200, width: 900, height: 1000)
        let left = AgentWindows.frame(chat: right, screen: screen, index: 0)
        story.expect(left.maxX <= right.minX, true, "the window stands to its left")
        story.when("the screen is small and the conversation fills most of it")
        let small = NSRect(x: 0, y: 0, width: 1440, height: 900), wide = NSRect(x: 100, y: 50, width: 1200, height: 800)
        for index in 0..<8 {
            let frame = AgentWindows.frame(chat: wide, screen: small, index: index)
            XCTAssertTrue(small.contains(frame), "window \(index) stays on the screen: \(frame)")
        }
        story.expect(AgentWindows.frame(chat: nil, screen: small, index: 0).maxX, small.maxX, "without a conversation window it stands at the right")
    }
}
