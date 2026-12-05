import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Him editing: his text is saved, an agent's change to the same file waits for his
/// choice, and nothing of either is lost. The real page, real files.
@MainActor
final class StageEditTests: XCTestCase {
    private func rig(_ story: Story) throws -> (StageRig, URL, String) {
        let root = try StageFixture.make()
        let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), rows: CrewShotsTests.rows(), state: .working)
        rig.ready()
        rig.turn(0.6)
        rig.open("src/types.ts")
        _ = rig.ask(.focus)
        return (rig, root, root.appendingPathComponent("src/types.ts").path)
    }

    private func disk(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "<the file is not there>" }
    private func editor(_ rig: StageRig, _ path: String) -> String { rig.ask(.state(id: path)).string("text") ?? "<the page does not have the file>" }
    private func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }

    /// He types, and it is waited until the app knows that the file is not saved.
    private func type(_ rig: StageRig, _ path: String, _ text: String) {
        _ = rig.ask(.type(text))
        rig.story.wait(for: "the app to know of his typing", seconds: 3) { rig.bench.conflicts[path]?.dirty == true }
    }

    static let original = "export type Item = { name: string; price: number; qty: number };\n"

    func testCommandSWritesHisTextAndAPauseOfOneSecondDoesTheSame() throws {
        let story = Story()
        let (rig, _, path) = try rig(story)
        defer { rig.close() }
        story.given("types.ts open, and he types at its start")
        type(rig, path, "// mine\n")
        story.expect(disk(path), Self.original, "the disk still has the old text right after the key")
        story.expect(rig.bench.dirty.contains(path), true, "the tab shows that the file is not saved")
        story.when("he presses Command S")
        rig.bench.bridge?.tell(.save(id: nil))
        story.wait(for: "his text to be on disk", seconds: 3) { self.disk(path) == "// mine\n" + Self.original }
        story.wait(for: "the file to count as saved", seconds: 3) { !rig.bench.dirty.contains(path) }
        story.expect(editor(rig, path), disk(path), "the editor and the disk hold the same text, byte for byte")
        story.expect(rig.bench.conflicts[path] == nil, "nothing waits for him", actual: "\(String(describing: rig.bench.conflicts[path]))")
        story.when("he types again and then does nothing")
        let typed = Date()
        type(rig, path, "// more\n")
        story.wait(for: "his text to be written by itself", seconds: 4) { self.disk(path) == "// mine\n// more\n" + Self.original }
        let took = Date().timeIntervalSince(typed)
        story.note("it was written \(String(format: "%.2f", took)) s after he stopped")
        story.expect(took >= 0.9 && took < 2.2, "it is written about one second after his last key, not sooner", actual: "\(took) s")
        story.wait(for: "the file to count as saved again", seconds: 3) { !rig.bench.dirty.contains(path) }
        story.expect(editor(rig, path), disk(path), "the editor and the disk are the same again")
        story.then("his own write did not come back to him as a change")
        rig.turn(0.5)
        story.expect(rig.bench.unseen[path], nil, "the file is not marked as changed by someone")
        story.expect(rig.ask(.state(id: path)).values["flag"] is NSNull || rig.ask(.state(id: path)).values["flag"] == nil, "and has no flag", actual: "a flag")
    }

    /// UX-1: the window closed within a second of his last key lost the text.
    func testClosingRightAfterTypingWritesHisTextFirstAndLosesNothing() throws {
        let story = Story()
        let (rig, root, path) = try rig(story)
        defer { rig.close() }
        story.given("he types in types.ts and closes the window at once, before the editor saves by itself")
        type(rig, path, "// mine\n")
        story.expect(disk(path), Self.original, "the disk still has the old text")
        story.expect(rig.bench.hasUnsaved, true, "the window knows that text of his is not saved")
        story.when("the window is asked to close")
        var closed: Bool?
        let asked = Date()
        rig.bench.saveAll { closed = $0 }
        story.wait(for: "the answer that the window may close", seconds: 3) { closed != nil }
        story.note("his text was on disk \(Int(Date().timeIntervalSince(asked) * 1000)) ms after the close was asked")
        story.expect(closed, true, "it may close")
        story.expect(disk(path), "// mine\n" + Self.original, "his text is on disk before it does")
        story.when("he types in a second file and closes its tab at once")
        let other = root.appendingPathComponent("src/format.ts").path
        rig.open("src/format.ts")
        _ = rig.ask(.focus)
        type(rig, other, "// his\n")
        rig.bench.shut(other)
        story.wait(for: "the tab to close", seconds: 3) { !rig.bench.tabs.contains { $0.id == other } }
        story.expect(disk(other).hasPrefix("// his\n"), "his text of the closed tab is on disk", actual: disk(other))
        story.when("he types again, an agent writes the same file, and the window is asked to close")
        rig.bench.select(path)
        _ = rig.ask(.focus)
        type(rig, path, "// more ")
        let theirs = "export type Item = { name: string };\n"
        rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path)])
        try write(path, theirs)
        story.wait(for: "the bar to come up", seconds: 5) { rig.bench.conflicts[path]?.asks == true }
        closed = nil
        rig.bench.saveAll { closed = $0 }
        story.wait(for: "the answer", seconds: 3) { closed != nil }
        story.expect(closed, false, "the window stays: writing would decide between his text and the agent's for him")
        story.expect(rig.bench.nudged, path, "and the bar is pointed at")
        story.expect(disk(path), theirs, "the agent's text was not written over")
        story.expect(editor(rig, path).contains("// more "), "his text is still in the editor", actual: editor(rig, path))
    }

    func testAnAgentWritesAFileHeHasUnsavedTextInAndTheBarLetsHimSeeTakeOrKeep() throws {
        let story = Story()
        let (rig, _, path) = try rig(story)
        defer { rig.close() }
        story.given("he typed in types.ts and has not saved")
        type(rig, path, "// mine ")
        let mine = editor(rig, path)
        story.when("the agent desktop writes the file on disk")
        let theirs = "export type Item = { name: string; price: number; qty: number; taxed: boolean };\n"
        rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path)])
        try write(path, theirs)
        story.wait(for: "the bar to come up", seconds: 5) { rig.bench.conflicts[path]?.asks == true }
        rig.turn(0.3)
        story.expect(rig.bench.conflicts[path]?.words(file: "types.ts") ?? "", "desktop changed this file while you have text in it that is not saved.", "the bar says who changed the file")
        story.expect(rig.frames("choice").count, 1, "the bar is drawn over the editor")
        story.expect(editor(rig, path), mine, "his text is untouched")
        story.when("he does nothing for a second and a half, so a save by itself would be due")
        rig.turn(1.6)
        story.expect(disk(path), theirs, "his text was not written over the agent's change")
        story.expect(editor(rig, path), mine, "and his text is still in the editor")
        try rig.keep("edit-1-bar")
        story.when("he presses Command S while the bar is up")
        rig.bench.bridge?.tell(.save(id: nil))
        story.wait(for: "the bar to be pointed at", seconds: 3) { rig.bench.nudged == path }
        story.expect(disk(path), theirs, "nothing was written: he has to choose first")
        story.when("he asks to see the difference")
        rig.bench.toggleCompare()
        story.wait(for: "both texts to be shown side by side", seconds: 3) { rig.ask(.state(id: path)).bool("comparing") == true }
        story.expect(rig.ask(.state(id: path)).string("original") ?? "", theirs, "one side is the agent's text")
        story.expect(editor(rig, path), mine, "the other is his")
        try rig.keep("edit-2-difference")
        story.when("a second agent writes while the bar is up")
        let newer = "export type Item = { name: string; price: number; qty: number; taxed: boolean; note: string };\n"
        try write(path, newer)
        story.wait(for: "the newer change to wait in place of the first", seconds: 5) { rig.bench.held(path)?.text == newer }
        story.expect(editor(rig, path), mine, "his text is still untouched")
        story.when("he takes theirs")
        rig.bench.takeTheirs()
        story.wait(for: "the bar to go", seconds: 3) { rig.bench.conflicts[path] == nil }
        rig.turn(0.3)
        story.expect(editor(rig, path), newer, "the editor has the newest text from disk")
        story.expect(disk(path), newer, "the disk is as the agent left it")
        story.expect(rig.ask(.state(id: path)).bool("comparing") ?? true, false, "the side by side view is closed")
        story.expect(rig.bench.said?.contains("Command Z brings it back") ?? false, "a quiet line says that his text was replaced and how to get it back (UX-20)", actual: rig.bench.said ?? "nothing was said")
        let marks = (rig.ask(.state(id: path)).values["marks"] as? [[String: Any]] ?? []).count
        story.expect(marks >= 1, "and what came in is marked as a change", actual: "\(marks) marks")
        story.expect(rig.bench.dirty.contains(path), false, "the file counts as saved")
        story.when("he undoes")
        _ = rig.ask(.undo)
        story.expect(editor(rig, path), mine, "his own text is back: taking theirs lost nothing of his")
    }

    func testKeepMineWritesHisTextOverTheirsAndOnlyThen() throws {
        let story = Story()
        let (rig, _, path) = try rig(story)
        defer { rig.close() }
        type(rig, path, "// mine ")
        let mine = editor(rig, path)
        let theirs = "// theirs\n"
        try write(path, theirs)
        story.given("his unsaved text in the editor and another text on disk, the bar up")
        story.wait(for: "the bar to come up", seconds: 5) { rig.bench.conflicts[path]?.asks == true }
        story.expect(rig.bench.conflicts[path]?.words(file: "types.ts") ?? "", "This file changed on disk while you have text in it that is not saved.", "with no agent's report the bar says that it changed on disk")
        story.when("he keeps his")
        rig.bench.keepMine()
        story.wait(for: "his text to be on disk", seconds: 3) { self.disk(path) == mine }
        story.wait(for: "the bar to go", seconds: 3) { rig.bench.conflicts[path] == nil }
        story.expect(editor(rig, path), mine, "the editor still has his text")
        story.expect(rig.bench.dirty.contains(path), false, "and the file counts as saved")
    }

    func testAWriteThatTheSystemHasNotToldYetIsNotWrittenOver() throws {
        let story = Story()
        let (rig, _, path) = try rig(story)
        defer { rig.close() }
        type(rig, path, "// mine ")
        let mine = editor(rig, path)
        story.given("his unsaved text, and an agent's write that the system has not told the app about (the watcher is stopped here to hold that moment)")
        rig.bench.watcher?.stop()
        let theirs = "// written a moment ago\n"
        try write(path, theirs)
        story.when("he presses Command S in that moment")
        rig.bench.bridge?.tell(.save(id: nil))
        story.wait(for: "the app to find the change by looking at the disk before it writes", seconds: 3) { rig.bench.held(path)?.text == theirs }
        story.expect(disk(path), theirs, "the agent's text on disk is untouched")
        story.expect(editor(rig, path), mine, "his text is in the editor, and the bar asks him")
    }

    func testAFileDeletedWhileHeHasUnsavedTextKeepsHisTextAndCanBeWrittenAgain() throws {
        let story = Story()
        let (rig, _, path) = try rig(story)
        defer { rig.close() }
        type(rig, path, "// mine ")
        let mine = editor(rig, path)
        story.given("his unsaved text in types.ts")
        story.when("the file is deleted on disk")
        try FileManager.default.removeItem(atPath: path)
        story.wait(for: "the bar to say so", seconds: 5) { rig.bench.conflicts[path]?.gone == true }
        story.expect(rig.bench.conflicts[path]?.words(file: "types.ts") ?? "", "types.ts was deleted on disk. Your text is still here.", "the bar says that the file is gone and his text is here")
        story.expect(editor(rig, path), mine, "his text is still in the editor")
        rig.turn(1.5)
        story.expect(FileManager.default.fileExists(atPath: path), false, "a pause does not write the file back by itself")
        try rig.keep("edit-3-deleted")
        story.when("he chooses to write it again")
        rig.bench.keepMine()
        story.wait(for: "the file to be there again with his text", seconds: 3) { self.disk(path) == mine }
        story.wait(for: "the bar to go", seconds: 3) { rig.bench.conflicts[path] == nil }
    }

    func testCommandDShowsWhatChangedSinceHeLastLookedAtTheFile() throws {
        let story = Story()
        let (rig, root, path) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path
        story.given("types.ts as he last saw it, then he goes to cart.ts")
        rig.open("src/cart.ts")
        story.when("an agent changes types.ts twice while he is elsewhere")
        rig.bench.toggleFollow()
        rig.bench.heard([StageLiveTests.edited(1, "w1:p2", path)])
        try write(path, Self.original + "// first\n")
        story.wait(for: "the first change", seconds: 5) { rig.bench.unseen[path] == 1 }
        rig.bench.heard([StageLiveTests.edited(2, "w1:p2", path)])
        try write(path, Self.original + "// first\n// second\n")
        story.wait(for: "the second change", seconds: 5) { rig.bench.unseen[path] == 2 }
        story.when("he comes back to types.ts and presses Command D")
        rig.bench.select(path, focus: false)
        rig.bench.toggleCompare()
        story.wait(for: "the side by side view", seconds: 3) { rig.ask(.state(id: path)).bool("comparing") == true }
        let state = rig.ask(.state(id: path))
        story.expect(state.string("original") ?? "", Self.original, "one side is the file as he last saw it, before both changes")
        story.expect(state.string("text") ?? "", Self.original + "// first\n// second\n", "the other is the file as it is now")
        try rig.keep("edit-4-since-he-looked")
        story.when("he presses Command D again")
        rig.bench.toggleCompare()
        story.wait(for: "the view to close", seconds: 3) { rig.ask(.state(id: path)).bool("comparing") == false }
        story.when("he asks again right away")
        rig.bench.toggleCompare()
        story.wait(for: "the side by side view", seconds: 3) { rig.ask(.state(id: path)).bool("comparing") == true }
        story.expect(rig.ask(.state(id: path)).string("original") ?? "", Self.original + "// first\n// second\n", "now there is nothing new: he has looked")
        rig.bench.endCompare()
        _ = cart
    }

    func testSelectedLinesGoToTheEntryBoxAsAChipWithCommandL() throws {
        let story = Story()
        let (rig, root, _) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path
        rig.open("src/cart.ts")
        _ = rig.ask(.focus)
        story.given("lines 4 to 8 of cart.ts selected in the editor")
        _ = rig.ask(.select(startLine: 4, startColumn: 1, endLine: 8, endColumn: 2))
        story.when("he presses Command L")
        rig.script("window.dispatchEvent(new KeyboardEvent('keydown', {key: 'l', metaKey: true, bubbles: true})); 0")
        story.wait(for: "the reference to be in the entry box", seconds: 3) { !rig.model.attachments.isEmpty }
        story.expect(rig.model.attachments, ["\(cart):4-8"], "the chip names the file and the lines")
        story.expect(AttachmentChips.name(rig.model.attachments[0]), "cart.ts:4-8", "it is drawn with the file's name and the lines")
        story.expect(rig.bench.railShown, true, "the rail with the entry box is in sight")
        story.expect(editor(rig, cart), disk(cart), "the file itself is untouched: the key edits nothing and sends nothing")
        story.when("he presses Command L with nothing selected")
        _ = rig.ask(.select(startLine: 2, startColumn: 1, endLine: 2, endColumn: 1))
        rig.script("window.dispatchEvent(new KeyboardEvent('keydown', {key: 'l', metaKey: true, bubbles: true})); 0")
        rig.turn(0.3)
        story.expect(rig.model.attachments.count, 1, "no second chip is made: the key only goes to the entry box")
        story.when("a selection ends at the start of the next line, as a triple click makes it")
        _ = rig.ask(.select(startLine: 10, startColumn: 1, endLine: 13, endColumn: 1))
        rig.script("window.dispatchEvent(new KeyboardEvent('keydown', {key: 'l', metaKey: true, bubbles: true})); 0")
        story.wait(for: "the second reference", seconds: 3) { rig.model.attachments.count == 2 }
        story.expect(rig.model.attachments.last ?? "", "\(cart):10-12", "the line he did not really select is not named")
    }

    func testEveryCommandOfTheStageHasAKeyInTheMenu() {
        let story = Story()
        let name = "ORCHESTRATOR_RT_DESKTOP_DIR", before = getenv(name).map { String(cString: $0) }
        setenv(name, "/tmp/no-runtime-\(getpid())", 1)
        let delegate = AppDelegate()
        if let before { setenv(name, before, 1) } else { unsetenv(name) }
        let menu = MenuBuilder.mainMenu(target: delegate)
        let all = menu.items.flatMap { $0.submenu?.items ?? [] }
        func keys(_ title: String) -> String {
            guard let item = all.first(where: { $0.title == title }) else { return "not in the menu" }
            var out = ""
            if item.keyEquivalentModifierMask.contains(.control) { out += "control " }
            if item.keyEquivalentModifierMask.contains(.option) { out += "option " }
            if item.keyEquivalentModifierMask.contains(.shift) { out += "shift " }
            if item.keyEquivalentModifierMask.contains(.command) { out += "command " }
            return out + item.keyEquivalent
        }
        story.given("the app's menu")
        let wanted = [
            ("Open File by Name", "command p"), ("Find in Files", "option command f"), ("Save", "command s"), ("Close", "command w"),
            ("Show Changes", "command d"), ("Take Theirs", "option command t"), ("Keep Mine", "option command k"),
            ("Next File", "shift command ]"), ("Previous File", "shift command ["), ("Show Files", "command b"), ("Show Agents", "command 0"),
            ("Write to the Orchestrator", "command l"), ("Stop the Orchestrator", "command ."), ("Follow the Agents", "shift command f"),
        ]
        for (title, expected) in wanted {
            story.expect(keys(title), expected, "\"\(title)\" is in the menu with its key, so the keyboard alone does it")
        }
        for gone in ["Open Folder…", "Open Recent", "Close Project"] {
            story.expect(keys(gone), "not in the menu", "\"\(gone)\" is gone: no window on a folder is opened by hand")
        }
        let used = all.filter { !$0.keyEquivalent.isEmpty }.map { keys($0.title) }
        story.expect(used.count, Set(used).count, "no two commands share a key")
    }
}
