import XCTest

@testable import OrchestratorCore

final class TrafficTests: XCTestCase {
    func entry(_ kind: JournalEntry.Kind, _ pane: String = "a", from: String? = nil, text: String? = nil) -> JournalEntry {
        JournalEntry(seq: 1, atMs: 1, kind: kind, paneID: pane, text: text, fromPaneID: from)
    }

    func testEveryKindHasItsDirection() {
        let cases: [(JournalEntry, Pulse.Kind?, Pulse.End, Pulse.End)] = [
            (entry(.spawned), .spawn, .master, .agent("a")),
            (entry(.prompted), .prompt, .master, .agent("a")),
            (entry(.prompted, from: "m"), .prompt, .master, .agent("a")),
            (entry(.prompted, from: "b"), .message, .agent("b"), .agent("a")),
            (entry(.prompted, "m", from: "b"), .message, .agent("b"), .master),
            (entry(.asked), .question, .agent("a"), .master),
            (entry(.answered), .answer, .master, .agent("a")),
            (entry(.finished), .report, .agent("a"), .master),
            (entry(.read, from: "m"), .read, .agent("a"), .master),
            (entry(.closed), .close, .master, .agent("a")),
        ]
        for (entry, kind, from, to) in cases {
            let pulse = Traffic.pulse(entry, master: "m")
            XCTAssertEqual(pulse?.kind, kind)
            XCTAssertEqual(pulse?.from, from)
            XCTAssertEqual(pulse?.to, to)
        }
        XCTAssertEqual(Traffic.pulse(entry(.finished), master: "m", failed: ["a"])?.kind, .failure)
        for silent in [entry(.working), entry(.other), entry(.prompted, from: "a"), entry(.asked, "m")] {
            XCTAssertNil(Traffic.pulse(silent, master: "m"))
        }
    }

    func testLongTextsAreLongerStreams() {
        XCTAssertLessThan(Traffic.length("go"), Traffic.length(String(repeating: "word ", count: 100)))
        XCTAssertLessThanOrEqual(Traffic.length(String(repeating: "w", count: 1_000_000)), 0.43)
    }

    func testAtMostEightAreAlive() {
        var queue = PulseQueue()
        for id in 0..<200 {
            queue.add(Pulse(id: UInt64(id), from: .master, to: .agent("\(id)"), kind: .prompt, length: 0.2), at: 0)
            XCTAssertLessThanOrEqual(queue.alive.count, PulseQueue.most)
        }
        XCTAssertLessThanOrEqual(queue.waiting.count, 24)
        var now = 0.0
        while !queue.isEmpty { now += 0.1; queue.drop(at: now); XCTAssertLessThan(now, 30) }
    }

    func testTheSameWayMergesAndGoneAgentsLoseTheirs() {
        var queue = PulseQueue()
        for id in 0..<5 {
            queue.add(Pulse(id: UInt64(id), from: .master, to: .agent("a"), kind: .prompt, length: 0.2), at: 0.01)
        }
        XCTAssertEqual(queue.alive.count, 1)
        XCTAssertGreaterThan(queue.alive[0].pulse.length, 0.3)
        queue.keep([])
        XCTAssertTrue(queue.isEmpty)
    }
}
