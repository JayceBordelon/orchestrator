import Foundation
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// The engine with real programs: node's own test runner, which needs no install.
final class TestEngineTests: XCTestCase {
    static let project: [String: String] = [
        "package.json": #"{"name":"sum","type":"module","scripts":{"test":"node --test"}}"#,
        "src/sum.js": "export const sum = (a, b) => a + b\n",
        "test/sum.test.js": """
            import { describe, it } from 'node:test'
            import assert from 'node:assert/strict'
            import { sum } from '../src/sum.js'
            describe('sum', () => {
              it('adds two numbers', () => { assert.equal(sum(1, 2), 3) })
              it('adds a negative', () => { assert.equal(sum(1, -2), -1) })
            })
            """,
    ]

    final class Seen: @unchecked Sendable {
        let lock = NSLock()
        var states: [TestEngineState] = []
        var last: TestEngineState? { lock.withLock { states.last } }
        func add(_ state: TestEngineState) { lock.withLock { states.append(state) } }
        func wait(_ seconds: Double, until: (TestEngineState) -> Bool) -> TestEngineState? {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let last, until(last) { return last }
                usleep(50_000)
            }
            return nil
        }
    }

    static let environment = ServerLauncher.loginEnvironment(base: ProcessInfo.processInfo.environment)

    func engine(_ scratch: Scratch, _ seen: Seen, settle: Double = 0.3, patience: Double = 12) throws -> TestEngine {
        guard Shell.output("/usr/bin/env", ["node", "--version"], environment: Self.environment, timeout: 10) != nil else { throw XCTSkip("no node") }
        return TestEngine(directory: scratch.root, agent: "probe", settle: settle, patience: patience, environment: Self.environment) { seen.add($0) }
    }

    func testABrokenThenFixedChangeGoesRedThenGreenWithEachTestLive() throws {
        let story = Story()
        let scratch = Scratch(Self.project)
        let seen = Seen()
        let engine = try engine(scratch, seen)
        defer { engine.stop(); engine.removeFiles() }
        story.expect(seen.wait(5) { !$0.runners.isEmpty }?.runners.map(\.kind), [.nodeTest], "it finds node's test runner")

        story.when("the agent breaks sum and the burst settles")
        scratch.write("src/sum.js", "export const sum = (a, b) => a - b\n")
        engine.changed(["src/sum.js"])
        let red = seen.wait(30) { $0.history.count == 1 }?.history.last
        story.expect(red?.outcome, .failed, "the run is red")
        story.expect(red?.trigger, ["src/sum.js"], "for the file it changed")
        story.expect(red?.steps.first?.reason, "Tests that use src/sum.js", "it ran the tests that import it")
        story.expect(red?.failed, 2, "both tests failed")
        let failure = red?.tests.first?.failure
        story.expect(failure?.summary, "Expected 3, got -1.", "in plain words")
        story.expect(failure?.place?.file, "test/sum.test.js", "at the test's line")
        story.expect(red?.tests.first?.line, 5, "the test knows its own line")
        story.expect(seen.states.contains { $0.current?.tests.isEmpty == false }, "tests showed while the run went on")

        story.when("the agent fixes it")
        scratch.write("src/sum.js", "export const sum = (a, b) => a + b\n")
        engine.changed([scratch.root + "/src/sum.js"])
        let green = seen.wait(30) { $0.history.count == 2 }?.history.last
        story.expect(green?.outcome, .passed, "the run is green")
        story.expect(green?.passed, 2, "both pass")
    }

    func testABurstOfWritesMakesOneRunAndANewerChangeCancelsAYoungRun() throws {
        let story = Story()
        var files = Self.project
        files["test/slow.test.js"] = "import { it } from 'node:test'\nimport { sum } from '../src/sum.js'\nit('waits', async () => { await new Promise(r => setTimeout(r, 3000)) })\n"
        let scratch = Scratch(files)
        let seen = Seen()
        let engine = try engine(scratch, seen, settle: 0.4)
        defer { engine.stop(); engine.removeFiles() }

        story.when("five writes come within the settle time")
        for _ in 0..<5 {
            engine.changed(["src/sum.js"])
            usleep(100_000)
        }
        story.expect(seen.wait(10) { $0.current != nil }?.current?.id, 1, "one run starts")
        story.when("another change comes while it is young")
        engine.changed(["test/sum.test.js"])
        let after = seen.wait(40) { $0.history.count >= 2 && $0.current == nil }
        story.expect(after?.history.first?.outcome, .cancelled, "the young run was cancelled")
        story.expect(after?.history.first?.note, "A newer change came.", "and says why")
        story.expect(after?.history.last?.outcome, .passed, "the next run has both")
        story.expect(after?.history.last?.trigger, ["src/sum.js", "test/sum.test.js"], "both files")
        story.expect(after?.history.count, 2, "no run more")
    }

    func testAChangeOnlyToDocsRunsNothingAndAProjectWithoutTestsSaysSo() throws {
        let story = Story()
        let scratch = Scratch(["package.json": #"{"name":"x","dependencies":{"express":"5"}}"#, "server.js": ""])
        let seen = Seen()
        let engine = try engine(scratch, seen)
        defer { engine.stop(); engine.removeFiles() }
        engine.changed(["README.md"])
        usleep(600_000)
        story.expect(seen.last?.history.count, 0, "docs run nothing")
        engine.changed(["server.js"])
        let empty = seen.wait(5) { !$0.history.isEmpty }?.history.last
        story.expect(empty?.outcome, .empty, "a server change without runners")
        story.expect(empty?.note, "No test runner was found here.", "says so")
    }
}
