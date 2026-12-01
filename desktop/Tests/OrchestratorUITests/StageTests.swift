import CoreGraphics
import XCTest

@testable import OrchestratorUI

final class StageTests: XCTestCase {
    func testEverythingStandsInTheWindowAndNothingOverlaps() {
        for width in [CGFloat(440), 900, 1440, 5120] {
            for height in [CGFloat(326), 480, 900, 2880] {
                for share in [CGFloat(0), 0.3, 1] {
                    let room = Stage.Room(edge: 10, chrome: 34, over: 4 * share, under: 24 * share, gap: 8)
                    let stage = Stage(size: CGSize(width: width, height: height), room: room, rowHeight: 30 * share, barHeight: 41)
                    XCTAssertLessThanOrEqual(stage.row.maxY, stage.orchestrator.minY + 0.01)
                    XCTAssertLessThanOrEqual(stage.orchestrator.maxY, stage.bar.minY)
                    XCTAssertLessThanOrEqual(stage.bar.maxY, height)
                    XCTAssertGreaterThanOrEqual(stage.row.minY, 34)
                    if share == 0 { XCTAssertEqual(stage.orchestrator.minY, 34) }
                }
            }
        }
    }

    /// One that asks comes to the front, where not all are in sight. The others
    /// make room softly and none jumps.
    func testOneThatMovesToTheFrontMakesNoOtherJump() {
        var motion = RowMotion()
        let ids = (0..<8).map { "a\($0)" }
        motion.follow(ids, inner: 1402, height: 122, animated: true)
        motion.follow(["a5"] + ids.filter { $0 != "a5" }, inner: 1402, height: 122, animated: true)
        var last: [String: CGRect] = [:], largest: CGFloat = 0
        for _ in 0..<900 {
            let places = motion.places(inner: 1402, full: 122)
            XCTAssertLessThanOrEqual(overlaps(places), 0.001)
            for place in places where place.id != "a5" && !place.id.hasPrefix(RowMotion.trace) {
                if let before = last[place.id] { largest = max(largest, abs(before.minX - place.frame.minX)) }
                last[place.id] = place.frame
            }
            _ = motion.advance(1.0 / 120)
        }
        XCTAssertLessThan(largest, 7)
        XCTAssertEqual(motion.items.map(\.id), ["a5", "a0", "a1", "a2", "a3", "a4", "a6", "a7"])
        XCTAssertTrue(motion.isAtRest)
    }

    func testTenAgentsFitInOneRow() {
        XCTAssertEqual(Stage.cardWidth(count: 10, inner: 1440 - 2 * 19), 133, accuracy: 0.01)
        XCTAssertEqual(Stage.cardWidth(count: 10, inner: 1180 - 2 * 19), 107, accuracy: 0.01)
        for inner in stride(from: CGFloat(990), through: 5000, by: 37) {
            let width = Stage.cardWidth(count: 10, inner: inner)
            XCTAssertLessThanOrEqual(width * 10 + Stage.cardGap(10) * 9, inner + 0.001)
        }
        // Below that the row scrolls, and says so by its room.
        XCTAssertEqual(Stage.cardWidth(count: 40, inner: 1400), Stage.narrowest)
        XCTAssertEqual(Stage.cardWidth(count: 1, inner: 1400), Stage.widest)
    }

    private func overlaps(_ places: [RowMotion.Place]) -> CGFloat {
        zip(places, places.dropFirst()).map { $0.frame.maxX - $1.frame.minX }.max() ?? 0
    }

    /// Ten join one after the other, as fast as a person could start them.
    func testTenJoinSoftlyAndNeverOverlap() {
        let inner: CGFloat = 1404
        var motion = RowMotion()
        motion.follow([], inner: inner, height: 120, animated: true)
        var last: [String: CGRect] = [:]
        var largest: CGFloat = 0
        var ids: [String] = []
        var time = 0.0
        while time < 9 {
            if ids.count < 10, time >= Double(ids.count) * 0.5 {
                ids.append("a\(ids.count)")
                motion.follow(ids, inner: inner, height: 120, animated: true)
            }
            _ = motion.advance(1.0 / 120)
            time += 1.0 / 120
            let places = motion.places(inner: inner, full: 120)
            XCTAssertLessThanOrEqual(overlaps(places), 0.001)
            for place in places {
                XCTAssert((-0.01...inner + 0.01).contains(place.frame.minX) && place.frame.maxX <= inner + 0.01)
                if let before = last[place.id] {
                    largest = max(largest, abs(before.minX - place.frame.minX), abs(before.width - place.frame.width))
                }
                last[place.id] = place.frame
            }
        }
        XCTAssertLessThan(largest, 7)
        XCTAssertTrue(motion.isAtRest, "it ends")
        XCTAssertEqual(motion.places(inner: inner, full: 120).map(\.opacity), Array(repeating: 1, count: 10))
    }

    func testOneThatLeavesMakesRoomSoftly() {
        var motion = RowMotion()
        motion.follow(["a", "b", "c"], inner: 1404, height: 120, animated: true)
        XCTAssertTrue(motion.isAtRest, "what was there at the start does not move in")
        motion.follow(["a", "c"], inner: 1404, height: 120, animated: true)
        XCTAssertEqual(motion.items.map(\.id), ["a", "b", "c"])
        var steps = 0
        while motion.advance(1.0 / 120), steps < 1200 {
            steps += 1
            XCTAssertLessThanOrEqual(overlaps(motion.places(inner: 1404, full: 120)), 0.001)
        }
        XCTAssertEqual(motion.items.map(\.id), ["a", "c"])
        motion.follow([], inner: 1404, height: 120, animated: true)
        while motion.advance(1.0 / 120), steps < 3000 { steps += 1 }
        XCTAssertEqual(motion.height.value, 0, "the room goes back to the orchestrator")
    }

    func testOneThatComesBackWhileLeavingIsNotTwice() {
        var motion = RowMotion()
        motion.follow(["a", "b"], inner: 1404, height: 120, animated: true)
        motion.follow(["a"], inner: 1404, height: 120, animated: true)
        for _ in 0..<20 { _ = motion.advance(1.0 / 120) }
        motion.follow(["a", "b"], inner: 1404, height: 120, animated: true)
        XCTAssertEqual(motion.items.map(\.id), ["a", "b"])
        for _ in 0..<1200 { _ = motion.advance(1.0 / 120) }
        XCTAssertTrue(motion.isAtRest)
    }

    func testManyScroll() {
        var motion = RowMotion()
        motion.follow((0..<40).map { "a\($0)" }, inner: 900, height: 120, animated: true)
        XCTAssertGreaterThan(motion.scrollRoom(inner: 900), 1000)
        motion.scroll = .greatestFiniteMagnitude
        XCTAssertEqual(motion.places(inner: 900, full: 120).last!.frame.maxX, 900, accuracy: 0.5)
        XCTAssertEqual(RowMotion().scrollRoom(inner: 900), 0)
    }

    /// Any frame time ends at the same place, and none overshoots.
    func testASpringIsTheSameAtAnyFrameRate() {
        for rate in [30.0, 60, 120] {
            var spring = Spring(0, pull: RowMotion.pull)
            spring.target = 100
            for _ in 0..<Int(rate) {
                spring.step(1 / rate, close: 0.01)
                XCTAssertLessThanOrEqual(spring.value, 100)
            }
            XCTAssertEqual(spring.value, 76.9, accuracy: 0.2)
        }
    }
}
