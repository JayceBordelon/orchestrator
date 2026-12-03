import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The editor page itself, headless: Monaco in a web view, driven through the bridge.
@MainActor
final class EditorPageTests: XCTestCase {
    static let swift = (0..<200).map { "let value\($0) = \($0) // line \($0 + 1)" }.joined(separator: "\n") + "\n"

    func testThePageLoadsMonacoFromTheAppsOwnFilesAndSaysItIsReady() throws {
        let story = Story()
        story.given("a new editor bridge in a window nobody sees")
        let rig = EditorRig(story)
        defer { rig.close() }
        story.when("the page has loaded")
        rig.ready()
        story.then("it took no refused message and logged no error")
        story.expect(rig.refusals, [], "no message of the page is refused while it starts")
        story.expect(rig.logs.filter { $0.contains("error") || $0.contains("not") }, [], "the page logs no error while it starts")
        story.when("a file of 200 lines is opened")
        let opened = rig.send(.open(id: "/p/a.swift", path: "/p/a.swift", text: Self.swift))
        story.expect(opened.ok, "the page takes the file", actual: "\(opened.values)")
        let state = rig.state()
        story.expect(state.string("text") ?? "", Self.swift, "the page holds exactly the text it was given")
        story.expect(state.string("language") ?? "", "swift", "the language is found from the file's name")
        story.expect(state.bool("dirty") ?? true, false, "a file that was just opened is clean")
        story.expect(state.int("lines") ?? 0, 201, "200 lines and the empty one after the last line end")
        rig.run(0.3)
        rig.picture("page-first-file-light")
    }

    func testEveryColorMonacoDrawsWithComesFromTheAppsTheme() throws {
        let story = Story()
        for dark in [false, true] {
            story.given("the page in a \(dark ? "dark" : "light") window")
            let rig = EditorRig(story, dark: dark)
            defer { rig.close() }
            rig.ready()
            rig.send(.open(id: "/p/a.swift", path: "/p/a.swift", text: Self.swift))
            story.when("the page is asked for every color Monaco knows and which of them the theme did not name")
            let reply = rig.send(.colors)
            let ids = reply.values["ids"] as? [String] ?? []
            let missing = (reply.values["missing"] as? [String] ?? []).sorted()
            let drawn = reply.values["drawn"] as? [String: String] ?? [:]
            story.note("Monaco knows \(ids.count) colors, the theme names \(reply.int("given") ?? 0)")
            story.expect(ids.count > 300, "Monaco's own list of colors was read (it has several hundred)", actual: "\(ids.count) colors")
            story.expect(missing, [], "no color is left to Monaco's own default, \(dark ? "dark" : "light")")
            let ink = Stage.ink(dark: dark)
            story.expect(drawn["editor.background"]?.lowercased() ?? "", EditorLook.hex(ink.ground).lowercased(), "the editor's ground is the stage's ground, so there is no seam")
            story.expect(drawn["editor.foreground"]?.lowercased() ?? "", EditorLook.hex(ink.text).lowercased(), "the editor's text is the app's text")
            story.expect(drawn["editorCursor.foreground"]?.lowercased() ?? "", EditorLook.hex(ink.accent).lowercased(), "the cursor is the one accent")
            // Every color is one of the app's inks, with some share of it showing.
            let inks = Set([ink.ground, ink.chrome, ink.text, ink.muted, ink.accent, ink.gold, ink.warm, ink.bad, ink.ok].map { Int($0) })
            // Monaco says a color as #rrggbb, or as rgba(r, g, b, a) where it is not solid.
            func tone(_ color: String) -> Int? {
                if color.hasPrefix("#") { return Int(color.dropFirst().prefix(6), radix: 16) }
                let parts = color.drop { $0 != "(" }.dropFirst().split(separator: ",").prefix(3).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                return parts.count == 3 ? parts[0] << 16 | parts[1] << 8 | parts[2] : nil
            }
            let foreign = drawn.filter { tone($0.value).map { !inks.contains($0) } ?? true }.map { "\($0.key)=\($0.value)" }.sorted()
            story.expect(foreign, [], "every color Monaco draws with is one of the app's inks")
            story.when("the page's own ground is looked at")
            let ground = rig.script("getComputedStyle(document.body).backgroundColor") as? String ?? ""
            story.expect(ground, "rgba(0, 0, 0, 0)", "the page itself is clear, so no white or black shows before or around Monaco")
            rig.run(0.2)
            rig.picture("page-theme-\(dark ? "dark" : "light")")
        }
    }

