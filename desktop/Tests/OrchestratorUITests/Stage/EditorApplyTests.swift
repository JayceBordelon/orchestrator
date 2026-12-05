import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// An agent's change in the editor page, headless and through the bridge only: his
/// cursor, selection, scroll and undo, the wash and the flag, and following.
@MainActor
final class EditorApplyTests: XCTestCase {
    static let id = "/p/a.ts"
    static let lines = (1...200).map { "const value\($0) = \($0);" }
    static let text = lines.joined(separator: "\n") + "\n"

    /// A page with the 200 line file open, and the wash made short so a test can see it go.
    private func page(_ story: Story, hold: Double = 300, wash: Double = 320, text: String = EditorApplyTests.text) -> EditorRig {
        let rig = EditorRig(story, size: NSSize(width: 900, height: 600))
        rig.ready()
        var theme = EditorLook.theme(dark: false, reduced: false, ids: [])
        theme.motion["hold"] = hold
        theme.motion["wash"] = wash
        theme.motion["autosave"] = 0
        rig.send(.theme(theme))
        rig.send(.open(id: Self.id, path: Self.id, text: text))
        rig.run(0.2)
        return rig
    }

    private func apply(_ rig: EditorRig, from old: String, to new: String, agent: String? = nil, follow: Bool = false, animate: Bool = true) -> EditorReply {
        let diff = LineDiff.edits(from: old, to: new)
        return rig.send(.apply(id: Self.id, edits: diff.edits, base: diff.base, agent: agent, follow: follow, animate: animate))
    }

    private func washed(_ state: EditorReply, _ name: String = "oc-wash") -> [String] {
        (state.values["decorations"] as? [[String: Any]] ?? [])
            .filter { (($0["line"] as? String) ?? "").contains(name) || (name == "oc-seen" && (($0["margin"] as? String) ?? "").hasPrefix("oc-seen")) }
            .map { "\($0["from"] ?? 0)-\($0["to"] ?? 0)" }.sorted()
    }

    private func changed(_ at: Int, with new: [String], removing: Int = 0) -> String {
        var lines = Self.lines
        lines.replaceSubrange((at - 1)..<(at - 1 + removing), with: new)
        return lines.joined(separator: "\n") + "\n"
    }

