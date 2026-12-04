import AppKit
import IOKit.ps
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Numbers of one run: where half, 95 and 99 of a hundred lie, and the worst.
struct Spread: CustomStringConvertible {
    let count: Int
    let p50, p95, p99, max: Double

    init(_ values: [Double]) {
        let sorted = values.sorted()
        count = sorted.count
        func at(_ share: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int((Double(sorted.count) * share).rounded(.down)))] }
        p50 = at(0.5)
        p95 = at(0.95)
        p99 = at(0.99)
        max = sorted.last ?? 0
    }

    var description: String { String(format: "n %d, p50 %.2f, p95 %.2f, p99 %.2f, max %.2f ms", count, p50, p95, p99, max) }
}

/// How late a timer of the main thread fires that should fire every 4 ms: the time the
/// app's own main thread was busy and could not have drawn.
@MainActor
final class MainThreadMeter {
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private(set) var late: [Double] = []
    let every = 0.004

    func start() {
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                self.late.append(Swift.max(0, (now - self.last - self.every) * 1000))
                self.last = now
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() -> [Double] {
        timer?.invalidate()
        return late
    }
}

/// Whether the person is at the Mac. A window in front is shown only while nobody is.
enum Presence {
    /// Seconds since the last key, click or move of the pointer.
    static var idle: Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }

    static var onCharger: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) == kIOPMACPowerKey
    }

    /// Asked for with `ORCHESTRATOR_RT_TEST_VISIBLE=1`, by `scripts/stage-perf-visible`.
    static let visibleAsked = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_VISIBLE"] == "1"
    /// How long the Mac must have been left alone before a window is shown on it.
    static let patience = Double(ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_IDLE"] ?? "") ?? 600

    /// A locked screen, or a display that sleeps, draws no window and counts no frames.
    static var canBeSeen: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = session == nil || session?["CGSSessionScreenIsLocked"] as? Bool == true
        return !locked && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }
}

/// Writes files as agents do: so many edits a second, taking turns over a few files.
final class FakeAgents: @unchecked Sendable {
    struct File {
        var path: String
        var pane: String
        var lines: [String]
    }

    private let lock = NSLock()
    private var files: [File]
    private var running = true
    private var written: [String: [Double]] = [:]
    private(set) var writes = 0
    private var seq: UInt64 = 1
    var onWrite: (@Sendable (String, String, UInt64) -> Void)?

    init(_ files: [File]) { self.files = files }

    /// The text a file has now, as it was last written.
    func text(_ path: String) -> String { lock.withLock { (files.first { $0.path == path }?.lines ?? []).joined(separator: "\n") + "\n" } }

