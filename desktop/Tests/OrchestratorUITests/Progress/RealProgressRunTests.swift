import AppKit
import OrchestratorTestSupport
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The panes on a real project: a Node API with Vitest and Playwright, named by
/// `ORCHESTRATOR_RT_PROGRESS_REAL`. An agent breaks a route and fixes it, the window
/// tells each write, and the pictures show red, then green, and the timeline between.
/// Skipped without the project.
@MainActor
final class RealProgressRunTests: XCTestCase {
    func wait(_ seconds: Double, _ until: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !until(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return until()
    }

    func testAnAgentBreaksARouteAndFixesItAndThePanesFollow() throws {
        guard let project = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_PROGRESS_REAL"] else { throw XCTSkip("no project named") }
        let story = Story()
        let root = URL(fileURLWithPath: project)
        let route = root.appendingPathComponent("src/routes/todos.ts")
        let good = try String(contentsOf: route, encoding: .utf8)
        defer { try? good.write(to: route, atomically: true, encoding: .utf8) }
        let shots = ProgressPaneTests()
        let context = AgentPaneContext(agent: "builder", pane: "w1:p2", directory: root)
        let session = ProgressSession(context: context, place: nil, environment: TestEngineTestsEnvironment.login)
        var timings: [String: Any] = [:]
        story.given("the agent's window on \(project), runners \(session.tests.runners.map(\.kind.title))")
        session.take(AgentProgress(done: 0, total: 3, now: "Reading the todos API"))

        story.when("the agent makes POST /todos answer 200 instead of 201")
        session.take(AgentProgress(done: 1, total: 3, now: "Changing how a todo is made"))
        try good.replacingOccurrences(of: "c.json(add(body.title), 201)", with: "c.json(add(body.title), 200)").write(to: route, atomically: true, encoding: .utf8)
        let wrote = Date()
        context.tell(AgentChange(path: route.path, kind: .wrote, agent: "builder", pane: "w1:p2"))
        story.expect(wait(10) { session.tests.current != nil }, "a run starts once the write settles")
        timings["settle_to_start_s"] = Date().timeIntervalSince(wrote)
        // The end to end step on its way, its first results in.
        if wait(60, { (session.tests.current?.steps.last?.state == .running && session.tests.current?.tests.contains { $0.runner == .playwright } == true) || !session.tests.history.isEmpty }),
            session.tests.current != nil
        {
            // Drawing turns the run loop, and the run goes on meanwhile: what it was is drawn.
            let frozen = ProgressSession(showing: session.tests, timeline: session.timeline, progress: session.progress)
            story.then("in the middle of the run: \(session.tests.current?.tests.map { "\($0.name) \($0.state.rawValue)" } ?? [])")
            try shots.picture(TestsPane(session: frozen) { _ in }, "real-1-running", size: NSSize(width: 460, height: 760))
        }
        story.expect(wait(90) { !session.tests.history.isEmpty }, "the run ends")
        let red = try XCTUnwrap(session.tests.history.last)
        timings["red_run_s"] = red.seconds
        timings["red_steps"] = red.steps.map { ["runner": $0.runner.rawValue, "reason": $0.reason, "seconds": $0.seconds ?? -1, "command": $0.command] }
        story.expect(red.outcome, .failed, "red")
        story.expect(red.steps.map(\.reason), ["Tests that use src/routes/todos.ts", "End to end tests of /todos"], "units of the route, then the end to end tests that ask for /todos")
        story.expect(red.tests.contains { $0.runner == .playwright && $0.state == .failed && !$0.exchanges.isEmpty }, "an API test failed with its request")
        story.expect(red.tests.contains { $0.file == "e2e/health.spec.ts" }, false, "the health test was not run, it does not ask for /todos")
        story.expect(red.tests.first { $0.state == .failed }?.failure?.summary, "Expected 201, got 200.", "in plain words")
        try shots.picture(TestsPane(session: session) { _ in }, "real-2-red", size: NSSize(width: 460, height: 760))

        story.when("the agent fixes it")
        session.take(AgentProgress(done: 2, total: 3, now: "Making POST /todos answer 201 again"))
        try good.write(to: route, atomically: true, encoding: .utf8)
        let fixed = Date()
        context.tell(AgentChange(path: route.path, kind: .wrote, agent: "builder", pane: "w1:p2"))
        story.expect(wait(90) { session.tests.history.count == 2 }, "the second run ends")
        let green = try XCTUnwrap(session.tests.history.last)
        timings["write_to_green_s"] = Date().timeIntervalSince(fixed)
        timings["green_run_s"] = green.seconds
        story.expect(green.outcome, .passed, "green")
        session.take(AgentProgress(done: 3, total: 3, now: "Done, the todos API is green"))
        try shots.picture(TestsPane(session: session) { _ in }, "real-3-green", size: NSSize(width: 460, height: 620))
        try shots.picture(ProgressTimelinePane(session: session) { _ in }, "real-4-timeline", size: NSSize(width: 460, height: 640))
        story.expect(session.timeline.story, "Green after 1 red run", "the timeline tells the way")
        story.expect(context.states[.tests], AgentPaneState(words: "\(green.passed) passing", tone: .good), "the tab")

        if let folder = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
            let data = try JSONSerialization.data(withJSONObject: timings, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("real-timings.json"))
        }
        story.then("timings \(timings)")
    }

