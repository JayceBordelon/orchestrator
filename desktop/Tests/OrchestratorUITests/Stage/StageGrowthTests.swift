import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Nothing grows while agents write. The stage is open on a project, three agents
/// write three files at 20 edits a second together, one of the files in front, and
/// every 30 s it is counted what the app and the page hold.
///
/// The rule, written before the first run (Dec 3 2026), as the rule of the crew's long
/// run in kept/desktop/growth/RULE.md: after a warm up of 60 s, samples by the clock.
/// Thirds by time, and of each third the least of every number. It passes when the
/// least of the last third is at most the least of the first third plus: 150
/// NSKeyValueDependency records, 20 MB of the app's footprint, 20 views, 30 MB of the
/// page's footprint, 200 nodes of the page. The plan asks for 10 minutes, which is
/// `ORCHESTRATOR_RT_TEST_SECONDS=600`. Without it the run is 90 s, which only proves
/// that the counting works. The page that is measured is the one the editor has at
/// that moment: it renews its page after many changes, which is how its memory is
/// kept from growing.
@MainActor
final class StageGrowthTests: XCTestCase {
    struct Sample {
        var at: Double
        var dependencies: Int
        var footprint: Int
        var views: Int
        var page: Int
        var nodes: Int
        var models: Int
    }

    /// Runs a tool on a process and gives what it prints. The tool may stop the process
    /// while it looks, so this waits without turning the run loop.
    static func tool(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func dependencies(_ pid: Int32) -> Int? {
        for line in tool("/usr/bin/heap", ["\(pid)"]).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 4, parts[3] == "NSKeyValueDependency" { return Int(parts[0]) }
        }
        return nil
    }

