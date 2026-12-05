import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Pictures of every region and state of the stage, light and dark. They are kept in
/// the folder of the run (`ORCHESTRATOR_RT_TEST_RUN`), and each is checked not to be blank.
@MainActor
final class StageShotsTests: XCTestCase {
    func shoot(_ name: String, story: Story, size: NSSize = NSSize(width: 1440, height: 900), rows: [AgentRow]? = nil,
               conversation: Conversation? = nil, state: AgentState = .working, page: Bool = true,
               project: URL? = nil, _ arrange: (StageRig) throws -> Void) throws {
        let rows = rows ?? CrewShotsTests.rows(), conversation = conversation ?? CrewShotsTests.conversation()
        for dark in [false, true] {
            let root = try project ?? StageFixture.make()
            story.given("the project \(root.lastPathComponent) in a \(Int(size.width)) by \(Int(size.height)) window, \(dark ? "dark" : "light"), \(rows.count) agents")
            let rig = StageRig(story, project: root, size: size, dark: dark, rows: rows, conversation: conversation, state: state, page: page)
            defer { rig.close() }
            if page { rig.ready() }
            try arrange(rig)
            rig.turn(0.3)
            let image = rig.picture()
            let colors = Set(stride(from: 0, to: image.pixelsHigh, by: 31).flatMap { y in
                stride(from: 0, to: image.pixelsWide, by: 37).map { image.colorAt(x: $0, y: y)?.description ?? "" }
            })
            story.expect(colors.count > 8, "the picture \(name) shows more than a ground", actual: "\(colors.count) colors")
            try rig.keep("\(name)-\(dark ? "dark" : "light")")
        }
    }

    func testAFileOpenWithTheAgentsAndTheConversationInTheRail() throws {
        let story = Story()
        try shoot("stage-1-file-open", story: story) { rig in
            story.when("src/cart.ts is opened")
            rig.open("src/cart.ts")
            rig.open("src/api/checkout.ts")
            rig.bench.select(rig.bench.project.root.appendingPathComponent("src/cart.ts").path, focus: false)
            let state = rig.ask(.state())
            story.expect(state.string("language") ?? "", "typescript", "the page shows cart.ts as TypeScript")
        }
    }

