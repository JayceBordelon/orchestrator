import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What an agent writes opens by itself, is gone to as its lines land, and leaves by
/// itself a moment after the last write. His own tabs are never taken from him.
@MainActor
final class StageArrivalTests: XCTestCase {
    private static let long = (1...240).map { "export const value\($0) = \($0);" }.joined(separator: "\n") + "\n"

    private func rig(_ story: Story, _ files: [String: String] = [:], git: Bool = false) throws -> (StageRig, URL) {
        let root = try StageFixture.make(files)
        if git {
            let environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM": "1"]
            for arguments in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t.invalid", "commit", "-q", "-m", "first"]] {
                _ = Shell.output("/usr/bin/git", ["-C", root.path] + arguments, environment: environment, timeout: 20)
            }
        }
        let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), rows: CrewShotsTests.rows(), state: .working)
        rig.ready()
        // The system needs a moment before it listens to a new folder.
        rig.turn(0.6)
        // No agent counts as still at work, unless a test says so: a tab leaves a
        // moment after its last write, and nobody is presumed to have written.
        rig.bench.isWorking = { _ in false }
        rig.bench.workers = { [] }
        return (rig, root)
    }

    private func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
    private func text(_ rig: StageRig, _ path: String) -> String { rig.ask(.state(id: path)).string("text") ?? "<the page does not have the file>" }
    private func isTab(_ rig: StageRig, _ path: String) -> Bool { rig.bench.tabs.contains { $0.id == path } }

    private func inView(_ rig: StageRig, _ line: Int) -> (Bool, String) {
        let state = rig.ask(.state())
        let first = state.int("firstLine") ?? 0, last = state.int("lastLine") ?? 0
        return (first <= line && line <= last, "lines \(first) to \(last) are in view")
    }

    /// An agent's tool wrote the file: the journal says so, and the disk has it.
    private func agentWrites(_ rig: StageRig, _ seq: UInt64, _ pane: String, _ path: String, _ text: String) throws {
        rig.model.workbench?.heard([StageLiveTests.edited(seq, pane, path)])
        try write(path, text)
    }

    func testAFileAnAgentWritesOpensByItselfInFrontAndLeavesByItselfAfterTheLastWrite() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path, types = root.appendingPathComponent("src/types.ts").path
        var kept: [[String]] = []
        let before = rig.bench.onTabs
        rig.bench.onTabs = { tabs, active in
            kept.append(tabs)
            before(tabs, active)
        }
        rig.open("src/cart.ts")
        story.given("cart.ts open by him and in front, types.ts not open, and he touches nothing from here on")
        story.when("pane w1:p5 (docs) writes types.ts")
        let began = Date()
        try agentWrites(rig, 1, "w1:p5", types, "export type Item = { name: string; price: number; qty: number };\nexport type Tax = number;\n")
        story.wait(for: "types.ts to be in front by itself", seconds: 5) { rig.bench.active == types }
        story.note("in front \(Int(Date().timeIntervalSince(began) * 1000)) ms after the write")
        story.expect(rig.bench.arrived.contains(types), "the tab is the agent's, not his")
        story.wait(for: "the page to have the file", seconds: 5) { rig.bench.tabs.first { $0.id == types }?.body == .text }
        rig.turn(0.4)
        story.expect(text(rig, types).contains("export type Tax = number;"), "the page shows what the agent wrote", actual: text(rig, types))
        story.expect(rig.ask(.state()).string("active") ?? "", types, "and it is the file the page shows")
        story.expect(kept.allSatisfy { !$0.contains(types) }, "the agent's tab is not among the tabs that open again next time", actual: "\(kept)")

        story.when("the agent writes it again a second later")
        rig.turn(1.0)
        let again = Date()
        try agentWrites(rig, 2, "w1:p5", types, "export type Item = { name: string; price: number; qty: number };\nexport type Tax = number;\nexport type Sum = number;\n")
        story.wait(for: "the second write to be in the page", seconds: 5) { self.text(rig, types).contains("Sum") }
        try rig.keep("arrival-1-opened-by-itself")
        rig.turn(Stage.Motion.linger - 1.0)
        story.expect(isTab(rig, types), "\(Stage.Motion.linger - 1.0) s after the second write the tab is still there: a burst of writes keeps it open")
        story.wait(for: "the tab to leave by itself", seconds: 6) { !self.isTab(rig, types) }
        let stayed = Date().timeIntervalSince(again)
        story.expect(stayed >= Stage.Motion.linger - 0.1 && stayed < Stage.Motion.linger + 1.5, "it left about \(Stage.Motion.linger) s after the last write", actual: String(format: "%.2f s after it", stayed))
        story.expect(rig.bench.active ?? "", cart, "the editor is back on the file he had in front")
        story.expect(isTab(rig, cart), "his own tab is still there")
        rig.turn(0.4)
        story.expect(rig.ask(.state()).string("active") ?? "", cart, "and the page shows his file again")
        story.expect(!(rig.ask(.state()).values["open"] as? [String] ?? []).contains(types), "the page has let the agent's file go")
        try rig.keep("arrival-2-left-by-itself")

        story.when("a long time passes with no write")
        rig.turn(Stage.Motion.linger + 0.5)
        story.expect(isTab(rig, cart), "his own tab never leaves by itself")
    }

    func testEveryFileWrittenAtOnceGetsItsTabAndEachLeavesOnItsOwn() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let types = root.appendingPathComponent("src/types.ts").path, format = root.appendingPathComponent("src/format.ts").path
        let readme = root.appendingPathComponent("README.md").path
        rig.open("README.md")
        story.given("README.md open by him, and two agents that write two other files within a moment")
        try agentWrites(rig, 1, "w1:p5", types, "export type Item = { name: string };\n")
        try agentWrites(rig, 2, "w1:p2", format, "export const money = (n: number) => `${n.toFixed(2)} EUR`;\n")
        story.wait(for: "both files to have a tab", seconds: 5) { self.isTab(rig, types) && self.isTab(rig, format) }
        story.expect(rig.bench.arrived, [types, format], "both tabs are the agents'")
        let front = rig.bench.active ?? ""
        story.expect(front == types || front == format, "one of them is in front", actual: front)
        story.note("the other waits behind with its mark: the editor stays with one file for \(Stage.Motion.stay) s")
        story.when("only format.ts is written again, two seconds later")
        rig.turn(2.0)
        try write(format, "export const money = (n: number) => `${n.toFixed(2)} USD`;\n")
        story.wait(for: "types.ts to leave", seconds: 5) { !self.isTab(rig, types) }
        story.expect(isTab(rig, format), "format.ts is still open: it was written later")
        story.expect(rig.bench.active ?? "", format, "and the editor is on it, the agents' file written last")
        story.wait(for: "format.ts to leave too", seconds: 6) { !self.isTab(rig, format) }
        story.expect(rig.bench.active ?? "", readme, "then the editor is back on his file")
        story.expect(rig.bench.tabs.map(\.id), [readme], "and only his tab is left")
    }

    func testATabHeMadeHisOwnStays() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let types = root.appendingPathComponent("src/types.ts").path, format = root.appendingPathComponent("src/format.ts").path
        let checkout = root.appendingPathComponent("src/api/checkout.ts").path
        story.given("no file open")
        story.when("an agent writes types.ts and he then clicks its tab")
        try agentWrites(rig, 1, "w1:p5", types, "export type Item = { name: string };\n")
        story.wait(for: "types.ts to open", seconds: 5) { rig.bench.tabs.first { $0.id == types }?.body == .text }
        rig.bench.select(types)
        story.expect(rig.bench.arrived.isEmpty, "the tab is his now")
        story.when("an agent writes format.ts and he then types into it")
        rig.turn(Stage.Motion.stay + 0.1)
        try agentWrites(rig, 2, "w1:p5", format, "export const money = (n: number) => `${n.toFixed(2)} EUR`;\n")
        story.wait(for: "format.ts to be in front", seconds: 5) { rig.bench.active == format && rig.bench.tabs.first { $0.id == format }?.body == .text }
        rig.turn(0.3)
        _ = rig.ask(.focus)
        _ = rig.ask(.type("// mine\n"))
        story.wait(for: "his text to be seen as not saved", seconds: 3) { rig.bench.dirty.contains(format) }
        story.expect(!rig.bench.arrived.contains(format), "the tab is his now")
        story.when("an agent writes checkout.ts while his text in format.ts is not saved")
        _ = rig.ask(.type("// more of mine\n"))
        try agentWrites(rig, 3, "w1:p5", checkout, try String(contentsOfFile: checkout, encoding: .utf8) + "// guarded\n")
        story.wait(for: "checkout.ts to get its tab", seconds: 5) { self.isTab(rig, checkout) }
        story.expect(rig.bench.active ?? "", format, "the editor stays on the file he types in: his next key must not land in another file")
        story.expect(rig.bench.unseen[checkout] != nil, "the agent's file waits behind with its mark")
        story.when("more than the moment of a tab passes")
        let typed = Date()
        rig.turn(Stage.Motion.linger + 1.0)
        story.expect(isTab(rig, types), "the tab he clicked is still there")
        story.expect(isTab(rig, format), "the tab he typed in is still there")
        story.expect(isTab(rig, checkout), "the agent's tab is still there too: it was never in front, so it has not been seen and is not dropped (UX-3)")
        story.expect(rig.bench.waiting, [checkout], "it waits in line for the front")
        let saved = try String(contentsOfFile: format, encoding: .utf8)
        story.expect(saved.contains("// mine"), "and his text was saved to disk meanwhile", actual: saved)
        story.when("his hands have been off the editor for \(Stage.Motion.hands) s")
        story.wait(for: "checkout.ts to come to the front by itself", seconds: Stage.Motion.hands + 3) { rig.bench.active == checkout }
        let came = Date().timeIntervalSince(typed)
        story.expect(came >= Stage.Motion.hands - 0.3, "it came once he had been hands off for the rule's time, not sooner", actual: String(format: "%.2f s after his last key", came))
        let front = Date()
        rig.turn(0.4)
        story.expect(text(rig, checkout).contains("// guarded"), "and it shows what the agent wrote", actual: text(rig, checkout))
        story.wait(for: "it to leave again", seconds: Stage.Motion.linger + 3) { !self.isTab(rig, checkout) }
        let stayed = Date().timeIntervalSince(front)
        story.expect(stayed >= Stage.Motion.linger - 0.2, "its moment counted from when it was in front, not from the write", actual: String(format: "%.2f s in front", stayed))
        story.expect(rig.bench.active ?? "", format, "and the editor is back on the file he typed in")
    }

    /// UX-4: two agents that write at the same time do not make the editor ping pong.
    func testTwoAgentsWritingAtOnceAreShownInTurnsOfAFewSecondsEach() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path, test = root.appendingPathComponent("tests/cart.test.ts").path
        rig.open("README.md")
        story.given("README.md open by him, and two agents that each write their own file every 0.8 s for 8 s")
        var fronts: [(String, Double)] = []
        let began = Date()
        var seq: UInt64 = 0
        var last = rig.bench.active
        var marked = false
        for round in 1...10 {
            seq += 1
            try agentWrites(rig, seq, "w1:p5", cart, "// scout \(round)\n" + StageFixture.files["src/cart.ts"]!)
            seq += 1
            try agentWrites(rig, seq, "w1:p2", test, "// fixer \(round)\n" + StageFixture.files["tests/cart.test.ts"]!)
            let until = Date().addingTimeInterval(0.8)
            while Date() < until {
                rig.turn(0.05)
                if let front = rig.bench.active, front == cart || front == test, rig.bench.unseen[front == cart ? test : cart] != nil { marked = true }
                if rig.bench.active != last {
                    last = rig.bench.active
                    fronts.append(((last.map { ($0 as NSString).lastPathComponent }) ?? "none", Date().timeIntervalSince(began)))
                }
            }
        }
        story.note("the front went: " + fronts.map { "\($0.0) at \(String(format: "%.1f", $0.1)) s" }.joined(separator: ", "))
        let gaps = zip(fronts.dropFirst(), fronts).map { $0.0.1 - $0.1.1 }
        story.expect(gaps.allSatisfy { $0 >= Stage.Motion.stay - 0.2 }, "the front never changed sooner than \(Stage.Motion.stay) s after the change before", actual: "\(gaps.map { String(format: "%.2f", $0) })")
        story.expect(fronts.count >= 3 && fronts.count <= 4, "in 8 s it changed three or four times, where it changed seven times before", actual: "\(fronts.count)")
        story.expect(fronts.allSatisfy { $0.0 != "README.md" && $0.0 != "none" }, "and it never went back to his file or to nothing in between", actual: "\(fronts.map(\.0))")
        story.expect(marked, "the file that waits shows its mark on its tab meanwhile")
        story.wait(for: "the page to have the newest text of the file in front", seconds: 5) { self.text(rig, rig.bench.active ?? "").contains("10") }
    }

    /// UX-9: between two files of one agent the editor does not flip back to his file.
    func testBetweenTwoFilesOfAnAgentThatStillWorksTheEditorDoesNotGoBackToHisFile() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let cart = root.appendingPathComponent("src/cart.ts").path, checkout = root.appendingPathComponent("src/api/checkout.ts").path
        let readme = root.appendingPathComponent("README.md").path
        rig.open("README.md")
        var working = true
        rig.bench.isWorking = { pane in pane == "w1:p5" && working }
        var fronts: [String] = []
        func watch(_ seconds: Double) {
            let until = Date().addingTimeInterval(seconds)
            while Date() < until {
                rig.turn(0.03)
                let now = rig.bench.active.map { ($0 as NSString).lastPathComponent } ?? "none"
                if fronts.last != now { fronts.append(now) }
            }
        }
        story.given("README.md open by him, and an agent in the middle of its turn")
        story.when("it writes cart.ts, and checkout.ts \(Stage.Motion.linger + 0.5) s later, after cart.ts's moment is over")
        try agentWrites(rig, 1, "w1:p5", cart, "// one\n" + StageFixture.files["src/cart.ts"]!)
        watch(Stage.Motion.linger + 0.5)
        try agentWrites(rig, 2, "w1:p5", checkout, "// two\n" + StageFixture.files["src/api/checkout.ts"]!)
        watch(1.5)
        story.expect(fronts.filter { $0 != "README.md" || fronts.first == $0 }.count == fronts.count && fronts.dropFirst().allSatisfy { $0 != "README.md" && $0 != "none" },
                     "the front went from his file to cart.ts and straight on to checkout.ts", actual: "\(fronts)")
        story.expect(rig.bench.active ?? "", checkout, "checkout.ts is in front")
        story.wait(for: "cart.ts to leave, now that another file is in front", seconds: Stage.Motion.linger + 2) { !self.isTab(rig, cart) }
        story.when("the agent's turn ends")
        working = false
        story.wait(for: "checkout.ts to leave a moment after", seconds: Stage.Motion.linger + 3) { !self.isTab(rig, checkout) }
        story.expect(rig.bench.active ?? "", readme, "and the editor is back on his file")
    }

    /// UX-7: an agent that removes or renames a file it opened leaves no question behind.
    func testAnAgentsTabGoesQuietlyWithItsFileAndFollowsARename() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let format = root.appendingPathComponent("src/format.ts").path, types = root.appendingPathComponent("src/types.ts").path
        let model = root.appendingPathComponent("src/model.ts").path, cart = root.appendingPathComponent("src/cart.ts").path
        rig.open("README.md")
        story.given("README.md open by him")
        story.when("an agent writes format.ts and then removes it")
        try agentWrites(rig, 1, "w1:p5", format, "export const money = (n: number) => `${n} EUR`;\n")
        story.wait(for: "format.ts to open in front", seconds: 5) { rig.bench.active == format && rig.bench.tabs.first { $0.id == format }?.body == .text }
        try FileManager.default.removeItem(atPath: format)
        story.wait(for: "its tab to go", seconds: 5) { !self.isTab(rig, format) }
        story.expect(rig.bench.conflicts[format] == nil, "no question is asked about a file he never touched", actual: "\(String(describing: rig.bench.conflicts[format]))")
        story.expect(rig.frames("choice").count, 0, "no bar is drawn")
        story.when("it writes types.ts and then renames it to model.ts")
        rig.turn(Stage.Motion.stay)
        let text = "export type Item = { name: string; price: number };\n"
        try agentWrites(rig, 2, "w1:p5", types, text)
        story.wait(for: "types.ts to open in front", seconds: 6) { rig.bench.active == types && rig.bench.tabs.first { $0.id == types }?.body == .text }
        try FileManager.default.moveItem(atPath: types, toPath: model)
        story.wait(for: "the tab to move to model.ts", seconds: 5) { self.isTab(rig, model) && !self.isTab(rig, types) }
        story.expect(rig.bench.active ?? "", model, "model.ts is in front in its place")
        story.expect(rig.bench.arrived.contains(model), "it is still the agent's tab, and leaves by itself")
        story.expect(rig.bench.conflicts.isEmpty, "and no question is asked", actual: "\(rig.bench.conflicts)")
        story.wait(for: "the page to show it", seconds: 5) { self.text(rig, model) == text }
        story.when("a tab he opened himself loses its file")
        rig.bench.open(cart, focus: false)
        story.wait(for: "cart.ts to be open", seconds: 5) { rig.bench.tabs.first { $0.id == cart }?.body == .text }
        try FileManager.default.removeItem(atPath: cart)
        story.wait(for: "the question about his own tab", seconds: 5) { rig.bench.conflicts[cart]?.gone == true }
        story.expect(rig.bench.tabs.first { $0.id == cart }?.gone, true, "his tab stays, is marked as gone (UX-26), and the bar asks what to do")
    }

    /// UX-16, UX-17, UX-6: one agent at work is taken to have written at once, and a
    /// checkout of many files is nobody's.
    func testTheOnlyAgentAtWorkIsNamedAtOnceAndManyFilesAtOnceAreNobodys() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let types = root.appendingPathComponent("src/types.ts").path
        rig.open("README.md")
        rig.bench.workers = { ["w1:p2"] }
        story.given("README.md open by him, one agent at work (desktop), and its report of an edit not there yet")
        let began = Date()
        try write(types, "export type Item = { name: string };\n")
        story.wait(for: "types.ts to open in front from the change on disk alone", seconds: 5) { rig.bench.active == types }
        story.note("in front \(Int(Date().timeIntervalSince(began) * 1000)) ms after the write, with no report")
        story.wait(for: "the page to have it", seconds: 5) { rig.bench.tabs.first { $0.id == types }?.body == .text }
        rig.turn(0.5)
        let flag = rig.ask(.state(id: types)).values["flag"] as? [String: Any]
        story.expect(flag?["name"] as? String, "desktop", "the change carries the agent's name at once")
        story.when("the report comes a moment later")
        rig.bench.heard([StageLiveTests.edited(1, "w1:p2", types)])
        story.expect(rig.bench.lastEdit["w1:p2"]?.path, types, "it confirms what was taken")
        story.when("twelve files change at once, as a checkout does")
        rig.bench.workers = { ["w1:p2"] }
        let tabs = rig.bench.tabs.count
        for index in 1...12 { try write(root.appendingPathComponent("docs/page\(index).md").path.replacingOccurrences(of: "docs/", with: "") , "page \(index)\n") }
        rig.turn(1.5)
        story.expect(rig.bench.tabs.count, tabs, "no tab opens")
        story.expect(rig.bench.unseen.filter { $0.key.hasSuffix(".md") && $0.key.contains("page") }.count, 0, "and no file is marked as written by an agent")
    }

    func testTheEditorGoesToTheLinesAsTheyLandAlsoInAFileThatWasClosedAgain() throws {
        let story = Story()
        let (rig, root) = try rig(story, ["src/long.ts": Self.long])
        defer { rig.close() }
        let longPath = root.appendingPathComponent("src/long.ts").path
        rig.open("README.md")
        story.given("long.ts with 240 lines, not open")
        story.when("an agent changes line 200 of it")
        var now = Self.long.replacingOccurrences(of: "export const value200 = 200;", with: "export const value200 = 201; // docs")
        try agentWrites(rig, 1, "w1:p5", longPath, now)
        story.wait(for: "long.ts to open by itself", seconds: 5) { rig.bench.active == longPath && rig.bench.tabs.first { $0.id == longPath }?.body == .text }
        story.note("its first write: what the file held before is not known and there is no commit to ask, so it opens at the top")
        story.wait(for: "the tab to leave again", seconds: 8) { !self.isTab(rig, longPath) }

        story.when("the agent adds three lines after line 120 of the file that is closed again")
        var lines = now.components(separatedBy: "\n")
        lines.insert(contentsOf: ["// one", "// two", "// three"], at: 120)
        now = lines.joined(separator: "\n")
        try agentWrites(rig, 2, "w1:p5", longPath, now)
        story.wait(for: "long.ts to open again", seconds: 5) { rig.bench.active == longPath && rig.bench.tabs.first { $0.id == longPath }?.body == .text }
        rig.turn(0.8)
        var seen = inView(rig, 122)
        story.expect(seen.0, "the added lines are in view: the editor went to where they landed", actual: seen.1)
        var state = rig.ask(.state())
        story.expect((state.values["flag"] as? [String: Any])?["name"] as? String ?? "", "docs", "with the flag of docs on them")
        story.expect(text(rig, longPath), now, "and the page has the file as it is on disk")
        let glide = state.values["glide"] as? [String: Any]
        story.expect((glide?["frames"] as? [Any])?.count ?? 0 > 2, "it went there over several frames, not in one jump", actual: "\((glide?["frames"] as? [Any])?.count ?? 0) frames")
        try rig.keep("arrival-3-gone-to-the-added-lines")

        story.when("the agent removes lines 31 to 40 while the file is open, with his cursor on line 123")
        _ = rig.ask(.select(startLine: 123, startColumn: 4, endLine: 123, endColumn: 9))
        lines.removeSubrange(30..<40)
        now = lines.joined(separator: "\n")
        try agentWrites(rig, 3, "w1:p5", longPath, now)
        story.wait(for: "the removal to be in the page", seconds: 5) { self.text(rig, longPath) == now }
        rig.turn(0.8)
        seen = inView(rig, 31)
        story.expect(seen.0, "the place where the lines were is in view", actual: seen.1)
        state = rig.ask(.state())
        story.expect(state.values["selection"] as? [Int] ?? [], [113, 4, 113, 9], "his selection is on the same text as before, ten lines up: following never moves it")

        story.when("he turns the wheel, and a moment later the agent changes line 180")
        rig.script("document.getElementById('stage').dispatchEvent(new WheelEvent('wheel', {deltaY: 30, bubbles: true})); 0")
        rig.turn(Stage.Motion.rest + 0.2)
        lines[179] = "// changed far below"
        now = lines.joined(separator: "\n")
        try agentWrites(rig, 4, "w1:p5", longPath, now)
        story.wait(for: "the change to be in the page", seconds: 5) { self.text(rig, longPath) == now }
        rig.turn(0.8)
        seen = inView(rig, 180)
        story.expect(seen.0, "the editor goes there, though he scrolled before and asked for nothing", actual: seen.1)
        story.expect(rig.bench.followPaused, false, "following was never paused")
    }

    func testTheFirstWriteToAFileOfARepositoryLandsOnWhatIsNewSinceTheLastCommit() throws {
        let story = Story()
        let (rig, root) = try rig(story, ["src/long.ts": Self.long], git: true)
        defer { rig.close() }
        let longPath = root.appendingPathComponent("src/long.ts").path
        story.expect(FileIndex.committed(longPath) ?? "", Self.long, "git gives the text of the last commit")
        story.given("a repository with long.ts committed, the file never opened and never written while the app ran")
        story.when("an agent changes line 190")
        let now = Self.long.replacingOccurrences(of: "export const value190 = 190;", with: "export const value190 = 0; // changed")
        try agentWrites(rig, 1, "w1:p5", longPath, now)
        story.wait(for: "long.ts to open by itself", seconds: 5) { rig.bench.active == longPath && rig.bench.tabs.first { $0.id == longPath }?.body == .text }
        story.wait(for: "the page to have the new text", seconds: 5) { self.text(rig, longPath) == now }
        rig.turn(0.8)
        let seen = inView(rig, 190)
        story.expect(seen.0, "line 190 is in view", actual: seen.1)
        story.expect((rig.ask(.state()).values["decorations"] as? [Any])?.isEmpty == false, "and the changed line is marked")
    }

    /// What Jayce saw on switch 9: an agent that works for another orchestrator edits
    /// six files of the project, some seconds apart and some at once.
    func testSixEditsOfAnAgentFromOutsideTheProjectEachComeToTheFrontAndAreFollowed() throws {
        let story = Story()
        let notes = (1...120).map { "note \($0)" }.joined(separator: "\n") + "\n"
        let (rig, root) = try rig(story, ["notes.md": notes])
        defer { rig.close() }
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        let cart = path("src/cart.ts"), notesPath = path("notes.md"), format = path("src/format.ts"), checkout = path("src/checkout.ts"), readme = path("README.md")
        let pane = "w2:p1"
        story.expect(rig.model.store.rows.contains { $0.id == pane }, false, "the pane \(pane) is no agent of this window: it works for another orchestrator")
        story.given("notes.md open by him, 120 lines, and he touches nothing")
        rig.open("notes.md")
        var seq: UInt64 = 0
        /// One edit, and what must hold a moment after it.
        func edit(_ step: String, _ file: String, _ text: String, line: Int?) throws {
            seq += 1
            story.when(step)
            let began = Date()
            try agentWrites(rig, seq, pane, file, text)
            story.wait(for: "\((file as NSString).lastPathComponent) to be in front", seconds: Stage.Motion.stay + 3) {
                rig.bench.active == file && rig.bench.tabs.first { $0.id == file }?.body == .text
            }
            story.note(String(format: "in front %.0f ms after the write", Date().timeIntervalSince(began) * 1000))
            story.wait(for: "the page to show it with the text on disk", seconds: 5) { rig.ask(.state()).string("active") == file && self.text(rig, file) == text }
            if let line {
                rig.turn(0.6)
                let seen = inView(rig, line)
                story.expect(seen.0, "line \(line), where the change is, is in view", actual: seen.1)
            }
        }
        var lines = notes.components(separatedBy: "\n")
        try edit("1. it writes the whole body of src/cart.ts", cart, "export const total = (items) => items.reduce((sum, it) => sum + it.price * it.qty, 0);\n", line: nil)
        rig.turn(2.0)
        lines.replaceSubrange(98..<104, with: ["note 99, rewritten", "and one more line"])
        try edit("2. two seconds later it removes and adds around line 99 of notes.md", notesPath, lines.joined(separator: "\n"), line: 99)
        rig.turn(2.0)
        try edit("3. two seconds later it changes line 1 of src/format.ts", format, "export const money = (n: number) => `${n.toFixed(2)} EUR`;\n", line: 1)
        rig.turn(1.0)
        lines.removeSubrange(2..<5)
        try edit("4. a second later it removes lines 3 to 5 of notes.md, back at the top", notesPath, lines.joined(separator: "\n"), line: 3)
        try edit("5. at once it writes the new file src/checkout.ts", checkout, "export const checkout = () => fetch(\"/pay\");\n", line: 1)
        try edit("6. at once it appends a section to README.md", readme, StageFixture.files["README.md"]! + "\n## More\n\nA new section.\n", line: 6)
        story.expect(rig.bench.followPaused, false, "following was on all the time")
        story.expect(isTab(rig, notesPath), "his own tab, notes.md, is still there")
    }

    /// UX-2, UX-25, UX-28, UX-29: many tabs never hide the one in front, folders that
    /// following opened close again, a picture is shown and Latin 1 text can be read.
    func testManyTabsKeepTheShownOneWholeAndOddFilesAreShown() throws {
        let story = Story()
        var files: [String: String] = [:]
        for index in 1...9 { files["lib/deep/part\(index).ts"] = "export const part\(index) = \(index);\n" }
        let (rig, root) = try rig(story, files)
        defer { rig.close() }
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        rig.open("README.md")
        story.given("README.md open by him, the folder lib closed in the tree")
        story.expect(rig.bench.tree.open.contains(path("lib")), false, "lib is closed")
        story.when("an agent writes lib/deep/part1.ts")
        try agentWrites(rig, 1, "w1:p5", path("lib/deep/part1.ts"), "export const part1 = 10;\n")
        story.wait(for: "it to be in front", seconds: 5) { rig.bench.active == path("lib/deep/part1.ts") }
        story.expect(rig.bench.tree.open.contains(path("lib/deep")), true, "the tree opens lib and lib/deep to show where it is")
        story.wait(for: "its tab to leave", seconds: Stage.Motion.linger + 3) { !self.isTab(rig, path("lib/deep/part1.ts")) }
        story.expect(rig.bench.tree.open.contains(path("lib")), false, "and closes them again when the tab has gone: his own layout of the tree is back (UX-25)")

        story.when("he opens nine files, more than the tab bar has room for")
        for index in 1...9 { rig.open("lib/deep/part\(index).ts") }
        rig.bench.select(path("lib/deep/part9.ts"), focus: false)
        rig.turn(0.6)
        story.expect(rig.frames("tabs-more").count, 1, "the row of tabs says that it goes on (its edges fade)")
        let follow = try XCTUnwrap(rig.frames("follow").first), changes = try XCTUnwrap(rig.frames("changes").first)
        let room = try XCTUnwrap(rig.frames("tabs-more").first)
        story.expect(room.maxX <= changes.minX + 0.5 && changes.maxX <= follow.minX + 0.5, "the tabs end where the Changes and Following controls begin: nothing lies under them", actual: "tabs to \(room.maxX), changes \(changes.minX) to \(changes.maxX), following from \(follow.minX)")
        // Where a tab stands inside a scrolled row is not told to a test window, so the
        // shown tab is proven by pictures: one of the first, one of the last.
        for name in ["part9.ts", "part1.ts"] {
            rig.bench.select(path("lib/deep/" + name), focus: false)
            rig.turn(0.6)
            try rig.keep("tabs-many-" + name.replacingOccurrences(of: ".ts", with: ""))
        }

        story.when("he opens a picture and a text in Latin 1")
        let png = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 24, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path("logo.png")))
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x6E, 0x61, 0xEF, 0x76, 0x65, 0x0A]).write(to: URL(fileURLWithPath: path("latin1.txt")))
        rig.bench.open(path("logo.png"), focus: false)
        story.wait(for: "the picture to be shown", seconds: 5) { rig.turn(0.1); return rig.frames("picture").count == 1 }
        story.expect(rig.bench.activeTab?.body, .image, "logo.png is shown as a picture (UX-28)")
        rig.bench.open(path("latin1.txt"), focus: false)
        story.wait(for: "the Latin 1 text to be in the page", seconds: 5) { rig.bench.activeTab?.encoding != nil && self.text(rig, self.pathOf(root, "latin1.txt")) == "caf\u{E9}\nna\u{EF}ve\n" }
        story.expect(rig.bench.activeTab?.encoding, "Windows Latin 1", "latin1.txt is read as Latin 1 text (UX-29)")
        rig.turn(0.4)
        story.expect(rig.frames("said").count, 1, "a line says that it is shown read only")
        _ = rig.ask(.focus)
        _ = rig.ask(.type("x"))
        rig.turn(0.3)
        story.expect(text(rig, path("latin1.txt")), "caf\u{E9}\nna\u{EF}ve\n", "typing changes nothing in it")
        story.expect(try Data(contentsOf: URL(fileURLWithPath: path("latin1.txt"))).count, 11, "and its bytes on disk are untouched")
    }

    private func pathOf(_ root: URL, _ name: String) -> String { root.appendingPathComponent(name).path }

    func testWithFollowingSwitchedOffNothingOpensByItself() throws {
        let story = Story()
        let (rig, root) = try rig(story)
        defer { rig.close() }
        let types = root.appendingPathComponent("src/types.ts").path
        rig.open("README.md")
        rig.bench.toggleFollow()
        story.given("following switched off with the eye")
        try agentWrites(rig, 1, "w1:p5", types, "export type Item = { name: string };\n")
        story.wait(for: "the write to be marked", seconds: 5) { rig.bench.unseen[types] != nil }
        rig.turn(0.5)
        story.expect(!isTab(rig, types), "no tab opens: the eye is his switch for all of it")
    }
}
