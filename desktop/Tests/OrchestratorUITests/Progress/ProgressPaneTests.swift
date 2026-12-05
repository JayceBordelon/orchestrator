import AppKit
import Combine
import OrchestratorTestSupport
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What the Tests and Progress panes show, as pictures, and how a window's changes reach
/// their engine.
@MainActor
final class ProgressPaneTests: XCTestCase {
    static let start = Date(timeIntervalSince1970: 1_796_480_000)

    static func failing() -> TestRunRecord {
        let failure = TestFailure(
            summary: "Expected 201, got 200.", expected: "201", actual: "200", place: SourcePlace(file: "e2e/todos.spec.ts", line: 6, column: 30),
            detail: "Error: expect(received).toBe(expected)\n\nExpected: 201\nReceived: 200\n    at e2e/todos.spec.ts:6:30")
        let tests = [
            TestCase(runner: .vitest, file: "src/routes/todos.test.ts", title: ["todos routes", "creates a todo"], line: 7, state: .failed, seconds: 0.014,
                failure: TestFailure(summary: "Expected 201, got 200.", expected: "201", actual: "200", place: SourcePlace(file: "src/routes/todos.test.ts", line: 9))),
            TestCase(runner: .vitest, file: "src/routes/todos.test.ts", title: ["todos routes", "refuses a todo without a title"], state: .passed, seconds: 0.002),
            TestCase(runner: .vitest, file: "src/routes/todos.test.ts", title: ["todos routes", "lists todos"], state: .passed, seconds: 0.001),
            TestCase(runner: .playwright, file: "e2e/todos.spec.ts", title: ["todos API", "creates and lists a todo"], line: 4, state: .failed, seconds: 0.031,
                failure: failure, exchanges: [HTTPExchange(method: "POST", url: "http://127.0.0.1:52114/todos", status: 200, statusText: "OK")]),
            TestCase(runner: .playwright, file: "e2e/todos.spec.ts", title: ["todos API", "toggles a todo"], line: 11, state: .running,
                exchanges: [HTTPExchange(method: "POST", url: "http://127.0.0.1:52114/todos", status: 200, statusText: "OK"),
                    HTTPExchange(method: "PATCH", url: "http://127.0.0.1:52114/todos/2/toggle", status: 200, statusText: "OK")]),
        ]
        return TestRunRecord(
            id: 3, started: start.addingTimeInterval(300), trigger: ["src/routes/todos.ts"],
            steps: [
                .init(runner: .vitest, role: .unit, reason: "Tests that use src/routes/todos.ts", command: "vitest related --run src/routes/todos.ts", state: .failed, seconds: 0.62),
                .init(runner: .playwright, role: .e2e, reason: "End to end tests of /todos", command: "playwright test e2e/todos.spec.ts", state: .running),
            ],
            tests: tests, problems: [], outcome: .running)
    }

    static func green() -> TestRunRecord {
        var run = failing()
        run.id = 4
        for index in run.tests.indices {
            run.tests[index].state = .passed
            run.tests[index].failure = nil
            run.tests[index].seconds = run.tests[index].seconds ?? 0.006
        }
        for index in run.steps.indices {
            run.steps[index].state = .passed
            run.steps[index].seconds = index == 0 ? 0.58 : 2.41
        }
        run.ended = run.started.addingTimeInterval(3.1)
        run.outcome = .passed
        return run
    }

    static func timeline() -> ProgressTimeline {
        var timeline = ProgressTimeline()
        let reports: [(Double, Int, String)] = [
            (0, 0, "Reading the API and its tests"), (120, 1, "A store for todos"), (420, 2, "The todos routes"), (900, 3, "Toggling a todo"),
        ]
        for (offset, done, now) in reports {
            timeline.record(AgentProgress(done: done, total: 5, now: now), at: start.addingTimeInterval(offset))
        }
        let touches: [(Double, String, ChangeKind)] = [
            (150, "src/store.ts", .backend), (170, "src/store.test.ts", .test), (430, "src/routes/todos.ts", .backend), (460, "src/app.ts", .backend),
            (480, "src/routes/todos.test.ts", .test), (520, "e2e/todos.spec.ts", .test), (910, "src/routes/todos.ts", .backend), (940, "src/store.ts", .backend),
        ]
        for (offset, path, kind) in touches { timeline.record(change: path, kind: kind, at: start.addingTimeInterval(offset)) }
        let runs: [(Double, Int, Int)] = [(200, 2, 0), (500, 3, 2), (560, 4, 1), (620, 7, 0), (950, 7, 1), (1010, 8, 0)]
        for (index, (offset, passed, failed)) in runs.enumerated() {
            var record = TestRunRecord(id: index + 1, started: start.addingTimeInterval(offset - 3), trigger: ["src/routes/todos.ts"], steps: [], tests: [], problems: [], outcome: failed > 0 ? .failed : .passed)
            record.tests = (0..<passed).map { TestCase(runner: .vitest, file: "a", title: ["p\($0)"], state: .passed) } + (0..<failed).map { TestCase(runner: .vitest, file: "a", title: ["f\($0)"], state: .failed) }
            record.ended = start.addingTimeInterval(offset)
            timeline.record(record)
        }
        timeline.assignments = [
            .init(text: "Read the API and its tests", state: .done), .init(text: "A store for todos", state: .done),
            .init(text: "The todos routes, with unit and API tests", state: .done), .init(text: "Toggle a todo", state: .current),
            .init(text: "Report to master", state: .open),
        ]
        return timeline
    }