    func testAnAgentWriteToAnOpenFileKeepsHisCursorSelectionAndScrollWhenItIsBelowHisView() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.given("he is at line 20 with two lines selected, the view scrolled to there")
        rig.send(.show(id: Self.id, line: 20))
        rig.send(.select(startLine: 20, startColumn: 7, endLine: 21, endColumn: 4))
        rig.run(0.5)
        let before = rig.state()
        story.note("before: selection \(before.values["selection"] ?? "?"), scroll top \(before.double("scrollTop") ?? -1), lines \(before.int("firstLine") ?? 0) to \(before.int("lastLine") ?? 0)")
        story.when("an agent puts three lines in at line 150, far below what he sees")
        let new = changed(150, with: ["// one", "// two", "// three"])
        let reply = apply(rig, from: Self.text, to: new, agent: "scout")
        story.expect(reply.ok, "the page takes the change", actual: "\(reply.values)")
        rig.run(0.3)
        let after = rig.state()
        story.expect(after.string("text") ?? "", new, "the text is the new text")
        story.expect(after.values["selection"] as? [Int] ?? [], [20, 7, 21, 4], "his selection is exactly where it was")
        story.expect(after.double("scrollTop") ?? -1, before.double("scrollTop") ?? -2, "the view has not moved by a point")
        story.expect(after.int("firstLine") ?? 0, before.int("firstLine") ?? -1, "the same first line is in view")
        story.expect(after.bool("dirty") ?? true, false, "the file counts as saved: it is what is on disk")
    }

    func testAnAgentWriteAboveHisViewMovesHisCursorAndViewWithTheTextSoHeSeesTheSameLines() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.given("he is at line 100 with a selection, the view around it")
        rig.send(.show(id: Self.id, line: 100))
        rig.send(.select(startLine: 100, startColumn: 3, endLine: 100, endColumn: 9))
        rig.run(0.5)
        let before = rig.state()
        let lineHeight = 20.0
        story.when("an agent puts five lines in at line 2, above what he sees")
        let new = changed(2, with: ["// a", "// b", "// c", "// d", "// e"])
        story.expect(apply(rig, from: Self.text, to: new).ok, "the page takes the change", actual: "refused")
        rig.run(0.3)
        var after = rig.state()
        story.expect(after.values["selection"] as? [Int] ?? [], [105, 3, 105, 9], "his selection is on the same text, which is five lines further down now")
        story.expect(after.double("scrollTop") ?? -1, (before.double("scrollTop") ?? 0) + 5 * lineHeight, "the view moved by five lines, so the same lines are on screen")
        story.expect(after.int("firstLine") ?? 0, (before.int("firstLine") ?? 0) + 5, "the first line in view is the same line of text as before")
        story.when("the agent takes those five lines out again and three more above him")
        let third = changed(2, with: [], removing: 3)
        story.expect(apply(rig, from: new, to: third).ok, "the page takes the second change", actual: "refused")
        rig.run(0.3)
        after = rig.state()
        story.expect(after.values["selection"] as? [Int] ?? [], [97, 3, 97, 9], "his selection moved up with the text, to line 97")
        story.expect(after.double("scrollTop") ?? -1, (before.double("scrollTop") ?? 0) - 3 * lineHeight, "and the view with it")
    }

    func testAnAgentWriteInsideHisViewLeavesTheViewWhereItIs() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        rig.send(.show(id: Self.id, line: 100))
        rig.run(0.5)
        let before = rig.state()
        let middle = ((before.int("firstLine") ?? 90) + (before.int("lastLine") ?? 110)) / 2 + 3
        story.given("he looks at lines \(before.int("firstLine") ?? 0) to \(before.int("lastLine") ?? 0)")
        story.when("an agent changes line \(middle), which he sees")
        story.expect(apply(rig, from: Self.text, to: changed(middle, with: ["const changed = true;"], removing: 1), agent: "scout").ok, "the page takes it", actual: "refused")
        rig.run(0.3)
        story.expect(rig.state().double("scrollTop") ?? -1, before.double("scrollTop") ?? -2, "the view does not move: the change happens before his eyes")
    }

    func testHisOwnTypingCanStillBeUndoneAfterAnAgentWrote() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.given("he typed at the start of line 1 and has not saved")
        rig.send(.focus)
        rig.send(.select(startLine: 1, startColumn: 1, endLine: 1, endColumn: 1))
        rig.send(.type("mine "))
        let typed = "mine " + Self.text
        story.expect(rig.state().string("text") ?? "", typed, "his text is in the file")
        story.when("an agent's change comes for line 150 and is put in because the app says so (as after he chose to take it)")
        let diff = LineDiff.edits(from: typed, to: "mine " + changed(150, with: ["// agent"]))
        story.expect(rig.send(.apply(id: Self.id, edits: diff.edits, base: diff.base, force: true)).ok, "the change is taken", actual: "refused")
        story.expect(rig.state().bool("canUndo") ?? false, true, "there is something to undo")
        story.when("he undoes once")
        rig.send(.undo)
        story.expect(rig.state().string("text") ?? "", typed, "the first undo takes the agent's change back, as one step, and leaves all of his typing")
        story.when("he goes on undoing (the editor undoes typing a word at a time)")
        var steps = 0
        while steps < 4, rig.state().string("text") != Self.text {
            rig.send(.undo)
            steps += 1
        }
        story.expect(rig.state().string("text") ?? "", Self.text, "his own typing is taken back too, after \(steps) more: his undo history was kept under the agent's change")
        story.expect(rig.state().bool("canUndo") ?? true, false, "and then there is nothing left to undo")
        story.when("he redoes everything")
        var again = 0
        while again < 6, rig.state().bool("canRedo") == true {
            rig.send(.redo)
            again += 1
        }
        story.expect(rig.state().string("text") ?? "", "mine " + changed(150, with: ["// agent"]), "his typing and the agent's change come back in order")
    }

    func testTheWashLiesOnExactlyTheChangedLinesAndIsGoneAfterItsFade() {
        let story = Story()
        let rig = page(story, hold: 400, wash: 480)
        defer { rig.close() }
        story.given("a wash that holds 400 ms and fades over 480 ms (the app's own is 5.6 s and 2.4 s)")
        story.when("an agent replaces line 10 by two lines and adds one at line 50, and takes line 80 away")
        var lines = Self.lines
        lines.remove(at: 79)
        lines.insert("// fifty", at: 49)
        lines.replaceSubrange(9..<10, with: ["// ten a", "// ten b"])
        let new = lines.joined(separator: "\n") + "\n"
        story.expect(apply(rig, from: Self.text, to: new, agent: "scout").ok, "the page takes the change", actual: "refused")
        let first = rig.state()
        story.expect(washed(first), ["10-11", "51-51"], "the wash is on the two new lines 10 and 11 and on the new line 51, and nowhere else")
        story.expect(washed(first, "oc-seen"), ["10-11", "51-51", "82-82"], "the quiet marks beside the lines are on each hunk, also where a line went (at the line that stands there now)")
        story.when("the hold is over and the fade is half way")
        rig.run(0.66)
        let half = rig.state()
        let classes = (half.values["decorations"] as? [[String: Any]] ?? []).compactMap { $0["line"] as? String }.filter { $0.contains("oc-wash") }
        story.note("half way the wash has the classes \(classes)")
        story.expect(washed(half), ["10-11", "51-51"], "it is still on the same lines")
        story.expect(classes.allSatisfy { !$0.hasSuffix("oc-s0") }, "and it is paler than at the start", actual: "\(classes)")
        story.when("the fade is over")
        rig.run(0.6)
        let done = rig.state()
        story.expect(washed(done), [], "no wash is left")
        story.expect(washed(done, "oc-seen"), ["10-11", "51-51", "82-82"], "the quiet marks stay, until he has looked")
        story.when("the app says he has seen the file")
        rig.send(.seen(id: Self.id))
        story.expect(washed(rig.state(), "oc-seen"), [], "the marks are gone too")
    }

    /// UX-10: a rewrite of many lines is shown from its start, not from its end.
    func testALargeChangeIsShownFromItsStartAndASmallOneWhole() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.given("the view at the top of the 200 line file")
        story.when("an agent rewrites lines 101 to 180, far more than fits in view, and the editor follows")
        var lines = Self.lines
        lines.replaceSubrange(100..<180, with: (1...80).map { "// rewritten \($0)" })
        let big = lines.joined(separator: "\n") + "\n"
        let reply = apply(rig, from: Self.text, to: big, agent: "scout", follow: true)
        story.expect(reply.int("first"), 101, "the page says where the change starts")
        rig.run(0.6)
        let after = rig.state()
        let first = after.int("firstLine") ?? 0, last = after.int("lastLine") ?? 0
        story.note("lines \(first) to \(last) are in view")
        story.expect(first <= 101 && first >= 97, "the first changed line 101 is in view near the top, with at most a few lines before it", actual: "first line in view \(first)")
        story.expect(last < 180, "its end is below the view, since it does not fit", actual: "\(last)")
        story.when("it then changes lines 5 to 7, which fit")
        lines.replaceSubrange(4..<7, with: ["// a", "// b", "// c"])
        let small = lines.joined(separator: "\n") + "\n"
        _ = apply(rig, from: big, to: small, agent: "scout", follow: true)
        rig.run(0.6)
        let then = rig.state()
        story.expect((then.int("firstLine") ?? 99) <= 5 && (then.int("lastLine") ?? 0) >= 7, "all three lines are in view", actual: "\(then.int("firstLine") ?? 0) to \(then.int("lastLine") ?? 0)")
    }

    /// UX-8, UX-19, UX-23, UX-30, UX-32: the line that fades is in the code's font, the
    /// flag stands on a line with text, a removal leaves its own mark, marks say who
    /// wrote and do not pile up.
    func testMarksSayWhoWroteAreOnePerChangeAndARemovalLeavesANotch() {
        let story = Story()
        let rig = page(story, hold: 4000, wash: 400)
        defer { rig.close() }
        story.when("scout takes lines 20 to 22 away")
        var lines = Self.lines
        lines.removeSubrange(19..<22)
        var now = lines.joined(separator: "\n") + "\n"
        _ = apply(rig, from: Self.text, to: now, agent: "scout")
        let font = rig.script("(function(){var n=document.querySelector('.oc-gone');if(!n){return 'no line fades';}var a=getComputedStyle(n),b=getComputedStyle(document.querySelector('.view-lines'));return b.fontFamily.indexOf(a.fontFamily)===0&&a.fontSize===b.fontSize&&a.lineHeight===b.lineHeight?'same':a.fontFamily+' '+a.fontSize+' against '+b.fontFamily+' '+b.fontSize;})()") as? String
        story.expect(font, "same", "the lines that fade out are drawn in the font and size of the code")
        func marks() -> [String] {
            (rig.state().values["marks"] as? [[String: Any]] ?? []).map { "\($0["from"] ?? 0)-\($0["to"] ?? 0) \(($0["cut"] as? Bool) == true ? "cut" : "changed") \($0["who"] as? String ?? "nobody")" }
        }
        story.expect(marks(), ["20-20 cut scout"], "where the lines went there is a notch of its own, with scout's name")
        story.when("fixer then writes line 50 ten times, and lines 51 and 52 after it")
        for round in 1...10 {
            let before = now
            lines[49] = "// fixer \(round)"
            now = lines.joined(separator: "\n") + "\n"
            _ = apply(rig, from: before, to: now, agent: "fixer")
        }
        let before = now
        lines.insert(contentsOf: ["// more", "// and more"], at: 50)
        now = lines.joined(separator: "\n") + "\n"
        _ = apply(rig, from: before, to: now, agent: "fixer")
        story.expect(marks(), ["20-20 cut scout", "50-52 changed fixer"], "eleven changes side by side are one mark, and each mark says who wrote it")
        story.when("a change of nobody yet comes at line 100 and ends in an empty line, and is named a moment later")
        let unnamed = now
        lines.insert(contentsOf: ["// late", ""], at: 99)
        now = lines.joined(separator: "\n") + "\n"
        let reply = apply(rig, from: unnamed, to: now)
        story.expect(reply.int("last"), 100, "the change's last line with text is 100, not the empty line 101")
        rig.send(.flag(id: Self.id, line: 101, name: "scout"))
        let flag = rig.state().values["flag"] as? [String: Any]
        story.expect(flag?["line"] as? Int, 100, "the flag stands at the line with text")
        story.expect(marks().contains("100-101 changed scout"), "and the mark of that change has its name now", actual: "\(marks())")
    }

    /// UX-21: the text stands at the same place in a file too large to fold.
    func testTheTextStartsAtTheSamePlaceInAFileTooLargeToFold() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        let small = rig.state().double("contentLeft") ?? -1
        story.when("a file of 6000 lines is shown, where folding is left out")
        let large = (1...6000).map { "line \($0)" }.joined(separator: "\n")
        rig.send(.open(id: "/p/large.ts", path: "/p/large.ts", text: large))
        rig.run(0.3)
        let wide = rig.state().double("contentLeft") ?? -2
        story.note("the text starts at \(small) pt in the small file and \(wide) pt in the large one")
        story.expect(wide, small, "the text column does not move between the two")
    }

    /// UX-11: both sides of a comparison are named, and it is side by side.
    func testAComparisonNamesItsSidesAndStandsSideBySide() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.when("his text is compared with scout's change")
        rig.send(.compare(id: Self.id, original: changed(10, with: ["// scout"]), left: "scout's change", right: "Your text, not saved", theirs: true))
        rig.run(0.5)
        let state = rig.state()
        story.expect(state.values["sides"] as? [String], ["scout's change", "Your text, not saved"], "each side says whose text it is")
        story.expect(state.bool("sideBySide"), true, "the two stand side by side in an editor 900 pt wide")
        let seen = rig.script("(function(){var s=getComputedStyle(document.getElementById('sides'));var c=document.body.classList;return s.display+' '+c.contains('comparing')+' '+c.contains('theirs')+' '+c.contains('labeled')+' '+document.querySelectorAll('#compare .codicon-arrow-right, #compare .codicon-diff-insert, #compare .codicon-diff-remove').length;})()") as? String
        story.expect(seen, "block true true true 0", "the names are shown, the colors are those of two texts side by side, and no arrow or sign stands in the gutter")
        rig.picture("compare-sides")
        rig.send(.endCompare)
        story.expect(rig.script("var c=document.body.classList;c.contains('comparing')||c.contains('theirs')||c.contains('labeled')") as? Bool, false, "all of it goes with the comparison")
    }

    func testTheFlagIsOnTheLastLineTheAgentWroteAndGlidesToTheNext() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.when("scout writes three lines at line 5")
        let second = changed(5, with: ["// one", "// two", "// three"])
        story.expect(apply(rig, from: Self.text, to: second, agent: "scout").ok, "the page takes it", actual: "refused")
        rig.run(0.4)
        var flag = rig.state().values["flag"] as? [String: Any]
        story.expect(flag?["line"] as? Int ?? 0, 7, "the flag is at line 7, the last of the three")
        story.expect(flag?["text"] as? String ?? "", "scout", "it shows the agent's name")
        story.expect(flag?["shown"] as? Bool ?? false, true, "and is in sight")
        let top = rig.script("document.getElementById('flag').getBoundingClientRect().top") as? Double ?? -1
        story.when("fixer writes line 12")
        var lines = second.components(separatedBy: "\n")
        lines[11] = "// fixer"
        story.expect(apply(rig, from: second, to: lines.joined(separator: "\n"), agent: "fixer").ok, "the page takes it", actual: "refused")
        rig.run(0.5)
        flag = rig.state().values["flag"] as? [String: Any]
        story.expect(flag?["line"] as? Int ?? 0, 12, "the flag went to line 12")
        story.expect(flag?["text"] as? String ?? "", "fixer", "with the other agent's name")
        let next = rig.script("document.getElementById('flag').getBoundingClientRect().top") as? Double ?? -1
        story.expect(next - top, 100, "it stands five lines of 20 points lower than before")
        story.expect(rig.script("getComputedStyle(document.getElementById('flag')).transitionProperty") as? String ?? "", "opacity, transform", "it gets there by gliding: its place is a transition, not a jump")
        story.when("the line with the flag is scrolled out of view")
        rig.send(.show(id: Self.id, line: 180))
        rig.run(0.6)
        story.expect((rig.state().values["flag"] as? [String: Any])?["shown"] as? Bool ?? true, false, "the flag is not drawn over other lines")
    }

    func testFollowingGoesToTheLineOnlyWhenItIsOutOfViewAndStopsWhenHeScrollsOrClicks() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        var current = Self.text
        func write(_ line: Int, _ word: String, follow: Bool = true) {
            var lines = current.components(separatedBy: "\n")
            lines[line - 1] = "// \(word)"
            let new = lines.joined(separator: "\n")
            story.expect(apply(rig, from: current, to: new, agent: "scout", follow: follow).ok, "the change to line \(line) is taken", actual: "refused")
            current = new
        }
        story.given("the view at the top of the file, following on")
        story.when("the agent writes line 5, which is in view")
        let top = rig.state().double("scrollTop") ?? -1
        write(5, "in view")
        rig.run(0.5)
        story.expect(rig.state().double("scrollTop") ?? -2, top, "the view does not scroll at all: the line is already seen")
        story.when("the agent writes line 150, which is not in view")
        write(150, "far")
        rig.run(0.9)
        var state = rig.state()
        story.expect((state.int("firstLine") ?? 0) <= 150 && 150 <= (state.int("lastLine") ?? 0), "the view scrolled so that line 150 is seen", actual: "lines \(state.int("firstLine") ?? 0) to \(state.int("lastLine") ?? 0)")
        story.when("he turns the wheel in the editor")
        rig.script("document.getElementById('stage').dispatchEvent(new WheelEvent('wheel', {deltaY: 30, bubbles: true})); 0")
        rig.run(0.1)
        story.expect(rig.events.contains(.hand(why: "scroll")), "the page says that his hand is on the wheel", actual: "\(rig.events.suffix(4))")
        story.expect(rig.state().bool("follow") ?? false, true, "following stays on in the page")
        let held = rig.state().double("scrollTop") ?? -1
        write(10, "under his hand")
        rig.run(0.5)
        story.expect(rig.state().double("scrollTop") ?? -2, held, "a change that lands within a moment of his wheel does not take the view from under his hand")
        story.when("the moment is over, he has asked for nothing, and the agent writes line 20")
        rig.run(Stage.Motion.rest)
        write(20, "again")
        rig.run(0.9)
        state = rig.state()
        story.expect((state.int("firstLine") ?? 0) <= 20 && 20 <= (state.int("lastLine") ?? 0), "the view goes to line 20", actual: "lines \(state.int("firstLine") ?? 0) to \(state.int("lastLine") ?? 0)")
        story.when("he clicks into the editor")
        rig.script("document.querySelector('#stage .view-lines').dispatchEvent(new MouseEvent('mousedown', {bubbles: true, clientX: 200, clientY: 200})); 0")
        rig.run(0.1)
        story.expect(rig.state().bool("follow") ?? false, true, "following stays on in the page after a click too")
        story.when("a change comes that is not to be followed at all")
        rig.run(Stage.Motion.rest + 0.1)
        let before = rig.state().double("scrollTop") ?? -1
        write(190, "not followed", follow: false)
        rig.run(0.6)
        story.expect(rig.state().double("scrollTop") ?? -2, before, "the view stays: only what the app says to follow is followed")
    }

    func testHisUnsavedTextIsRefusedToBeWrittenOverAndHunksThatDoNotFitAreRefused() {
        let story = Story()
        let rig = page(story)
        defer { rig.close() }
        story.given("he typed in the file and has not saved")
        rig.send(.focus)
        rig.send(.type("mine "))
        let mine = rig.state().string("text") ?? ""
        story.when("an agent's change arrives")
        let reply = apply(rig, from: Self.text, to: changed(150, with: ["// agent"]))
        story.expect(reply.ok, false, "the page does not take it")
        story.expect(reply.reason ?? "", "dirty", "and says why: his text is not saved")
        story.expect(rig.state().string("text") ?? "", mine, "his text is untouched")
        story.expect(rig.send(.replace(id: Self.id, text: "everything new")).reason ?? "", "dirty", "the whole text at once is refused the same way")
        story.when("his text is saved, and hunks arrive that were made against another count of lines")
        rig.send(.saved(id: Self.id, version: rig.state().int("version") ?? 0))
        story.expect(rig.state().bool("dirty") ?? true, false, "the file is clean")
        let stale = rig.send(.apply(id: Self.id, edits: [LineEdit(start: 3, remove: 1, lines: ["x"])], base: 150))
        story.expect(stale.reason ?? "", "stale", "they are refused as not fitting, so the app can give the text whole")
        let beyond = rig.send(.apply(id: Self.id, edits: [LineEdit(start: 500, remove: 2, lines: ["x"])], base: 201))
        story.expect(beyond.reason ?? "", "stale", "a hunk beyond the end is refused too")
        story.expect(rig.state().string("text") ?? "", mine, "and nothing was changed by either")
        story.expect(rig.send(.apply(id: "/p/not-open.ts", edits: [], base: 1)).reason ?? "", "closed", "a change for a file the page does not have is refused as closed")
    }

    func testThreeHundredChangesAtRandomAllGiveTheTextThatIsOnDisk() {
        let story = Story()
        let rig = page(story, text: "")
        defer { rig.close() }
        var seed: UInt64 = 0x1234_5678_9ABC_DEF1
        func next(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(max(below, 1)))
        }
        let words = ["", "a", "b", "let x = 1", "}", "{", "  indented", "é", "🚀 emoji", "same", "same", "\tx", "漢字"]
        story.given("an empty file, and 300 changes at random: lines come, go and are replaced, at the top, the end and in between, with and without a last line end")
        var current = ""
        var failures: [String] = []
        for round in 0..<300 {
            var lines = TextLines(current).lines
            for _ in 0..<(1 + next(4)) {
                let at = next(lines.count + 1)
                switch next(4) {
                case 0, 1: lines.insert(words[next(words.count)], at: at)
                case 2: if at < lines.count, lines.count > 1 { lines.remove(at: at) }
                default: if at < lines.count { lines[at] = words[next(words.count)] }
                }
            }
            if next(20) == 0 { lines = [""] }
            let new = lines.joined(separator: "\n")
            let diff = LineDiff.edits(from: current, to: new)
            var reply: EditorReply?
            rig.bridge.tell(.apply(id: Self.id, edits: diff.edits, base: diff.base, agent: "scout", animate: round % 3 == 0)) { reply = $0 }
            var text: EditorReply?
            rig.bridge.tell(.text(id: Self.id)) { text = $0 }
            let end = Date().addingTimeInterval(10)
            while text == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
            if reply?.ok != true || text?.string("text") != new {
                failures.append("change \(round): from \(current.debugDescription) to \(new.debugDescription) with \(diff.edits) gave \((text?.string("text") ?? "nothing").debugDescription), answer \(reply?.values ?? [:])")
                if failures.count >= 3 { break }
                rig.send(.replace(id: Self.id, text: new, force: true))
            }
            current = new
        }
        story.expect(failures, [], "after every change the page's text is exactly the new text")
    }
}
