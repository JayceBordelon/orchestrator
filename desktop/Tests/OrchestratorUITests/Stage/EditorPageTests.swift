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
        rig.run(0.5)
        story.note("visibility \(rig.script("document.visibilityState") ?? "?"), view lines \(rig.script("document.querySelectorAll('.view-line').length") ?? "?"), stage \(rig.script("JSON.stringify(document.getElementById('stage').getBoundingClientRect())") ?? "?")")
        rig.script("window.__frames = 0; (function f(){ window.__frames++; requestAnimationFrame(f); })()")
        rig.run(0.5)
        story.note("frames in half a second: \(rig.script("window.__frames") ?? "?")")
        rig.picture("page-first-file-light")
    }
}