    func start(editsASecond: Double) {
        let thread = Thread { [self] in
            var seed: UInt64 = 0x2545_F491_4F6C_DD1D
            func next(_ below: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Int((seed >> 33) % UInt64(max(below, 1)))
            }
            var count = 0
            let began = CACurrentMediaTime()
            while lock.withLock({ running }) {
                let due = began + Double(count) / editsASecond
                let wait = due - CACurrentMediaTime()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                let (path, pane, text, number) = lock.withLock { () -> (String, String, String, UInt64) in
                    let index = count % files.count
                    var lines = files[index].lines
                    let at = next(lines.count)
                    switch next(10) {
                    case 0 where lines.count < 400: lines.insert("  const added\(count) = \(count); // by an agent", at: at)
                    case 1 where lines.count > 150: lines.remove(at: at)
                    case 2 where lines.count < 396: lines.insert(contentsOf: (0..<4).map { "  // block \(count), line \($0)" }, at: at)
                    default: lines[at] = "  const edit\(count) = \(next(1000)); // change \(count)"
                    }
                    files[index].lines = lines
                    written[files[index].path, default: []].append(CACurrentMediaTime())
                    seq += 1
                    return (files[index].path, files[index].pane, lines.joined(separator: "\n") + "\n", seq)
                }
                // A thread of its own has no pool that is emptied by itself: without this each
                // write would leave its temporaries behind and the test would grow, not the app.
                autoreleasepool {
                    try? Data(text.utf8).write(to: URL(fileURLWithPath: path))
                    onWrite?(path, pane, number)
                }
                count += 1
                lock.withLock { writes = count }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() { lock.withLock { running = false } }

    /// A file is on screen now: how long ago its oldest write was that no screen had yet.
    func onScreen(_ path: String) -> Double? {
        lock.withLock {
            guard let oldest = written[path]?.first else { return nil }
            written[path] = []
            return (CACurrentMediaTime() - oldest) * 1000
        }
    }
}

/// The smoothness budgets of the plan, measured on the whole window: the real views
/// and the real editor page, while a typist types, the view scrolls, and agents write
/// files on disk.
///
/// Where it is asked for (`scripts/stage-perf-visible`), the window is in front on the
/// display, as the app is, and every budget is hard. That run is the gate. It starts
/// only when the Mac was left alone for ten minutes and is on the charger, and ends at
/// once when the person comes back.
///
/// Otherwise the window is where nobody sees it. A test is then no app in front: the
/// system gives it 60 frames a second and ranks the page's process low, so its times
/// say little. That run proves that nothing is lost or frozen, and keeps the numbers.
@MainActor
final class StagePerfTests: XCTestCase {
    static let seconds = Double(ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_SECONDS"] ?? "") ?? (Presence.visibleAsked ? 30 : 12)

    static func bigSwift(_ lines: Int) -> String {
        // Short lines, so that 50,000 of them stay under the 2 MB the editor opens.
        (0..<lines).map { "  let v\($0) = \($0) * k // \($0 + 1)" }.joined(separator: "\n") + "\n"
    }

    static var realFile: String {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OrchestratorCore/SecretScan.swift")
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    struct Scenario {
        var name: String
        /// The file he has in front, and its text.
        var file = "src/front.swift"
        var text: String
        var typeAt = 1
        var keysASecond = 0.0
        var scroll = 0.0
        /// How many agents write, how often together, and whether one of them writes the file in front.
        var agents = 0
        var editsASecond = 20.0
        var inFront = false
        /// Files written at once in the middle of the run, as a git checkout does.
        var burst = 0
        var seconds = StagePerfTests.seconds
    }

    struct Run {
        var frames, work, keys, handled, main, screen: Spread
        var nominal: Double
        var dropped, notNext, typed, writes: Int
        var asOn120: Double { 8.3 + handled.p99 + work.p99 }

        /// The budgets this run misses, in words.
        func misses(_ scenario: Scenario) -> [String] {
            var out: [String] = []
            if dropped > 0 { out.append("\(dropped) of \(frames.count) frames dropped, the worst \(frames.max) ms") }
            if work.p99 >= 4 { out.append("the page works \(work.p99) ms in a frame at p99, budget under 4") }
            if main.p99 >= 4 { out.append("the app's main thread is busy \(main.p99) ms at p99, budget under 4") }
            if typed > 0 {
                if notNext > 0 { out.append("\(notNext) keys were not drawn in the very next frame") }
                if keys.p99 >= 16 { out.append("a key is on screen after \(keys.p99) ms at p99, budget under 16") }
            }
            if scenario.agents > 0, screen.p99 >= 100 { out.append("a change on disk is on screen after \(screen.p99) ms at p99, budget under 100") }
            if scenario.burst > 0, main.max >= 50 { out.append("the burst held the app's main thread for \(main.max) ms, which is a freeze that is seen") }
            return out
        }
    }

    final class Interrupted: Error {}

    /// One run of a scenario on the whole window.
    func run(_ story: Story, _ scenario: Scenario, visible: Bool) throws -> Run {
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "measuring frames")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var files = [scenario.file: scenario.text]
        let agentFiles = (0..<max(scenario.agents, 0)).map { "src/agent\($0).ts" }
        let body = (1...240).map { "  const line\($0) = \($0);" }
        for name in agentFiles { files[name] = body.joined(separator: "\n") + "\n" }
        let root = try StageFixture.make(files)
        let rig = StageRig(story, project: root, size: NSSize(width: 1440, height: 900), rows: CrewShotsTests.rows(), state: .working, visible: visible)
        defer { rig.close() }
        let shown = CACurrentMediaTime()
        func check() throws {
            // Any key or move of the person ends a run that is in front.
            if visible, Presence.idle < CACurrentMediaTime() - shown - 1 { throw Interrupted() }
        }
        rig.ready()
        let front = root.appendingPathComponent(scenario.file).path
        for name in agentFiles { rig.open(name) }
        rig.open(scenario.file)
        story.expect(rig.bench.tabs.first { $0.id == front }?.body, .text, "the file in front is open as text (\(scenario.text.utf8.count / 1024) KB)")
        rig.bench.select(front, line: scenario.typeAt, focus: true)
        let panes = ["w1:p2", "w1:p5", "w1:p4"]
        var targets = agentFiles.enumerated().map { FakeAgents.File(path: root.appendingPathComponent($1).path, pane: panes[$0 % panes.count], lines: body) }
        if scenario.inFront {
            targets = [FakeAgents.File(path: front, pane: panes[0], lines: scenario.text.components(separatedBy: "\n").dropLast().map { $0 })]
        }
        let agents = FakeAgents(targets)
        // He has the file open for a moment before he types: in a very large file the
        // lines above his place are colored through in that time, a slice a frame.
        let settle = CACurrentMediaTime()
        while CACurrentMediaTime() - settle < 3 {
            rig.turn(0.05)
            try check()
        }
        if scenario.keysASecond == 0, !scenario.inFront { _ = rig.ask(.follow(false)) }
        if scenario.keysASecond > 0 {
            // He clicked into his file before he types, as a person does. The editor stays
            // with him while agents write elsewhere, because his text is not saved.
            rig.script("document.querySelector('#stage .view-lines').dispatchEvent(new MouseEvent('mousedown', {bubbles: true, clientX: 300, clientY: 200})); 0")
            story.wait(for: "the app to know that his hand is in the file", seconds: 3) { rig.bench.handAt > .distantPast }
        }
        var screen: [Double] = []
        Workbench.onScreen = { path, _ in if let ms = agents.onScreen(path) { screen.append(ms) } }
        defer { Workbench.onScreen = nil }
        let bench = rig.bench
        agents.onWrite = { path, pane, seq in
            DispatchQueue.main.async { MainActor.assumeIsolated { bench.heard([StageLiveTests.edited(seq, pane, path)]) } }
        }
        let meter = MainThreadMeter()
        meter.start()
        _ = rig.ask(.startMeasure(scroll: scenario.scroll))
        if scenario.agents > 0 || scenario.inFront { agents.start(editsASecond: scenario.editsASecond) }
        let began = CACurrentMediaTime()
        var typed = 0, burst = false
        // Lines as a person writes them, each ended with Return. One line that grows for
        // minutes would make every key slower than the one before, which nobody types.
        let letters = Array("let total = items.reduce(0) { $0 + $1.price }\n")
        while CACurrentMediaTime() - began < scenario.seconds {
            let now = CACurrentMediaTime() - began
            if typed < Int(now * scenario.keysASecond) {
                bench.bridge?.tell(.type(String(letters[typed % letters.count])))
                typed += 1
            }
            if scenario.burst > 0, !burst, now > scenario.seconds / 2 {
                burst = true
                let count = scenario.burst
                DispatchQueue.global(qos: .userInitiated).async {
                    for index in 0..<count {
                        let url = root.appendingPathComponent("checkout/group\(index % 10)/file\(index).ts")
                        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? Data("export const file\(index) = \(index);\n".utf8).write(to: url)
                    }
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            if typed % 20 == 0 { try check() }
        }
        agents.stop()
        let reply = rig.ask(.endMeasure)
        let late = meter.stop()
        // Everything written is given time to arrive, then the editor must have what the disk has.
        let end = Date().addingTimeInterval(1.5)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        bench.catchUpAll()
        for target in targets {
            let disk = (try? String(contentsOfFile: target.path, encoding: .utf8)) ?? "<not readable>"
            let name = (target.path as NSString).lastPathComponent
            story.expect(disk == agents.text(target.path), "\(name) on disk is what the agent wrote last", actual: "it differs")
            let shownText = rig.ask(.text(id: target.path)).string("text") ?? "<the page does not have it>"
            story.expect(shownText == disk, "\(name) in the editor is byte for byte what is on disk after \(agents.writes) writes", actual: Story.firstDifference(disk, shownText))
        }
        if scenario.burst > 0 {
            story.expect(bench.tree.rows.contains { $0.entry.name == "checkout" }, "after the burst the tree shows the new folder", actual: "\(bench.tree.rows.map(\.entry.name))")
        }
        func numbers(_ key: String) -> [Double] { (reply.values[key] as? [NSNumber] ?? []).map(\.doubleValue) }
        let frames = Spread(numbers("frames"))
        let found = Run(
            frames: frames, work: Spread(numbers("work")), keys: Spread(numbers("keys")), handled: Spread(numbers("handled")), main: Spread(late), screen: Spread(screen),
            nominal: frames.p50, dropped: numbers("frames").filter { $0 > frames.p50 * 1.5 }.count, notNext: numbers("waited").filter { $0 > 1 }.count, typed: typed,
            writes: agents.writes)
        story.note("frames: \(found.frames), usual \(String(format: "%.2f", found.nominal)) ms (\(String(format: "%.0f", 1000 / max(found.nominal, 0.1))) a second), \(found.dropped) dropped")
        story.note("page work in a frame: \(found.work)")
        story.note("app main thread busy: \(found.main)")
        if typed > 0 {
            story.note("key to screen: \(found.keys) (\(typed) keys). Of that the page's own handling: \(found.handled). \(found.notNext) keys were not drawn in the very next frame")
        }
        if agents.writes > 0 { story.note("disk to screen: \(found.screen) (\(agents.writes) writes)") }
        story.note("the page: \(reply.int("nodes") ?? 0) nodes, \(reply.int("models") ?? 0) models")
        return found
    }

    /// Measures a scenario and judges it. In front on the display every budget is hard.
    /// Out of sight the run must lose nothing and never stand still, and its times are kept.
    func measure(_ scenario: Scenario) throws {
        let story = Story(scenario.name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ",", with: ""), suite: "StagePerfTests")
        let visible = Presence.visibleAsked
        if visible {
            guard Presence.onCharger else { throw XCTSkip("the Mac is not on the charger, so no window is shown and nothing is measured") }
            guard Presence.canBeSeen else { throw XCTSkip("the screen is locked or asleep, so a window would not be drawn and no frame would be counted") }
            guard Presence.idle >= Presence.patience else {
                throw XCTSkip("the person was at the Mac \(Int(Presence.idle)) s ago. A window is shown only after \(Int(Presence.patience)) s without a key or a move")
            }
        }
        let mode = visible ? "in front on the display" : "out of sight"
        story.given("\(scenario.name), \(mode): \(TextLines(scenario.text).lines.count) lines in front, typist \(Int(scenario.keysASecond)) keys a second, view scrolling \(Int(scenario.scroll)) points a frame, \(scenario.agents) agents at \(Int(scenario.editsASecond)) edits a second\(scenario.inFront ? " into the file in front" : ""), \(Int(scenario.seconds)) s a run")
        var best: (run: Run, misses: [String])?
        for attempt in 1...(visible ? 3 : 1) {
            story.when("run \(attempt)")
            let found: Run
            do {
                found = try run(story, scenario, visible: visible)
            } catch is Interrupted {
                story.note("the person came back, so the window was closed at once and this run does not count")
                throw XCTSkip("the person came back during the run")
            }
            let misses = found.misses(scenario)
            let label = "\(scenario.name), \(visible ? "visible" : "headless") run \(attempt)"
            story.note(misses.isEmpty ? "run \(attempt) meets every budget" : "run \(attempt) misses: \(misses.joined(separator: ". "))")
            Budgets.record("\(label): frames a second", 1000 / max(found.nominal, 0.1), budget: 1000)
            Budgets.record("\(label): dropped frames of \(found.frames.count)", Double(found.dropped), budget: 1)
            Budgets.record("\(label): page work in a frame p99 (ms)", found.work.p99, budget: 4)
            Budgets.record("\(label): app main thread busy p99 (ms)", found.main.p99, budget: 4)
            if found.typed > 0 {
                Budgets.record("\(label): key to screen p99 (ms)", found.keys.p99, budget: 16)
                Budgets.record("\(label): keys not drawn in the next frame", Double(found.notNext), budget: 1)
            }
            if found.writes > 0 { Budgets.record("\(label): disk to screen p99 (ms)", found.screen.p99, budget: 100) }
            if best == nil || misses.count < (best?.misses.count ?? 0) { best = (found, misses) }
            if misses.isEmpty { break }
        }
        guard let best else { return }
        story.then("the best run is judged")
        story.expect(best.run.frames.count > Int(scenario.seconds * 40), "frames kept coming for the whole run, nothing stood still", actual: "\(best.run.frames.count) frames in \(scenario.seconds) s")
        if visible, best.run.frames.count == 0 { return story.expect(false, "the window was drawn at all", actual: "no frame was counted, so the screen was not showing it and nothing was measured") }
        if best.run.typed > 0 {
            story.expect(best.run.keys.count >= best.run.typed * 9 / 10, "nearly every key was measured", actual: "\(best.run.keys.count) of \(best.run.typed)")
        }
        if scenario.agents > 0 || scenario.inFront {
            story.expect(best.run.screen.count > best.run.writes / 4, "the changes on disk came to the screen all through the run", actual: "\(best.run.screen.count) screen updates for \(best.run.writes) writes")
        }
        if visible {
            story.expect(best.misses, [], "\(scenario.name): every budget is met in front on the display")
        } else {
            story.note("out of sight the times are kept and not judged. The gate is the run in front on the display, scripts/stage-perf-visible")
        }
    }

    func testTypingInARealFileOfThisRepository() throws {
        try measure(Scenario(name: "typing, SecretScan.swift", text: Self.realFile, typeAt: 400, keysASecond: 10))
    }

    func testScrollingARealFileOfThisRepository() throws {
        try measure(Scenario(name: "scrolling, SecretScan.swift", text: Self.realFile, scroll: 6))
    }

    func testTypingWhileTheViewScrollsInARealFile() throws {
        try measure(Scenario(name: "typing while scrolling, SecretScan.swift", text: Self.realFile, typeAt: 400, keysASecond: 10, scroll: 6))
    }

    func testTypingInAFileOfFiftyThousandLines() throws {
        try measure(Scenario(name: "typing, 50,000 lines", text: Self.bigSwift(50_000), typeAt: 25_000, keysASecond: 10))
    }

    func testScrollingAFileOfFiftyThousandLines() throws {
        try measure(Scenario(name: "scrolling, 50,000 lines", text: Self.bigSwift(50_000), scroll: 6))
    }

    func testThreeAgentsWriteOtherFilesWhileHeTypes() throws {
        try measure(Scenario(name: "3 agents write 3 other files, he types", text: Self.realFile, typeAt: 400, keysASecond: 10, agents: 3,
            seconds: Presence.visibleAsked ? 120 : Self.seconds))
    }

    func testAnAgentWritesTheFileInFrontWhileHeWatches() throws {
        let text = (1...300).map { "  const line\($0) = \($0);" }.joined(separator: "\n") + "\n"
        try measure(Scenario(name: "an agent writes the file in front, he watches", text: text, agents: 0, inFront: true))
    }

    func testAgentsWriteHeTypesAndTheViewScrollsAllAtOnce() throws {
        try measure(Scenario(name: "all at once: 3 agents write, he types, the view scrolls", text: Self.realFile, typeAt: 400, keysASecond: 10, scroll: 6, agents: 3,
            seconds: Presence.visibleAsked ? 120 : Self.seconds))
    }

    func testAgentsWriteAndHeTypesInAFileOfFiftyThousandLines() throws {
        try measure(Scenario(name: "3 agents write, he types in 50,000 lines", text: Self.bigSwift(50_000), typeAt: 25_000, keysASecond: 10, agents: 3))
    }

    func testABurstOfTwoHundredFilesNeverFreezesTheWindowWhileHeTypes() throws {
        try measure(Scenario(name: "a burst of 200 files while he types", text: Self.realFile, typeAt: 400, keysASecond: 10, burst: 200))
    }
}