    /// The footprint of a process in MB, as Activity Monitor says it.
    static func footprint(_ pid: Int32) -> Int? {
        for line in tool("/usr/bin/footprint", ["-p", "\(pid)"]).split(separator: "\n") where line.contains("phys_footprint:") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, var value = Double(parts[1]) else { return nil }
            if parts[2].hasPrefix("G") { value *= 1024 } else if parts[2].hasPrefix("K") { value /= 1024 }
            return Int(value)
        }
        return nil
    }

    /// How many editor pages the app holds. One, also after the page was renewed.
    static func pages(_ pid: Int32) -> Int {
        for line in tool("/usr/bin/heap", ["\(pid)"]).split(separator: "\n") where line.hasSuffix("EditorBridge                                      Swift   orchestrator-desktopPackageTests") || (line.contains(" EditorBridge ") && !line.contains("Ear")) {
            return Int(line.split(separator: " ", omittingEmptySubsequences: true).first ?? "") ?? -1
        }
        return 0
    }

    static func views(_ view: NSView) -> Int { 1 + view.subviews.reduce(0) { $0 + views($1) } }

    func testNothingGrowsWhileAgentsWriteWithTheEditorOpen() throws {
        let story = Story()
        let seconds = Double(ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_SECONDS"] ?? "") ?? 90
        let step = seconds >= 300 ? 30.0 : 10.0
        let warm = seconds >= 300 ? 60.0 : 15.0
        // The short run renews the page as the long one does, only sooner, so its rule on
        // the page's memory judges the same thing in 90 s.
        let (after, rest) = (Stage.renewAfter, Stage.renewRest)
        if seconds < 300 { (Stage.renewAfter, Stage.renewRest) = (500, 5) }
        defer { (Stage.renewAfter, Stage.renewRest) = (after, rest) }
        let body = (1...240).map { "  const line\($0) = \($0);" }
        let names = ["src/agent0.ts", "src/agent1.ts", "src/agent2.ts"]
        let root = try StageFixture.make(Dictionary(uniqueKeysWithValues: names.map { ($0, body.joined(separator: "\n") + "\n") }))
        let rig = StageRig(story, project: root, size: NSSize(width: 1440, height: 900), rows: CrewShotsTests.rows(), state: .working)
        defer { rig.close() }
        rig.ready()
        for name in names { rig.open(name) }
        rig.turn(0.6)
        let panes = ["w1:p2", "w1:p5", "w1:p4"]
        let agents = FakeAgents(names.enumerated().map { FakeAgents.File(path: root.appendingPathComponent($1).path, pane: panes[$0], lines: body) })
        let bench = rig.bench
        agents.onWrite = { path, pane, seq in
            DispatchQueue.main.async { MainActor.assumeIsolated { bench.heard([StageLiveTests.edited(seq, pane, path)]) } }
        }
        story.given("the stage on a project, three files open, three agents writing them at 20 edits a second together, the editor following, for \(Int(seconds)) s after a warm up of \(Int(warm)) s, a sample every \(Int(step)) s")
        agents.start(editsASecond: 20)
        defer { agents.stop() }
        let pid = ProcessInfo.processInfo.processIdentifier
        // The page of the moment: the editor renews its page after many changes.
        // In a pool of its own: a view the test reads here would else be held until the test
        // ends, and every page that was replaced would stay with all its memory.
        func pagePid() -> Int32 { autoreleasepool { (bench.bridge?.view.value(forKey: "_webProcessIdentifier") as? Int32) ?? 0 } }
        func spin(_ length: Double) {
            let end = Date().addingTimeInterval(length)
            // Each turn of the loop in a pool of its own, as in the app, where the loop
            // empties its pool every turn. Here the loop runs inside the test, and what
            // is let go in a turn would else wait for the end of the test.
            while Date() < end { autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        }
        spin(warm)
        var samples: [Sample] = []
        let began = Date()
        while Date().timeIntervalSince(began) < seconds {
            spin(step)
            // In a pool of its own: what the counting reads (the tools' whole output) would else
            // stay until the test ends and be counted as the app's.
            var failed = false
            autoreleasepool {
                let page = autoreleasepool { () -> EditorReply in
                    _ = rig.ask(.startMeasure())
                    return rig.ask(.endMeasure)
                }
                guard let dependencies = Self.dependencies(pid), let footprint = Self.footprint(pid) else {
                    failed = true
                    return
                }
                let sample = Sample(
                    at: Date().timeIntervalSince(began), dependencies: dependencies, footprint: footprint, views: Self.views(rig.view),
                    page: Self.footprint(pagePid()) ?? 0, nodes: page.int("nodes") ?? 0, models: page.int("models") ?? 0)
                samples.append(sample)
                // For a look from outside at what grew: the heap by class and the memory map, kept as files.
                if let folder = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_RUN"], samples.count % 5 == 1 {
                    let name = String(format: "%04.0f", sample.at)
                    try? Self.tool("/usr/bin/heap", ["\(pid)"]).write(toFile: "\(folder)/heap-\(name).txt", atomically: true, encoding: .utf8)
                    try? Self.tool("/usr/bin/vmmap", ["-summary", "\(pid)"]).write(toFile: "\(folder)/vmmap-\(name).txt", atomically: true, encoding: .utf8)
                }
                story.note(String(format: "at %4.0f s: %d dependency records, app %d MB, %d views, page %d MB, %d nodes, %d models, %d writes so far, %d decorations, %d over, %d typing",
                    sample.at, sample.dependencies, sample.footprint, sample.views, sample.page, sample.nodes, sample.models, agents.writes,
                    page.int("decorations") ?? -1, page.int("over") ?? -1, page.int("typing") ?? -1) + ", \(bench.renewals) renewals of the page, \(Self.pages(pid)) pages alive")
            }
            if failed { throw XCTSkip("heap or footprint gave nothing for this process, so nothing can be counted here") }
        }
        agents.stop()
        story.expect(samples.count >= 3, "there are at least three samples to compare", actual: "\(samples.count)")
        guard samples.count >= 3 else { return }
        let third = max(samples.count / 3, 1)
        let first = Array(samples.prefix(third)), last = Array(samples.suffix(third))
        func judge(_ name: String, _ value: (Sample) -> Int, most: Int, unit: String) {
            let before = first.map(value).min() ?? 0, after = last.map(value).min() ?? 0
            Budgets.record("growth over \(Int(seconds)) s: \(name) (\(unit)), least of the last third less least of the first", Double(after - before), budget: Double(most) + 0.5)
            story.expect(after <= before + most, "\(name) do not grow: the least of the last third (\(after)) is at most the least of the first third (\(before)) plus \(most)", actual: "\(after - before) more")
        }
        judge("NSKeyValueDependency records", \.dependencies, most: 150, unit: "count")
        judge("the app's footprint", \.footprint, most: 20, unit: "MB")
        judge("views in the window", \.views, most: 20, unit: "count")
        judge("the page's footprint", \.page, most: 30, unit: "MB")
        judge("nodes of the page", \.nodes, most: 200, unit: "count")
        story.expect(samples.allSatisfy { $0.models == 3 }, "the page holds exactly the three open files all the time", actual: "\(samples.map(\.models))")
        story.expect(agents.writes > Int(seconds * 15), "the agents wrote all through the run", actual: "\(agents.writes) writes")
    }
}