    // MARK: Pictures

    func picture<V: View>(_ view: V, _ name: String, size: NSSize) throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.environment(\.isSeen, true).frame(width: size.width, height: size.height))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.contentView = host
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let scale: CGFloat = 2
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = size
            host.appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
            window.contentView = nil
            let colors = Set(stride(from: 0, to: bitmap.pixelsHigh, by: 29).flatMap { y in
                stride(from: 0, to: bitmap.pixelsWide, by: 31).map { bitmap.colorAt(x: $0, y: y)?.description ?? "" }
            })
            XCTAssertGreaterThan(colors.count, 4, "\(name) is blank")
            let folder = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"].map { URL(fileURLWithPath: $0) }
                ?? Story.runFolder?.appendingPathComponent("progress-shots")
            if let folder {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    func testTheTestsPaneWhileARunGoesOnWithAFailureAndItsRequest() throws {
        var state = TestEngineState()
        state.runners = [TestRunner(kind: .vitest, role: .unit, path: ""), TestRunner(kind: .playwright, role: .e2e, path: "")]
        state.current = Self.failing()
        let session = ProgressSession(showing: state, timeline: ProgressTimeline(), progress: nil)
        var jumped: [SourcePlace] = []
        try picture(TestsPane(session: session) { jumped.append($0) }, "tests-running-red", size: NSSize(width: 460, height: 760))
    }

    func testTheTestsPaneGreen() throws {
        var state = TestEngineState()
        state.history = [Self.green()]
        let session = ProgressSession(showing: state, timeline: ProgressTimeline(), progress: nil)
        try picture(TestsPane(session: session) { _ in }, "tests-green", size: NSSize(width: 460, height: 520))
    }

    func testTheTestsPaneBeforeAnyRun() throws {
        var state = TestEngineState()
        state.runners = [TestRunner(kind: .vitest, role: .unit, path: ""), TestRunner(kind: .playwright, role: .e2e, path: "")]
        try picture(TestsPane(session: ProgressSession(showing: state, timeline: ProgressTimeline(), progress: nil)) { _ in }, "tests-waiting", size: NSSize(width: 460, height: 240))
    }

    func testTheProgressTimeline() throws {
        let progress = AgentProgress(done: 3, total: 5, now: "Toggling a todo")
        let session = ProgressSession(showing: TestEngineState(), timeline: Self.timeline(), progress: progress)
        try picture(ProgressTimelinePane(session: session) { _ in }, "progress-timeline", size: NSSize(width: 460, height: 900))
    }

    // MARK: Words

    func testTheTabsSayTheStateInAFewWords() {
        var state = TestEngineState()
        XCTAssertEqual(ProgressSession.testsState(state), .none)
        state.current = Self.failing()
        XCTAssertEqual(ProgressSession.testsState(state).tone, .working)
        state.current = nil
        state.history = [Self.green()]
        XCTAssertEqual(ProgressSession.testsState(state), AgentPaneState(words: "5 passing", tone: .good))
        var red = Self.failing()
        red.outcome = .failed
        state.history.append(red)
        XCTAssertEqual(ProgressSession.testsState(state), AgentPaneState(words: "2 failing", tone: .bad))
        XCTAssertEqual(ProgressSession.progressState(AgentProgress(done: 2, total: 5), ProgressTimeline()), AgentPaneState(words: "2 of 5", tone: .quiet))
        XCTAssertEqual(TestsHead.headline(Self.green()), "All 5 passed")
        XCTAssertEqual(TestsHead.duration(0.0141), "14 ms")
        XCTAssertEqual(TestsHead.duration(2.41), "2.4 s")
    }

    func testTheTimelineTellsStepsAndTheWayFromRedToGreen() {
        let timeline = Self.timeline()
        let steps = timeline.steps
        XCTAssertEqual(steps.map(\.title), ["Reading the API and its tests", "A store for todos", "The todos routes", "Toggling a todo"])
        XCTAssertEqual(steps[2].files.map(\.path), ["src/routes/todos.ts", "src/app.ts", "src/routes/todos.test.ts", "e2e/todos.spec.ts"])
        XCTAssertEqual(steps[2].runs.map(\.isGreen), [false, false, true])
        XCTAssertNil(steps[3].end)
        XCTAssertEqual(timeline.story, "Green after 2 red runs")
        var again = timeline
        again.record(AgentProgress(done: 3, total: 5, now: "Toggling a todo"), at: Self.start.addingTimeInterval(2000))
        XCTAssertEqual(again.marks.count, timeline.marks.count, "the same report again is no new step")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("orch-progress-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        timeline.save(to: file)
        XCTAssertEqual(ProgressTimeline.load(from: file), timeline)
    }

    // MARK: The seam

    func testThePanesRegisterAndClaimServerChanges() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orch-progress-seam-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("src/routes"), withIntermediateDirectories: true)
        try Data(#"{"dependencies":{"hono":"4"},"devDependencies":{"vitest":"3"}}"#.utf8).write(to: scratch.appendingPathComponent("package.json"))
        defer { try? FileManager.default.removeItem(at: scratch) }
        ProgressPanes.register(store: nil)
        defer {
            AgentPanes.forget(.tests)
            AgentPanes.forget(.progress)
        }
        let context = AgentPaneContext(agent: "builder", pane: "w1:p2", directory: scratch)
        let route = AgentChange(path: scratch.appendingPathComponent("src/routes/todos.ts").path, kind: .wrote, agent: "builder", pane: "w1:p2")
        let page = AgentChange(path: scratch.appendingPathComponent("README.md").path, kind: .wrote, agent: "builder", pane: "w1:p2")
        XCTAssertEqual(AgentPanes.claimant(of: route, in: context), .tests)
        XCTAssertNil(AgentPanes.claimant(of: page, in: context))
        XCTAssertTrue(AgentPanes.offered(to: context).contains(.progress))
    }

    func testAChangeTheWindowTellsRunsTheTestsAndComesForward() throws {
        let story = Story()
        let environment = TestEngineTestsEnvironment.login
        guard Shell.output("/usr/bin/env", ["node", "--version"], environment: environment, timeout: 10) != nil else { throw XCTSkip("no node") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orch-progress-window-\(UUID().uuidString.prefix(6))")
        let files = [
            "package.json": #"{"name":"sum","type":"module","scripts":{"test":"node --test"}}"#,
            "src/sum.js": "export const sum = (a, b) => a - b\n",
            "test/sum.test.js": "import { it } from 'node:test'\nimport assert from 'node:assert/strict'\nimport { sum } from '../src/sum.js'\nit('adds', () => { assert.equal(sum(1, 2), 3) })\n",
        ]
        for (path, text) in files {
            let url = scratch.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let context = AgentPaneContext(agent: "builder", pane: "w1:p2", directory: scratch)
        var brought: [AgentPaneKind] = []
        context.onBring = { kind, _ in brought.append(kind) }
        let session = ProgressSession(context: context, place: nil, environment: environment)
        story.when("the window tells that the agent wrote src/sum.js")
        context.tell(AgentChange(path: scratch.appendingPathComponent("src/sum.js").path, kind: .wrote, agent: "builder", pane: "w1:p2"))
        story.expect(brought, [.tests], "the Tests pane asks for the front")
        let end = Date().addingTimeInterval(30)
        while session.tests.history.isEmpty, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        story.expect(session.tests.history.last?.outcome, .failed, "the run is red")
        story.expect(context.states[.tests], AgentPaneState(words: "1 failing", tone: .bad), "the tab says so")
        story.expect(session.timeline.runs.count, 1, "the timeline has the run")
        story.expect(session.timeline.touches.map(\.path), ["src/sum.js"], "and the file")
        session.take(AgentProgress(done: 1, total: 3, now: "Fixing sum"))
        story.expect(context.states[.progress], AgentPaneState(words: "1 of 3", tone: .quiet), "the Progress tab says the agent's n of m")
    }
}

/// The login shell's environment, read once for the tests that run real programs.
enum TestEngineTestsEnvironment {
    static let login = ServerLauncher.loginEnvironment(base: ProcessInfo.processInfo.environment)
}
