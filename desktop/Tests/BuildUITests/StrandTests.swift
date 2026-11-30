import AppKit
import SwiftUI
import XCTest

@testable import BuildCore
@testable import BuildUI

@MainActor
final class StrandTests: XCTestCase {
    let master = CGRect(x: 10, y: 38, width: 800, height: 850)
    let detail = CGRect(x: 820, y: 38, width: 300, height: 850)

    func space(detail: CGRect? = nil) -> StrandSpace {
        StrandSpace(master: master, detail: detail, column: CGRect(x: 1180, y: 80, width: 300, height: 800))
    }

    func card(_ y: CGFloat) -> CGRect { CGRect(x: 1192, y: y, width: 280, height: 90) }

    func testStrandsStayInTheGaps() {
        for detail in [nil, detail] {
            let space = space(detail: detail)
            for y in stride(from: CGFloat(-600), through: 1600, by: 50) {
                for other in [CGFloat(90), 400, 780] {
                    for points in [space.path(to: card(y)), space.path(from: card(y), to: card(other))] {
                        for p in points {
                            XCTAssertFalse(master.insetBy(dx: 1, dy: 1).contains(p), "\(p)")
                            if let detail { XCTAssertFalse(detail.insetBy(dx: 1, dy: 1).contains(p), "\(p)") }
                            XCTAssertLessThanOrEqual(p.x, 1192.01)
                            XCTAssert((38...895).contains(p.y), "\(p)")
                        }
                    }
                }
            }
        }
    }

    func testEveryStrandSharesTheStem() {
        let a = Measured(space().path(to: card(90))), b = Measured(space().path(to: card(780)))
        XCTAssertEqual(a.at(0), b.at(0))
        XCTAssertEqual(a.points[1], b.points[1])
    }

    func field() -> StrandField {
        let field = StrandField()
        let rows = RowState.allCases.enumerated().map { index, state in
            AgentRow(
                id: "p\(index)", number: index + 1, name: "a", task: "", prompt: "", state: state, activity: "",
                since: Date(), repo: "", branch: "", question: nil)
        }
        field.follow(rows)
        var ports = ["@master": master, "@column": CGRect(x: 1180, y: 80, width: 300, height: 800)]
        for index in rows.indices { ports["p\(index)"] = card(90 + CGFloat(index) * 300) }
        field.place(ports)
        return field
    }

    func testItSleepsWhenNothingMoves() {
        let field = field()
        let now = StrandField.now
        XCTAssertFalse(field.advance(now))
        field.send(Pulse(id: 1, from: .master, to: .agent("p0"), kind: .prompt, length: 0.3))
        XCTAssertTrue(field.advance(now + 0.2))
        XCTAssertTrue(field.advance(now + 1.3))
        var at = now + 1.3
        while field.advance(at) { at += 0.1; XCTAssertLessThan(at, now + 6) }
        XCTAssertEqual(field.outside.below, 2)
    }

    func testDrawingIsPureAndGoneCardsAreSafe() {
        let field = field()
        field.send(Pulse(id: 1, from: .agent("p0"), to: .agent("p1"), kind: .message, length: 0.3))
        field.send(Pulse(id: 2, from: .agent("gone"), to: .master, kind: .report, length: 0.3))
        let now = StrandField.now + 0.6
        for dark in [true, false] {
            for still in [true, false] {
                let once = StrandScene.vertices(field, now: now, dark: dark, still: still)
                XCTAssertFalse(once.isEmpty)
                XCTAssertEqual(once, StrandScene.vertices(field, now: now, dark: dark, still: still))
                for vertex in once { XCTAssert(vertex.position.x.isFinite && vertex.position.y.isFinite) }
            }
        }
        field.place([:])
        XCTAssertTrue(StrandScene.vertices(field, now: now, dark: true, still: false).isEmpty)
        XCTAssertEqual(MemoryLayout<StrandVertex>.stride, 48)
    }

    /// A slow pulse is a stream: its brightest part is long, not a ball.
    func testAStreamHasNoBall() {
        let field = field()
        field.send(Pulse(id: 1, from: .master, to: .agent("p0"), kind: .prompt, length: 0.4))
        let start = field.queue.alive[0].start
        let rest = StrandScene.vertices(field, now: start - 1, dark: true, still: false)
        let lit = StrandScene.vertices(field, now: start + 0.6, dark: true, still: false)
        let core = lit.dropFirst(rest.count).filter { $0.soft == Float(Theme.Stroke.pulse) / 2 }.map { $0.color.w }
        let peak = core.max() ?? 0
        XCTAssertGreaterThan(Double(core.filter { $0 > peak * 0.6 }.count) / Double(core.count), 0.4)
    }
}