    func testEachFileKeepsItsOwnPlaceWhenTabsAreSwitched() throws {
        let story = Story()
        let rig = EditorRig(story)
        defer { rig.close() }
        rig.ready()
        story.given("two files open, the first scrolled to line 120 with a selection")
        rig.send(.open(id: "/p/a.swift", path: "/p/a.swift", text: Self.swift))
        rig.send(.open(id: "/p/b.json", path: "/p/b.json", text: "{\n  \"a\": 1\n}\n", show: false))
        rig.send(.show(id: "/p/a.swift", line: 120))
        rig.send(.select(startLine: 120, startColumn: 5, endLine: 121, endColumn: 3))
        rig.run(0.4)
        let before = rig.state()
        story.note("before: scroll top \(before.double("scrollTop") ?? -1), selection \(before.values["selection"] ?? "none")")
        story.expect((before.double("scrollTop") ?? 0) > 0, "the first file is scrolled down", actual: "scroll top \(before.double("scrollTop") ?? -1)")
        story.when("the second file is shown, then the first again")
        rig.send(.show(id: "/p/b.json"))
        let other = rig.state()
        story.expect(other.string("active") ?? "", "/p/b.json", "the second file is the one shown")
        story.expect(other.string("language") ?? "", "json", "it has its own language")
        story.expect(other.double("scrollTop") ?? -1, 0, "it is at its own top")
        rig.send(.show(id: "/p/a.swift"))
        rig.run(0.2)
        let after = rig.state()
        story.expect(after.double("scrollTop") ?? -1, before.double("scrollTop") ?? -2, "the first file is where it was scrolled to")
        story.expect(after.values["selection"] as? [Int] ?? [], before.values["selection"] as? [Int] ?? [-1], "and has the selection it had")
        story.when("the first file is closed")
        rig.send(.close(id: "/p/a.swift"))
        let closed = rig.state("/p/b.json")
        story.expect((closed.values["open"] as? [String] ?? []), ["/p/b.json"], "only the second file is left in the page")
        story.expect(rig.send(.show(id: "/p/a.swift")).reason ?? "", "closed", "showing the closed file is refused as closed")
    }

