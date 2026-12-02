import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

@MainActor
final class StrandTests: XCTestCase {
    let pane = CGRect(x: 18, y: 280, width: 1404, height: 500)
    let row = CGRect(x: 18, y: 83, width: 1404, height: 122)

    var space: StrandSpace { StrandSpace(orchestrator: pane, row: row) }

    func card(_ index: Int) -> CGRect { CGRect(x: 30 + CGFloat(index) * 140, y: 83, width: 128, height: 122) }

    func testStrandsStayInTheGaps() {
        for x in stride(from: CGFloat(-800), through: 2200, by: 60) {
            let one = CGRect(x: x, y: 83, width: 128, height: 122)
            for p in space.path(to: one) {
                XCTAssert((row.maxY - 0.01...pane.minY + 0.01).contains(p.y), "\(p)")
                XCTAssert((row.minX - 0.01...row.maxX + 0.01).contains(p.x), "\(p)")
            }
            for p in space.path(from: one, to: card(4)) {
                // Under the logo and the window's own buttons.
                XCTAssert((39...row.minY + 0.01).contains(p.y), "over the row: \(p)")
            }
        }
    }

    func testEveryStrandLeavesFromOnePort() {
        let a = space.path(to: card(0)), b = space.path(to: card(9))
        XCTAssertEqual(a[0], b[0])
        XCTAssertEqual(a[0], CGPoint(x: pane.midX, y: pane.minY))
        XCTAssertEqual(a.last, CGPoint(x: card(0).midX, y: card(0).maxY))
    }

    func testWhatThePersonSaysRunsUpTheEdges() {
        for left in [true, false] {
            let line = OrbitRing.rise(pane, 18, left: left)
            XCTAssertEqual(line.first, CGPoint(x: pane.midX, y: pane.maxY))
            XCTAssertEqual(line.last, CGPoint(x: pane.midX, y: pane.minY))
            for p in line {
                XCTAssertTrue(pane.insetBy(dx: -0.01, dy: -0.01).contains(p))
                XCTAssertFalse(pane.insetBy(dx: 18, dy: 18).contains(p), "never over text: \(p)")
            }
        }
    }

    func field() -> StrandField {
        let field = StrandField()
        let rows = RowState.allCases.enumerated().map { index, state in
            AgentRow(
                id: "p\(index)", number: index + 1, name: "a", task: "", prompt: "", state: state, activity: "",
                since: Date(), repo: "", branch: "", question: nil)
        }
        field.follow(rows)
        field.place(space, cards: Dictionary(uniqueKeysWithValues: rows.indices.map { ("p\($0)", card($0)) }))
        return field
    }

    /// Ticks a second apart still bring the stage on: each catches up a quarter
    /// of a second, not the twentieth of the first cap, so a late tick costs
    /// little. A second tick at the same moment still moves nothing (B62).
    func testALateTickCatchesUp() {
        let field = StrandField()
        var moved: [Double] = []
        field.moveStage = { step in moved.append(step); return true }
        _ = field.advance(10)
        moved = []
        _ = field.advance(11)
        _ = field.advance(11)
        _ = field.advance(11 + 1.0 / 120)
        XCTAssertEqual(moved.count, 3)
        XCTAssertEqual(moved[0], 0.25, accuracy: 1e-9)
        XCTAssertEqual(moved[1], 0, accuracy: 1e-9)
        XCTAssertEqual(moved[2], 1.0 / 120, accuracy: 1e-9)
    }

    /// A window that can not be seen rests, also while the stage would move: no link
    /// runs, and only a wake gives a tick.
    func testAWindowNobodySeesRests() {
        let field = StrandField()
        field.moveStage = { _ in true }
        let view = StrandView(field: field)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        let ticks = StrandView.ticks.count
        field.wake()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertFalse(window.occlusionState.contains(.visible))
        XCTAssertFalse(view.runsWithTheDisplay)
        XCTAssertLessThanOrEqual(StrandView.ticks.count - ticks, 2)
    }

    func testItSleepsWhenNothingMoves() {
        let field = field()
        // What circles has its own test.
        Preferences.lights = false
        defer { Preferences.lights = true }
        let now = StrandField.now
        for _ in 0..<600 where field.advance(now) {}
        XCTAssertFalse(field.advance(now))
        field.send(Pulse(id: 1, from: .master, to: .agent("p0"), kind: .prompt, length: 0.3))
        XCTAssertTrue(field.advance(now + 0.2))
        var at = now + 2.8
        while field.advance(at), at < now + 10 { at += 0.1; XCTAssertLessThan(at, now + 9) }
        field.sayFromPerson(length: 0.3)
        XCTAssertEqual(field.queue.alive.count, 2)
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
        field.place(StrandSpace(), cards: [:])
        XCTAssertTrue(StrandScene.vertices(field, now: now, dark: true, still: false).isEmpty)
        XCTAssertEqual(MemoryLayout<StrandVertex>.stride, 48)
    }

