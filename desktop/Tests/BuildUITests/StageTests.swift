import CoreGraphics
import XCTest

@testable import BuildUI

final class StageTests: XCTestCase {
    func testEverythingStandsInTheWindowAndNothingOverlaps() {
        for width in [CGFloat(900), 1180, 1440, 1728, 2560, 5120] {
            for height in [CGFloat(480), 600, 900, 1440, 2880] {
                for bar in [CGFloat(51), 120, 180] {
                    let size = CGSize(width: width, height: height)
                    let full = min(Stage.tallestRow(size, bar: bar), 140)
                    for share in [CGFloat(0), 0.3, 1] {
                        let stage = Stage(size: size, rowHeight: full * share, barHeight: bar)
                        let (row, pane, box) = (stage.row(full: full), stage.orchestrator(full: full), stage.bar)
                        XCTAssertLessThanOrEqual(row.maxY, pane.minY + 0.01)
                        XCTAssertLessThanOrEqual(pane.maxY, box.minY)
                        XCTAssertLessThanOrEqual(box.maxY, height)
                        XCTAssertGreaterThanOrEqual(row.minY, Stage.chrome)
                        if height >= 600, bar <= 120 { XCTAssertGreaterThan(pane.height, 100) }
                        if share == 0 { XCTAssertEqual(pane.minY, Stage.chrome) }
                    }
                }
            }
        }
    }

    func testTenAgentsFitInOneRow() {
        XCTAssertEqual(Stage.cardWidth(count: 10, inner: 1440 - 2 * Stage.edge), 129)
        XCTAssertEqual(Stage.cardWidth(count: 10, inner: 1180 - 2 * Stage.edge), 103)
        for inner in stride(from: CGFloat(990), through: 5000, by: 37) {
            let width = Stage.cardWidth(count: 10, inner: inner)
            XCTAssertLessThanOrEqual(width * 10 + Stage.cardGap * 9, inner)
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

    /// A question gets two shares, the others give room, nothing overlaps.
    func testACardThatAsksGetsWiderSoftly() {
        let ids = (0..<7).map { "a\($0)" }
        var motion = RowMotion()
        motion.follow(ids, inner: 1404, height: 120, animated: true)
        let before = motion.places(inner: 1404, full: 120)
        motion.follow(ids, wide: ["a2"], inner: 1404, height: 120, animated: true)
        var largest: CGFloat = 0
        var last = before
        while motion.advance(1.0 / 120) {
            let now = motion.places(inner: 1404, full: 120)
            XCTAssertLessThanOrEqual(overlaps(now), 0.001)
            XCTAssertLessThanOrEqual(now.last!.frame.maxX, 1404.01)
            for (a, b) in zip(last, now) { largest = max(largest, abs(a.frame.minX - b.frame.minX)) }
            last = now
        }
        XCTAssertLessThan(largest, 7)
        XCTAssertEqual(last[2].frame.width, last[0].frame.width * 2, accuracy: 1)
        XCTAssertLessThan(last[0].frame.width, before[0].frame.width)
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
            XCTAssertEqual(spring.value, 85.3, accuracy: 0.2)
        }
    }
}