    func testAMessageThePageDoesNotKnowOrOfAnotherVersionDoesNothing() throws {
        let story = Story()
        let rig = EditorRig(story)
        defer { rig.close() }
        rig.ready()
        rig.send(.open(id: "/p/a.swift", path: "/p/a.swift", text: "let a = 1\n"))
        let before = rig.state().string("text") ?? ""
        story.given("a page with one file")
        story.when("it is sent a message of a kind it does not know")
        let unknown = rig.script("JSON.stringify(window.orchestratorEditor.receive({v: 1, type: 'eval', source: 'document.title = 1'}))") as? String ?? ""
        story.expect(unknown, #"{"ok":false,"reason":"unknown"}"#, "it answers that it does not know it")
        story.when("it is sent a message of version 2, and one without a version")
        let newer = rig.script("JSON.stringify(window.orchestratorEditor.receive({v: 2, type: 'close', id: '/p/a.swift'}))") as? String ?? ""
        let none = rig.script("JSON.stringify(window.orchestratorEditor.receive({type: 'close', id: '/p/a.swift'}))") as? String ?? ""
        story.expect(newer, #"{"ok":false,"reason":"version"}"#, "version 2 is refused")
        story.expect(none, #"{"ok":false,"reason":"version"}"#, "no version is refused")
        rig.run(0.1)
        story.expect(rig.logs.filter { $0.contains("was refused") }.count, 2, "each refusal is logged with its reason")
        story.expect(rig.logs.first { $0.contains("was refused") } ?? "", "a message of version 2 was refused, this page speaks 1", "the log names both versions")
        story.expect(rig.state().string("text") ?? "", before, "the file is as it was: nothing was closed or changed")
    }

    func testAFilesTextIsShownAsTextAndNeverRunsAsAPage() throws {
        let story = Story()
        let rig = EditorRig(story)
        defer { rig.close() }
        rig.ready()
        let hostile = "<script>window.__ran = 1</script>\n<img src=x onerror=\"window.__ran = 2\">\n<iframe src=\"https://example.invalid\"></iframe>\n"
        story.given("a file whose text is a script tag, an image with an error handler and a frame")
        rig.send(.open(id: "/p/evil.html", path: "/p/evil.html", text: hostile))
        rig.run(0.5)
        story.then("nothing of it became part of the page")
        story.expect(rig.script("String(window.__ran)") as? String ?? "", "undefined", "no script of the file ran")
        story.expect(rig.script("document.querySelectorAll('iframe, img[src=x], script:not([src])').length") as? Int ?? -1, 0, "the page has no frame, image or inline script from the file")
        story.expect(rig.state().string("text") ?? "", hostile, "the text is in the editor exactly as it is in the file")
        story.when("an agent's change takes those lines out, with the fading of what went")
        rig.send(.apply(id: "/p/evil.html", edits: [LineEdit(start: 0, remove: 2, lines: ["<b>bold</b>"])], base: 4, agent: "<img src=x onerror=\"window.__ran = 3\">", animate: true))
        rig.run(0.5)
        story.expect(rig.script("String(window.__ran)") as? String ?? "", "undefined", "neither the lines that went nor the agent's name ran as a page")
        story.expect(rig.script("document.querySelectorAll('#over b, #over img, #flag img').length") as? Int ?? -1, 0, "what fades out and the flag hold text, not elements")
    }

    func testAFileOfFiveThousandLinesOpensUnderFiftyMillisecondsAndFiftyThousandUnderOneHundredFifty() throws {
        let story = Story()
        let rig = EditorRig(story)
        defer { rig.close() }
        rig.ready()
        func text(_ lines: Int) -> String { (0..<lines).map { "    func method\($0)(value: Int) -> Int { return value * \($0) + offset } // line \($0 + 1)" }.joined(separator: "\n") + "\n" }
        // Once before it counts, so the language is loaded as it is for the second file of a kind.
        rig.send(.open(id: "/p/warm.swift", path: "/p/warm.swift", text: text(10)))
        rig.run(0.3)
        for (lines, budget) in [(5_000, 50.0), (50_000, 150.0)] {
            let body = text(lines)
            story.given("a Swift file of \(lines) lines, \(body.utf8.count / 1024) KB")
            var times: [Double] = []
            for round in 0..<5 {
                let id = "/p/big\(lines)-\(round).swift"
                let began = CACurrentMediaTime()
                let reply = rig.send(.open(id: id, path: id, text: body))
                let whole = (CACurrentMediaTime() - began) * 1000
                times.append(whole)
                story.note("round \(round + 1): \(String(format: "%.1f", whole)) ms from the app's call to the page's answer, \(String(format: "%.1f", reply.double("ms") ?? -1)) ms inside the page")
                rig.send(.close(id: id))
            }
            let worst = times.max() ?? 0, median = times.sorted()[times.count / 2]
            story.note("\(lines) lines: median \(String(format: "%.1f", median)) ms, worst \(String(format: "%.1f", worst)) ms, budget \(Int(budget)) ms")
            Budgets.record("open \(lines) lines, worst of 5 (ms)", worst, budget: budget)
            story.expect(worst < budget, "opening \(lines) lines takes under \(Int(budget)) ms, the worst of 5 rounds", actual: "\(worst) ms")
        }
    }
}