    /// A slow pulse is a stream: its brightest part is long, not a ball.
    func testAStreamHasNoBall() {
        let field = field()
        field.send(Pulse(id: 1, from: .master, to: .agent("p0"), kind: .prompt, length: 0.4))
        let start = field.queue.alive[0].start
        let rest = StrandScene.vertices(field, now: start - 1, dark: true, still: false)
        let lit = StrandScene.vertices(field, now: start + 1.5, dark: true, still: false)
        let core = lit.dropFirst(rest.count).filter { $0.soft == Float(Theme.Strand.stream[2].width / 2) }.map { $0.color.w }
        let peak = core.max() ?? 0
        XCTAssertGreaterThan(Double(core.filter { $0 > peak * 0.6 }.count) / Double(core.count), 0.4)
    }

    func testTheRendererDrawsWhatTheWindowShows() throws {
        guard let renderer = StrandRenderer(device: MTLCreateSystemDefaultDevice()) else { throw XCTSkip("no GPU") }
        for dark in [true, false] {
            let field = field()
            let begin = StrandField.now
            _ = field.advance(begin)
            field.send(Pulse(id: 1, from: .master, to: .agent("p2"), kind: .prompt, length: 0.42))
            field.sayFromPerson(length: 0.3)
            let frame = StrandRenderer.Frame(
                size: CGSize(width: 1440, height: 820), scale: 1, now: begin + 1.3, dark: dark, still: false)
            let image = try XCTUnwrap(renderer.image(field, frame))
            XCTAssertEqual(image.width, 1440)
            let data = try XCTUnwrap(image.dataProvider?.data as Data?)
            XCTAssertGreaterThan(stride(from: 3, to: data.count, by: 4).filter { data[$0] > 8 }.count, 1500)
        }
    }

    func testOneThatLeavesDrawsItsStrandBack() {
        let field = field()
        let now = StrandField.now
        _ = field.advance(now)
        field.follow([])
        XCTAssertEqual(field.leaving.count, RowState.allCases.count)
        XCTAssertFalse(StrandScene.vertices(field, now: now + 0.2, dark: true, still: false).isEmpty)
        _ = field.advance(now + 2)
        XCTAssertTrue(field.leaving.isEmpty)
    }

    func testTheLightKeepsItsPaceAndItsPlace() {
        let field = field()
        var now = StrandField.now
        _ = field.advance(now)
        let id = field.states.first { $0.value == .working }!.key
        for _ in 0..<240 { now += 1.0 / 60; _ = field.advance(now) }
        let orbit = field.orbits[id]!
        XCTAssertEqual(orbit.strength, 1)
        let way = OrbitRing.length(orbit.card, orbit.radius)
        now += 1.0 / 60
        _ = field.advance(now)
        var moved = field.orbits[id]!.head - orbit.head
        if moved < 0 { moved += 1 }
        XCTAssertEqual(moved * way, Theme.Orbit.card / 60, accuracy: 0.2)
        // Another size moves no head more than its pace does.
        let before = field.orbits[id]!.head
        field.place(space, cards: field.ends.merging([id: field.ends[id]!.insetBy(dx: 20, dy: 10)]) { $1 })
        now += 1.0 / 60
        _ = field.advance(now)
        var jump = field.orbits[id]!.head - before
        if jump < 0 { jump += 1 }
        XCTAssertLessThan(jump * way, 5)
        XCTAssertEqual(field.orbits.count, 1, "only what works")
        field.follow([])
        for _ in 0..<200 { now += 1.0 / 60; _ = field.advance(now) }
        XCTAssertTrue(field.orbits.isEmpty)
    }

    func testTheBandIsClosedAndEven() {
        for rect in [CGRect(x: 0, y: 0, width: 280, height: 90), CGRect(x: 5, y: 7, width: 31, height: 30), pane] {
            let band = OrbitRing.band(rect, 15, reach: 18)
            XCTAssertFalse(band.isEmpty)
            XCTAssertLessThanOrEqual(band.count * MemoryLayout<OrbitVertex>.stride, 4096)
            XCTAssertEqual(Double(band.last!.along), OrbitRing.length(rect, 15), accuracy: 0.1)
            XCTAssertEqual(band[0].position.x, band[band.count - 2].position.x, accuracy: 0.01)
            XCTAssertEqual(band[0].position.y, band[band.count - 2].position.y, accuracy: 0.01)
            let along = stride(from: 0, to: band.count, by: 2).map { band[$0].along }
            XCTAssertEqual(along, along.sorted())
        }
        XCTAssertTrue(OrbitRing.band(.zero, 15, reach: 18).isEmpty)
        XCTAssertEqual(MemoryLayout<OrbitVertex>.stride, 16)
        XCTAssertEqual(MemoryLayout<OrbitLight>.stride, 80)
    }
}
