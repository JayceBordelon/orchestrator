import AppKit
import Metal
import SwiftUI
import XCTest

@testable import BuildCore
@testable import BuildUI

@MainActor
final class StrandTests: XCTestCase {
    let pane = CGRect(x: 18, y: 280, width: 1404, height: 500)
    let row = CGRect(x: 18, y: 74, width: 1404, height: 122)

    var space: StrandSpace { StrandSpace(orchestrator: pane, row: row) }

    func card(_ index: Int) -> CGRect { CGRect(x: 30 + CGFloat(index) * 140, y: 74, width: 128, height: 122) }

    func testStrandsStayInTheGaps() {
        for x in stride(from: CGFloat(-800), through: 2200, by: 60) {
            let one = CGRect(x: x, y: 74, width: 128, height: 122)
            for p in space.path(to: one) {
                XCTAssert((row.maxY - 0.01...pane.minY + 0.01).contains(p.y), "\(p)")
                XCTAssert((row.minX - 0.01...row.maxX + 0.01).contains(p.x), "\(p)")
            }
            for p in space.path(from: one, to: card(4)) {
                XCTAssert((Stage.chrome...row.minY + 0.01).contains(p.y), "over the row: \(p)")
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

    func testItSleepsWhenNothingMoves() {
        let field = field()
        // What circles has its own test.
        Preferences.glow = false
        defer { Preferences.glow = true }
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
        let core = lit.dropFirst(rest.count).filter { $0.soft == Float(Theme.Stroke.pulse) / 2 }.map { $0.color.w }
        let peak = core.max() ?? 0
        XCTAssertGreaterThan(Double(core.filter { $0 > peak * 0.6 }.count) / Double(core.count), 0.4)
    }

    /// The scene as the GPU draws it, into a texture. `ORCHESTRATOR_RT_UI_SHOTS=dir`
    /// keeps the steps of one prompt, a message and a question.
    func testTheSceneDrawsInATexture() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("no GPU")
        }
        let library = try device.makeLibrary(source: StrandView.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "strand_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "strand_fragment")
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        for dark in [true, false] {
            let field = field()
            let begin = StrandField.now
            field.send(Pulse(id: 1, from: .master, to: .agent("p2"), kind: .prompt, length: 0.42))
            field.send(Pulse(id: 2, from: .agent("p0"), to: .agent("p1"), kind: .message, length: 0.3))
            for step in 1...6 {
                let vertices = StrandScene.vertices(
                    field, now: begin + Double(step) * 0.5, dark: dark, still: false)
                let options = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: 1500, height: 900, mipmapped: false)
                options.usage = .renderTarget
                options.storageMode = .shared
                let texture = try XCTUnwrap(device.makeTexture(descriptor: options))
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = texture
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = dark
                    ? MTLClearColorMake(0.03, 0.10, 0.11, 1) : MTLClearColorMake(0.85, 0.92, 0.91, 1)
                let buffer = try XCTUnwrap(queue.makeCommandBuffer())
                let encoder = try XCTUnwrap(buffer.makeRenderCommandEncoder(descriptor: pass))
                encoder.setRenderPipelineState(pipeline)
                let data = device.makeBuffer(
                    bytes: vertices, length: vertices.count * MemoryLayout<StrandVertex>.stride)
                encoder.setVertexBuffer(data, offset: 0, index: 0)
                var place = SIMD4<Float>(1500, 900, 0, 0)
                encoder.setVertexBytes(&place, length: 16, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
                encoder.endEncoding()
                buffer.commit()
                buffer.waitUntilCompleted()
                XCTAssertEqual(buffer.status, .completed)
                var bytes = [UInt8](repeating: 0, count: 1500 * 900 * 4)
                texture.getBytes(
                    &bytes, bytesPerRow: 6000, from: MTLRegionMake2D(0, 0, 1500, 900), mipmapLevel: 0)
                let background = Array(bytes[0..<4])
                XCTAssert(stride(from: 0, to: bytes.count, by: 4).contains { Array(bytes[$0..<$0 + 4]) != background })
                guard let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] else { continue }
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                let provider = CGDataProvider(data: Data(bytes) as CFData)!
                let image = CGImage(
                    width: 1500, height: 900, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 6000,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
                let crop = image.cropping(to: CGRect(x: 0, y: 30, width: 1500, height: 300))!
                try NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: "\(directory)/strands-\(dark ? "dark" : "light")-\(step).png"))
            }
        }
    }

    func testOneThatLeavesDrawsItsStrandBack() {
        let field = field()
        let now = StrandField.now
        _ = field.advance(now)
        field.follow([])
        XCTAssertEqual(field.leaving.count, 5)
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

    /// AppKit never gives back what a glass view cost, so none is made twice.
    func testGlassIsUsedAgain() {
        struct Shown: View {
            let on: Bool
            var body: some View { VStack { if on { ClearGlass(radius: 9).frame(width: 40, height: 20) } } }
        }
        let host = NSHostingView(rootView: Shown(on: true))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        for turn in 0..<40 {
            host.rootView = Shown(on: turn % 2 == 0)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let made = ClearGlass.Spare.made
        for turn in 0..<40 {
            host.rootView = Shown(on: turn % 2 == 0)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(ClearGlass.Spare.made, made)
    }
}