    /// Cadence, the demo: Node 24 from .nvmrc, Vitest projects unit and api, Playwright
    /// through its own npm script. Named by `ORCHESTRATOR_RT_PROGRESS_CADENCE`, a copy.
    func testCadenceRunsItsApiProjectAndItsEndToEndScriptOnTheNodeItAsksFor() throws {
        guard let project = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_PROGRESS_CADENCE"] else { throw XCTSkip("no Cadence named") }
        let story = Story()
        let root = URL(fileURLWithPath: project)
        let route = root.appendingPathComponent("apps/api/src/routes/tasks.ts")
        let good = try String(contentsOf: route, encoding: .utf8)
        defer { try? good.write(to: route, atomically: true, encoding: .utf8) }
        let shots = ProgressPaneTests()
        let context = AgentPaneContext(agent: "cadence-api", pane: "w1:p3", directory: root)
        let session = ProgressSession(context: context, place: nil, environment: TestEngineTestsEnvironment.login)
        var timings: [String: Any] = [:]
        story.given("Cadence, runners \(session.tests.runners.map { "\($0.kind.title) \($0.projects) \($0.script ?? "")" }), node \(NodeVersion.bin(from: project, root: project) ?? "none")")
        session.take(AgentProgress(done: 1, total: 3, now: "Changing how a task is made"))
        story.when("the agent makes POST /api/tasks answer 200")
        try good.replacingOccurrences(of: "c.json(createTask(db, input), 201)", with: "c.json(createTask(db, input), 200)").write(to: route, atomically: true, encoding: .utf8)
        context.tell(AgentChange(path: route.path, kind: .wrote, agent: "cadence-api", pane: "w1:p3"))
        story.expect(wait(240) { !session.tests.history.isEmpty }, "the run ends")
        let red = try XCTUnwrap(session.tests.history.last)
        timings["red_steps"] = red.steps.map { ["reason": $0.reason, "state": $0.state.rawValue, "seconds": $0.seconds ?? -1, "command": $0.command, "note": $0.note ?? ""] }
        story.then("steps \(timings["red_steps"] ?? "")")
        for problem in red.problems { story.then("problem: \(problem.failure.detail.prefix(1500))") }
        story.expect(red.outcome, .failed, "red")
        story.expect(red.steps.map(\.reason), ["Tests that use apps/api/src/routes/tasks.ts", "The api tests, against a running server", "The end to end suite"], "units, the api project, then the end to end suite")
        story.expect(red.steps.contains { $0.state == .broken }, false, "every step ran, on Node 24")
        story.expect(red.tests.contains { $0.file.hasPrefix("apps/api/test/") && $0.state == .failed }, "an API test failed")
        try shots.picture(TestsPane(session: session) { _ in }, "cadence-1-red", size: NSSize(width: 480, height: 900))

        story.when("the agent fixes it")
        session.take(AgentProgress(done: 2, total: 3, now: "POST /api/tasks answers 201 again"))
        try good.write(to: route, atomically: true, encoding: .utf8)
        context.tell(AgentChange(path: route.path, kind: .wrote, agent: "cadence-api", pane: "w1:p3"))
        story.expect(wait(240) { session.tests.history.count == 2 }, "the second run ends")
        let green = try XCTUnwrap(session.tests.history.last)
        timings["green_steps"] = green.steps.map { ["reason": $0.reason, "state": $0.state.rawValue, "seconds": $0.seconds ?? -1] }
        timings["red_run_s"] = red.seconds
        timings["green_run_s"] = green.seconds
        story.expect(green.outcome, .passed, "green")
        session.take(AgentProgress(done: 3, total: 3, now: "Done, Cadence's API is green"))
        try shots.picture(TestsPane(session: session) { _ in }, "cadence-2-green", size: NSSize(width: 480, height: 900))
        try shots.picture(ProgressTimelinePane(session: session) { _ in }, "cadence-3-timeline", size: NSSize(width: 480, height: 640))
        if let folder = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
            let data = try JSONSerialization.data(withJSONObject: timings, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("cadence-timings.json"))
        }
        story.then("timings \(timings)")
    }
}
