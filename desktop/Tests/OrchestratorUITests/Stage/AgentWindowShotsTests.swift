import AppKit
import OrchestratorTestSupport
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// An agent's window as it is drawn: the tree, the editor and its panes, in both looks.
@MainActor
final class AgentWindowShotsTests: XCTestCase {
    override func tearDown() async throws {
        AgentPaneKind.allCases.forEach(AgentPanes.forget)
    }

    private func rig(_ story: Story, dark: Bool, size: NSSize = NSSize(width: 1440, height: 900)) throws -> StageRig {
        let root = try StageFixture.make([".git/HEAD": "ref: refs/heads/tax-rate\n"])
        let rig = StageRig(story, project: root, size: size, dark: dark, rows: CrewShotsTests.rows(), state: .working, agent: "w1:p2")
        rig.ready()
        return rig
    }

    func testAnAgentsWindowShowsItsNameItsBranchItsFilesAndItsPanes() throws {
        let story = Story()
        for dark in [false, true] {
            story.given("the window of the agent desktop on a checkout at branch tax-rate, \(dark ? "dark" : "light"), no pane registered yet")
            let rig = try rig(story, dark: dark)
            defer { rig.close() }
            let site = try XCTUnwrap(rig.site)
            story.expect(site.title, "desktop · tax-rate", "the window is called by the agent and its branch")
            rig.open("src/cart.ts")
            story.when("desktop writes src/cart.ts")
            let cart = rig.bench.project.root.appendingPathComponent("src/cart.ts").path
            rig.agents?.heard([StageLiveTests.edited(1, "w1:p2", cart)])
            let before = try String(contentsOfFile: cart, encoding: .utf8)
            try Data(before.replacingOccurrences(of: "  return subtotal(items);\n", with: "  const sub = subtotal(items);\n  return sub * (1 + TAX_RATE);\n").utf8).write(to: URL(fileURLWithPath: cart))
            story.wait(for: "the change to be told to the panes", seconds: 5) { site.context.changes.contains { $0.path == cart } }
            rig.turn(0.5)
            story.expect(rig.frames("tree").count, 1, "the tree is there")
            story.expect(rig.frames("editor").count, 1, "the editor is there")
            story.expect(rig.frames("panes").count, 1, "the panes are there in the place of the rail")
            story.expect(rig.frames("rail").first.map { $0.width > 300 } ?? false, true, "and have room beside the editor")
            let editor = rig.frames("editor").first ?? .zero
            story.expect(editor.width >= (1440 * Stage.editorShare).rounded() - 1, "the editor keeps its share of the window", actual: "\(editor.width)")
            try rig.keep("agent-window-1-plain-\(dark ? "dark" : "light")")
        }
    }

    func testAChangeBringsThePaneThatClaimsItAndHisChoiceIsKeptForAMoment() throws {
        let story = Story()
        story.given("a Preview pane that claims .tsx files and a Tests pane that claims the rest")
        AgentPanes.register(AgentPane(.preview, claims: { change, _ in change.path.hasSuffix(".tsx") }) { context in StandIn(words: "the app, running", context: context) })
        AgentPanes.register(AgentPane(.tests, claims: { change, _ in change.path.hasSuffix(".ts") }) { context in StandIn(words: "the tests of the change", context: context) })
        AgentPanes.register(AgentPane(.progress) { context in StandIn(words: "how far it is", context: context) })
        let rig = try rig(story, dark: false, size: NSSize(width: 1280, height: 800))
        defer { rig.close() }
        let site = try XCTUnwrap(rig.site), root = rig.bench.project.root
        story.expect(site.context.front, .progress, "Progress is in front at first")
        func write(_ seq: UInt64, _ name: String, _ text: String) throws {
            let path = root.appendingPathComponent(name).path
            rig.agents?.heard([StageLiveTests.edited(seq, "w1:p2", path)])
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            story.wait(for: "\(name) to be told to the panes", seconds: 5) { site.context.changes.contains { $0.path == path } }
        }
        story.when("the agent writes a backend file, src/api/checkout.ts")
        try write(1, "src/api/checkout.ts", "export const checkout = 1;\n")
        story.expect(site.context.front, .tests, "Tests comes to the front")
        site.context.say(AgentPaneState(words: "2 failing", tone: .bad), for: .tests)
        story.when("it makes a frontend file, src/ui/Cart.tsx")
        try write(2, "src/ui/Cart.tsx", "export const Cart = () => <div>cart</div>;\n")
        story.expect(site.context.front, .preview, "Preview comes to the front")
        story.expect(site.context.changes.last?.kind, .made, "and the panes are told that the file is new")
        rig.turn(0.4)
        try rig.keep("agent-window-2-preview-in-front")
        story.when("he chooses Progress himself and the agent writes a backend file a moment later")
        site.context.choose(.progress)
        try write(3, "src/types.ts", "export type Item = { name: string };\n")
        story.expect(site.context.front, .progress, "his pane stays in front")
        story.expect(site.context.mayBring(now: Date().addingTimeInterval(Stage.Motion.hands + 1)), true, "and after the rest of a hand's time the panes may come forward again")
        rig.turn(0.3)
        try rig.keep("agent-window-3-his-choice-kept")
    }

    private struct StandIn: View {
        let words: String
        @ObservedObject var context: AgentPaneContext
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(words).font(.system(size: 15, weight: .semibold))
                ForEach(Array(context.changes.suffix(6).enumerated()), id: \.offset) { _, change in
                    Text("\(change.kind.rawValue) \(change.relative(to: context.directory) ?? change.path)").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
