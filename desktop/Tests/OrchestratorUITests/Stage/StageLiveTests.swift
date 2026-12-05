import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Live edits through the whole app: a file is written on disk, the system says so,
/// and the real editor page shows it, with the agent's name, without anything touched.
@MainActor
final class StageLiveTests: XCTestCase {
    static let zero = Date()

    /// The runtime's word that a pane edited a file, as it comes with the journal.
    static func edited(_ seq: UInt64, _ pane: String, _ path: String, at: Date = Date()) -> JournalEntry {
        let json = #"{"seq":\#(seq),"at_ms":\#(UInt64(at.timeIntervalSince1970 * 1000)),"kind":"edited","pane_id":"\#(pane)","text":"\#(path)"}"#
        return try! JSONDecoder().decode(JournalEntry.self, from: Data(json.utf8))
    }

    private func rig(_ story: Story, _ files: [String: String] = [:]) throws -> (StageRig, URL) {
        let root = try StageFixture.make(files)
        let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), rows: CrewShotsTests.rows(), state: .working)
        rig.ready()
        // The system needs a moment before it listens to a new folder.
        rig.turn(0.6)
        return (rig, root)
    }

    private func text(_ rig: StageRig, _ path: String) -> String { rig.ask(.state(id: path)).string("text") ?? "<the page does not have the file>" }

    /// Writes a file as an agent's tool does, in place.
    private func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }

    func testAnAgentsWriteToTheOpenFileLandsInTheEditorWithItsNameAndNothingIsTouched() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let path = root.appendingPathComponent("src/cart.ts").path
        rig.open("src/cart.ts")
        let before = try String(contentsOfFile: path, encoding: .utf8)
        story.given("src/cart.ts open in the editor, exactly as it is on disk")
        story.expect(text(rig, path), before, "the editor shows the file's text")
        var seen: [Double] = []
        Workbench.onScreen = { _, _ in seen.append(Date().timeIntervalSince1970) }
        defer { Workbench.onScreen = nil }
        story.when("the agent in pane w1:p2 (desktop) rewrites total() with three lines, and nothing else is done")
        let after = before.replacingOccurrences(of: "  return subtotal(items);\n", with: "  const sub = subtotal(items);\n  const tax = Math.round(sub * 0.0825 * 100) / 100;\n  return sub + tax;\n")
        let wrote = Date().timeIntervalSince1970
        try write(path, after)
        story.wait(for: "the change to be on screen", seconds: 5) { !seen.isEmpty }
        let took = ((seen.first ?? wrote + 9) - wrote) * 1000
        story.note("from the write to the editor's answer that it is in: \(String(format: "%.0f", took)) ms")
        Budgets.record("disk change to editor, one write (ms)", took, budget: 100)
        story.expect(took < 100, "a change on disk is in the editor within 100 ms of the write", actual: "\(took) ms")
        story.expect(text(rig, path), after, "the editor's text is byte for byte what is on disk now")
        let state = rig.ask(.state(id: path))
        story.expect(state.bool("dirty") ?? true, false, "the file is not marked as changed by him: it is what is on disk")
        let washed = (state.values["decorations"] as? [[String: Any]] ?? []).filter { ($0["line"] as? String)?.contains("oc-wash") == true }
        story.expect(washed.map { "\($0["from"] ?? 0)-\($0["to"] ?? 0)" }, ["11-13"], "the wash lies on exactly the three new lines, 11 to 13")
        story.expect(state.values["flag"] is NSNull || state.values["flag"] == nil, "no name is shown yet, as the runtime has not said who wrote", actual: "\(state.values["flag"] ?? "nil")")
        story.when("the runtime's journal says that pane w1:p2 edited that file")
        rig.model.workbench?.heard([Self.edited(1, "w1:p2", path)])
        rig.turn(0.4)
        let flag = rig.ask(.state(id: path)).values["flag"] as? [String: Any]
        story.expect(flag?["name"] as? String ?? "", "desktop", "the flag carries the agent's name")
        story.expect(flag?["line"] as? Int ?? 0, 13, "and sits at the last line it wrote")
        story.expect(flag?["shown"] as? Bool ?? false, true, "and is in sight")
        story.expect(rig.bench.lastEdit["w1:p2"]?.path ?? "", path, "the agent's row knows the file it is in")
        try rig.keep("live-1-agent-wrote")
    }

    func testAChangeToAFileThatIsNotInFrontIsMarkedInTheTreeAndTheTabUntilHeLooks() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path, types = root.appendingPathComponent("src/types.ts").path
        let readme = root.appendingPathComponent("README.md").path
        rig.open("src/types.ts")
        rig.open("src/cart.ts")
        story.given("types.ts and cart.ts open, cart.ts in front, README.md not open, and nobody followed")
        rig.bench.toggleFollow()
        story.expect(rig.bench.follow, .off, "following is off")
        story.when("an agent writes types.ts and README.md")
        rig.bench.heard([Self.edited(1, "w1:p2", types), Self.edited(2, "w1:p2", readme)])
        try write(types, "export type Item = { name: string; price: number; qty: number; taxed: boolean };\n")
        try write(readme, "# checkout-web\n\nNow with tax.\n")
        story.wait(for: "both changes to be marked", seconds: 5) { rig.bench.unseen[types] == 1 && rig.bench.unseen[readme] == 1 }
        story.expect(rig.bench.active ?? "", cart, "the editor stays on cart.ts")
        story.expect(text(rig, types), "export type Item = { name: string; price: number; qty: number };\n", "the page is not given the change yet: nobody looks at that file, so its writes are not put in one by one")
        story.when("types.ts changes a second time")
        rig.bench.heard([Self.edited(3, "w1:p2", types)])
        try write(types, "export type Item = { name: string; price: number; qty: number; taxed: boolean };\n// more\n")
        story.wait(for: "the second change to be counted", seconds: 5) { rig.bench.unseen[types] == 2 }
        rig.turn(0.3)
        try rig.keep("live-2-marks-in-tree-and-tab")
        story.when("he looks at types.ts")
        rig.bench.select(types, focus: false)
        story.expect(rig.bench.unseen[types], nil, "its mark is gone")
        story.expect(text(rig, types), "export type Item = { name: string; price: number; qty: number; taxed: boolean };\n// more\n", "and the file comes to the front with its newest text, both changes in it")
        story.expect(rig.bench.unseen[readme], 1, "the mark of the file he has not looked at stays")
        rig.bench.open(readme, focus: false)
        story.expect(rig.bench.unseen[readme], nil, "until he opens it")
    }

    func testFollowModeGoesToWhereAnAgentWritesAndHisHandNeverSwitchesItOff() throws {
        let story = Story()
        let long = (1...200).map { "export const value\($0) = \($0);" }.joined(separator: "\n") + "\n"
        let (rig, root) = try rig(story, ["src/long.ts": long])
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path, longPath = root.appendingPathComponent("src/long.ts").path
        let checkout = root.appendingPathComponent("src/api/checkout.ts").path
        rig.open("src/long.ts")
        rig.open("src/cart.ts")
        story.given("long.ts and cart.ts open, cart.ts in front, following whoever writes (the way it starts)")
        story.expect(rig.bench.follow, .any, "following is on from the start")
        story.when("pane w1:p5 (docs) changes line 150 of long.ts")
        rig.model.workbench?.heard([Self.edited(1, "w1:p5", longPath)])
        try write(longPath, long.replacingOccurrences(of: "export const value150 = 150;", with: "export const value150 = 151; // docs was here"))
        story.wait(for: "the editor to go to long.ts", seconds: 5) { rig.bench.active == longPath }
        rig.turn(0.8)
        var state = rig.ask(.state())
        story.expect(state.string("active") ?? "", longPath, "the page shows long.ts")
        let first = state.int("firstLine") ?? 0, last = state.int("lastLine") ?? 0
        story.expect(first <= 150 && 150 <= last, "line 150 is in view", actual: "lines \(first) to \(last) are")
        story.expect((state.values["flag"] as? [String: Any])?["name"] as? String ?? "", "docs", "with the flag of docs on it")
        story.when("he scrolls in the editor himself")
        rig.script("document.getElementById('stage').dispatchEvent(new WheelEvent('wheel', {deltaY: 40, bubbles: true})); 0")
        story.wait(for: "the app to know of his hand", seconds: 3) { rig.bench.handAt > .distantPast }
        story.expect(rig.bench.followPaused, false, "following is not paused by his hand")
        story.expect(rig.bench.follow, .any, "and it is still on")
        story.when("the agent writes cart.ts a moment after his hand was in long.ts")
        rig.turn(Stage.Motion.stay + 0.1)
        rig.model.workbench?.heard([Self.edited(2, "w1:p5", cart)])
        let cartBefore = try String(contentsOfFile: cart, encoding: .utf8)
        try write(cart, cartBefore + "// more\n")
        story.wait(for: "cart.ts to be marked as changed", seconds: 5) { rig.bench.unseen[cart] == 1 }
        story.expect(rig.bench.active ?? "", longPath, "the editor stays with the file he is at work in")
        story.when("his hand has been off the editor for \(Stage.Motion.hands) s and the agent writes cart.ts again")
        rig.turn(Stage.Motion.hands)
        rig.model.workbench?.heard([Self.edited(5, "w1:p5", cart)])
        try write(cart, cartBefore + "// more\n// and more\n")
        story.wait(for: "the editor to go to cart.ts, though he asked for nothing", seconds: 5) { rig.bench.active == cart }
        story.when("the agent writes a file that is not open at all")
        rig.turn(Stage.Motion.stay + 0.1)
        rig.model.workbench?.heard([Self.edited(3, "w1:p5", checkout)])
        try write(checkout, try String(contentsOfFile: checkout, encoding: .utf8) + "// guarded\n")
        story.wait(for: "the editor to open checkout.ts by itself", seconds: 5) { rig.bench.active == checkout && rig.bench.tabs.first { $0.id == checkout }?.body == .text }
        rig.turn(0.5)
        state = rig.ask(.state())
        story.expect(state.string("active") ?? "", checkout, "the page shows the file the agent wrote")
        story.when("only pane w1:p2 is followed, and w1:p5 writes long.ts")
        rig.bench.followOnly("w1:p2")
        rig.model.workbench?.heard([Self.edited(4, "w1:p5", longPath)])
        try write(longPath, long + "// again\n")
        story.wait(for: "long.ts to be marked", seconds: 5) { rig.bench.unseen[longPath] != nil }
        story.expect(rig.bench.active ?? "", checkout, "the editor does not go to an agent it does not follow")
    }

    func testAnAgentsWriteNeverTouchesTextHeHasNotSaved() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let path = root.appendingPathComponent("src/types.ts").path
        rig.open("src/types.ts")
        story.given("types.ts open, and he types into it without saving")
        _ = rig.ask(.focus)
        _ = rig.ask(.type("// mine "))
        story.wait(for: "the file to be marked as not saved", seconds: 3) { rig.bench.dirty.contains(path) }
        let mine = text(rig, path)
        story.expect(mine.hasPrefix("// mine "), "his text is in the editor", actual: mine)
        story.when("an agent writes the same file on disk before his text is saved")
        // Autosave is a later part of the app. Here the page only says that it wants to save.
        let theirs = "export type Item = { name: string; price: number; qty: number; agent: true };\n"
        rig.model.workbench?.heard([Self.edited(1, "w1:p2", path)])
        try write(path, theirs)
        story.wait(for: "the agent's change to be held back for him", seconds: 5) { rig.bench.held(path) != nil }
        story.expect(text(rig, path), mine, "his text in the editor is untouched, to the byte")
        story.expect(rig.bench.held(path)?.text ?? "", theirs, "the agent's text is kept beside it, whole")
        story.expect(rig.bench.held(path)?.agent ?? "", "desktop", "with the name of who wrote it")
        story.expect(try String(contentsOfFile: path, encoding: .utf8), theirs, "and the disk has what the agent wrote")
    }

    func testAfterManyChangesTheEditorGetsANewPageWhereHeIsAndNeverUnderHisHands() throws {
        let story = Story()
        let long = (1...300).map { "export const value\($0) = \($0);" }
        let (rig, root) = try rig(story, ["src/long.ts": long.joined(separator: "\n") + "\n"])
        defer {
            rig.close()
            Stage.renewAfter = 2000
            Stage.renewRest = 60
        }
        Stage.renewAfter = 25
        Stage.renewRest = 0.4
        let path = root.appendingPathComponent("src/long.ts").path, cart = root.appendingPathComponent("src/cart.ts").path
        rig.open("src/cart.ts")
        rig.open("src/long.ts")
        rig.bench.toggleFollow()
        _ = rig.ask(.show(id: path, line: 150))
        rig.turn(0.6)
        let before = rig.ask(.state())
        // In a pool of its own: what the test itself reads is let go here, not when the test ends.
        var first: EditorBridge?
        weak var old: EditorBridge?
        autoreleasepool {
            first = rig.bench.bridge
            old = first
        }
        story.given("long.ts in front at line \(before.int("firstLine") ?? 0), cart.ts open behind it, and a page that is renewed after 25 changes once he has not touched it for 0.4 s (the app's own numbers are 2000 and 60 s)")
        story.when("an agent changes long.ts 30 times")
        var lines = long
        for round in 0..<30 {
            lines[200 + round % 20] = "export const value = \(round); // by an agent"
            try write(path, lines.joined(separator: "\n") + "\n")
            rig.turn(0.12)
        }
        story.wait(for: "the editor to have a new page", seconds: 15) { rig.bench.renewals == 1 }
        rig.turn(0.8)
        story.expect(rig.bench.bridge !== first, "the page is another one than before", actual: "it is the same page")
        let after = rig.ask(.state())
        story.expect(after.string("active") ?? "", path, "the same file is in front")
        story.expect(after.string("text") ?? "", try String(contentsOfFile: path, encoding: .utf8), "with exactly the text that is on disk")
        story.expect(after.int("firstLine") ?? -1, before.int("firstLine") ?? -2, "at the same first line, so he sees the same lines as before")
        story.expect((after.values["open"] as? [String] ?? []).sorted(), [cart, path].sorted(), "and the other open file is in the new page too")
        story.expect(rig.bench.bridge?.view.superview != nil, "the new page is in the window", actual: "it is not in any view")
        autoreleasepool {
            story.expect(first?.view.superview == nil, "and the old one is out of it", actual: "the old page is still in the window")
            first = nil
        }
        rig.turn(1.5)
        story.expect(old == nil, "and nothing holds the old page any more, so its memory is given back", actual: "the old page is still held")
        story.when("an agent writes again")
        lines[150] = "export const again = true; // after the renewal"
        try write(path, lines.joined(separator: "\n") + "\n")
        story.wait(for: "the change to be in the new page", seconds: 5) { (rig.ask(.state(id: path)).string("text") ?? "").contains("after the renewal") }
        let washed = (rig.ask(.state(id: path)).values["decorations"] as? [[String: Any]] ?? []).filter { ($0["line"] as? String)?.contains("oc-wash") == true }
        story.expect(washed.map { "\($0["from"] ?? 0)" }.contains("151"), "it lands live there, with its wash on line 151", actual: "\(washed)")
        story.when("he types in the file (so he touched the editor a moment ago, and the rest it waits for is 30 s now) and the agents write another file 30 more times")
        Stage.renewRest = 30
        _ = rig.ask(.focus)
        _ = rig.ask(.type("// mine "))
        story.wait(for: "his typing to be known", seconds: 3) { rig.bench.dirty.contains(path) || rig.bench.conflicts[path]?.dirty == true }
        rig.bench.select(cart, focus: false)
        var cartText = try String(contentsOfFile: cart, encoding: .utf8)
        for round in 0..<30 {
            cartText += "// more \(round)\n"
            try write(cart, cartText)
            rig.turn(0.12)
        }
        rig.turn(1.5)
        story.expect(rig.bench.renewals, 1, "the page is not renewed while he is at it: nothing happens under his hands")
        story.expect(text(rig, path).contains("// mine "), "and his words are still there", actual: text(rig, path).prefix(80).description)
    }
}