    func testAnEmptyProjectSaysSoInTheTreeAndTheEditor() throws {
        let story = Story()
        let empty = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stage-empty-\(UUID().uuidString.prefix(6))/nothing-yet")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try shoot("stage-2-empty-project", story: story, rows: [], conversation: Conversation(), state: .idle, project: empty) { rig in
            story.then("the tree says the folder is empty and the editor says how to open a file")
            rig.turn(0.4)
            story.expect(rig.frames("tree-word").count, 1, "the tree shows one word for an empty folder")
            story.expect(rig.frames("editor-word").count, 1, "the editor shows one word where no file is open")
        }
    }

    func testTwoAgentsWritingAtOnceWithTheirMarksAndTheOneInFrontFlagged() throws {
        let story = Story()
        try shoot("stage-3-two-agents-writing", story: story) { rig in
            let root = rig.bench.project.root
            let cart = root.appendingPathComponent("src/cart.ts").path, checkout = root.appendingPathComponent("src/api/checkout.ts").path
            rig.turn(0.6)
            rig.open("src/api/checkout.ts")
            rig.open("src/cart.ts")
            _ = rig.ask(.follow(false))
            rig.bench.toggleFollow()
            story.when("desktop writes cart.ts, which is in front, and docs writes checkout.ts and README.md")
            rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", cart), StageLiveTests.edited(2, "w1:p5", checkout), StageLiveTests.edited(3, "w1:p5", root.appendingPathComponent("README.md").path)])
            let before = try String(contentsOfFile: cart, encoding: .utf8)
            try Data(before.replacingOccurrences(of: "  return subtotal(items);\n", with: "  const sub = subtotal(items);\n  return sub + tax(sub);\n").utf8).write(to: URL(fileURLWithPath: cart))
            try Data((try String(contentsOfFile: checkout, encoding: .utf8) + "// guarded\n").utf8).write(to: URL(fileURLWithPath: checkout))
            try Data("# checkout-web\n\nNow with tax.\n".utf8).write(to: root.appendingPathComponent("README.md"))
            story.wait(for: "all three changes to be seen", seconds: 5) { rig.bench.unseen.count == 2 && rig.bench.lastEdit.count == 2 }
            rig.turn(0.4)
            story.expect(rig.bench.lastEdit.keys.sorted(), ["w1:p2", "w1:p5"], "both agents have a file they are in")
        }
    }

    func testAChangeThatWaitsForHimShowsItsBar() throws {
        let story = Story()
        try shoot("stage-4-change-waits", story: story) { rig in
            let path = rig.bench.project.root.appendingPathComponent("src/types.ts").path
            rig.turn(0.6)
            rig.open("src/types.ts")
            _ = rig.ask(.focus)
            _ = rig.ask(.type("// mine "))
            story.wait(for: "his typing to be known", seconds: 3) { rig.bench.conflicts[path]?.dirty == true }
            rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path)])
            try Data("export type Item = { name: string };\n".utf8).write(to: URL(fileURLWithPath: path))
            story.wait(for: "the bar", seconds: 5) { rig.bench.conflicts[path]?.asks == true }
            story.expect(rig.frames("choice").count <= 1, "there is one bar at most", actual: "\(rig.frames("choice").count)")
        }
    }

    func testEveryStateThatIsNoFileIsSaidInWordsAndNeverABlankArea() throws {
        let story = Story()
        let root = try StageFixture.make(["logo.png": "\u{0}\u{1}binary", "huge.txt": String(repeating: "x", count: FileText.most + 10)])
        try shoot("stage-5-file-that-is-no-text", story: story, page: false, project: root) { rig in
            rig.bench.open(root.appendingPathComponent("logo.png").path, focus: false)
            story.wait(for: "the file to be looked at", seconds: 5) { rig.bench.activeTab?.body != .loading }
            rig.turn(0.2)
            story.expect(rig.frames("editor-word").count, 1, "the editor says in words why the file is not shown")
        }
        try shoot("stage-6-file-too-large", story: story, page: false, project: root) { rig in
            rig.bench.open(root.appendingPathComponent("huge.txt").path, focus: false)
            story.wait(for: "the file to be looked at", seconds: 5) { rig.bench.activeTab?.body != .loading }
            rig.turn(0.2)
            story.expect(rig.bench.activeTab?.body, .refused("This file has 2.1 MB, more than the editor opens."), "the tab says that the file is too large, with its size")
        }
        try shoot("stage-7-editor-could-not-load", story: story, page: false, project: root) { rig in
            rig.bench.show(tabs: [StageTab(id: root.appendingPathComponent("README.md").path, name: "README.md", body: .text)], active: root.appendingPathComponent("README.md").path, editor: .failed("The editor could not be loaded."))
            rig.turn(0.2)
            story.expect(rig.frames("editor-word").count, 1, "the editor says that it could not be loaded, with a way to try again")
        }
        try shoot("stage-8-no-agents-yet", story: story, rows: [], conversation: Conversation(), state: .idle, page: false, project: root) { rig in
            rig.turn(0.2)
            story.expect(rig.frames("agents-word").count, 1, "the rail says that there are no agents yet")
        }
    }

    func testANarrowWindowTheQuickOpenAndTheRailHidden() throws {
        let story = Story()
        try shoot("stage-9-narrow", story: story, size: NSSize(width: 820, height: 700)) { rig in
            rig.open("src/cart.ts")
            story.expect(rig.frames("tree").first?.width ?? -1, 0, "under 900 points the tree gives its room to the editor")
        }
        try shoot("stage-10-smallest", story: story, size: NSSize(width: 640, height: 400)) { rig in
            rig.open("src/cart.ts")
        }
        try shoot("stage-11-quick-open", story: story) { rig in
            rig.open("src/cart.ts")
            rig.bench.showQuickOpen()
            story.wait(for: "the files of the project to be read", seconds: 5) { !rig.bench.index.isEmpty }
            rig.turn(0.4)
            story.expect(rig.bench.index.contains("src/api/checkout.ts"), "quick open knows the files of the project", actual: "\(rig.bench.index)")
        }
        try shoot("stage-13-find-in-files", story: story) { rig in
            rig.open("src/cart.ts")
            rig.bench.showSearch()
            story.wait(for: "the files of the project to be read", seconds: 5) { !rig.bench.index.isEmpty }
            rig.bench.search("total")
            story.wait(for: "the lines that have the text", seconds: 10) { !rig.bench.hits.isEmpty }
            rig.turn(0.4)
            story.expect(rig.frames("search").count, 1, "find in files is drawn over the stage")
        }
        try shoot("stage-12-rail-hidden", story: story) { rig in
            rig.open("src/cart.ts")
            rig.bench.railShown = false
            rig.turn(0.5)
        }
    }
}
