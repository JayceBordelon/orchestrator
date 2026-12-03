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
}
