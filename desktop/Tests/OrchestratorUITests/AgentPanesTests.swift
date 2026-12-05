import Combine
import OrchestratorCore
import SwiftUI
import XCTest
@testable import OrchestratorUI

@MainActor
final class AgentPanesTests: XCTestCase {
    private func context() -> AgentPaneContext {
        AgentPaneContext(agent: "scout", pane: "w1:p2", directory: URL(fileURLWithPath: "/tmp/shop-lane"), branch: "lane")
    }

    func testAChangeReachesThePanesAndOnlyTheLastOnesAreKept() {
        let context = context()
        var heard: [AgentChange] = []
        let watch = context.changed.sink { heard.append($0) }
        for n in 0..<(AgentPaneContext.kept + 5) {
            context.tell(AgentChange(path: "/tmp/shop-lane/src/f\(n).ts", kind: .wrote, agent: "scout", pane: "w1:p2"))
        }
        watch.cancel()
        XCTAssertEqual(heard.count, AgentPaneContext.kept + 5)
        XCTAssertEqual(context.changes.count, AgentPaneContext.kept)
        XCTAssertEqual(context.changes.last?.relative(to: context.directory), "src/f\(AgentPaneContext.kept + 4).ts")
        XCTAssertNil(AgentChange(path: "/tmp/other/a.ts", kind: .made, agent: "scout", pane: "w1:p2").relative(to: context.directory))
    }

    func testAPaneJumpsAsksForTheFrontAndSaysItsState() {
        let context = context()
        var jumps: [(String, Int?)] = []
        var asked: [AgentPaneKind] = []
        context.onJump = { jumps.append(($0, $1)) }
        context.onBring = { kind, _ in asked.append(kind) }
        context.jump(to: "src/cart.ts", line: 12)
        context.jump(to: "/tmp/shop-lane/README.md")
        context.bring(.tests)
        context.say(AgentPaneState(words: "3 failing", tone: .bad), for: .tests)
        XCTAssertEqual(jumps.map(\.0), ["/tmp/shop-lane/src/cart.ts", "/tmp/shop-lane/README.md"])
        XCTAssertEqual(jumps.first?.1, 12)
        XCTAssertEqual(asked, [.tests])
        XCTAssertEqual(context.states[.tests]?.words, "3 failing")
        context.show(.tests)
        XCTAssertTrue(context.isFront(.tests))
    }

    func testTheFirstPaneThatClaimsAChangeComesForwardAndAPaneWithNothingIsLeftOut() {
        defer { AgentPaneKind.allCases.forEach(AgentPanes.forget) }
        let context = context()
        AgentPanes.register(AgentPane(.preview, claims: { change, _ in change.path.hasSuffix(".tsx") }, offers: { _ in true }) { _ in Text("preview") })
        AgentPanes.register(AgentPane(.tests, claims: { _, _ in true }) { _ in Text("tests") })
        let page = AgentChange(path: "/tmp/shop-lane/src/View.tsx", kind: .wrote, agent: "scout", pane: "w1:p2")
        let route = AgentChange(path: "/tmp/shop-lane/src/api/checkout.ts", kind: .wrote, agent: "scout", pane: "w1:p2")
        XCTAssertEqual(AgentPanes.claimant(of: page, in: context), .preview)
        XCTAssertEqual(AgentPanes.claimant(of: route, in: context), .tests)
        XCTAssertEqual(AgentPanes.offered(to: context), [.preview, .tests, .progress])
        AgentPanes.register(AgentPane(.preview, offers: { _ in false }) { _ in Text("preview") })
        XCTAssertEqual(AgentPanes.offered(to: context), [.tests, .progress])
        XCTAssertEqual(AgentPanes.claimant(of: page, in: context), .tests)
    }
}
