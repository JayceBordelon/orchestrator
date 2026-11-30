import AppKit
import Metal
import SwiftUI
import XCTest

@testable import BuildCore
@testable import BuildUI

@MainActor
final class StrandTests: XCTestCase {
    let master = CGRect(x: 10, y: 38, width: 800, height: 850)
    let detail = CGRect(x: 820, y: 38, width: 300, height: 850)

    func space(detail: CGRect? = nil) -> StrandSpace {
        StrandSpace(master: master, detail: detail, column: CGRect(x: 1180, y: 80, width: 300, height: 800), right: 1550)
    }

    func card(_ y: CGFloat) -> CGRect { CGRect(x: 1192, y: y, width: 280, height: 90) }

    func testStrandsStayInTheGaps() {
        for detail in [nil, detail] {
            let space = space(detail: detail)
            for y in stride(from: CGFloat(-600), through: 1600, by: 50) {
                for other in [CGFloat(90), 400, 780] {
                    for p in space.path(from: card(y), to: card(other)) {
                        XCTAssert((1472...1546.01).contains(p.x), "outside on the right: \(p)")
                    }
                    for points in [space.path(to: card(y))] {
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
        var ports = ["@master": master, "@right": CGRect(x: 1180, y: 38, width: 370, height: 850), "@column": CGRect(x: 1180, y: 80, width: 300, height: 800)]
        for index in rows.indices { ports["p\(index)"] = card(90 + CGFloat(index) * 300) }
        field.place(ports)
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
        XCTAssertTrue(field.advance(now + 2.8))
        var at = now + 2.8
        while field.advance(at), at < now + 10 { at += 0.1; XCTAssertLessThan(at, now + 9) }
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
                let crop = image.cropping(to: CGRect(x: 780, y: 60, width: 460, height: 840))!
                try NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: "\(directory)/strands-\(dark ? "dark" : "light")-\(step).png"))
            }
        }
    }

    /// Sorting moves the cards at once, and no end jumps.
    func testEndsNeverJump() {
        let field = field()
        Preferences.glow = false
        defer { Preferences.glow = true }
        var now = StrandField.now
        for _ in 0..<300 { now += 1.0 / 120; _ = field.advance(now) }
        var ports = field.ports
        ports["p0"] = card(700)
        ports["p1"] = card(90)
        field.place(ports)
        var last = field.ends["p0"]!.midY
        XCTAssertNotEqual(last, 745)
        var most: CGFloat = 0, steps = 0
        while field.advance(now), steps < 600 {
            now += 1.0 / 120
            steps += 1
            most = max(most, abs(field.ends["p0"]!.midY - last))
            XCTAssertLessThanOrEqual(field.ends["p0"]!.midY, 745.5, "no overshoot")
            last = field.ends["p0"]!.midY
        }
        XCTAssertEqual(last, 745, accuracy: 0.5)
        XCTAssertLessThan(most, 10)
        XCTAssertGreaterThan(steps, 60)
    }

    func testScrollingTakesTheEndsAlong() {
        let field = field()
        var ports = field.ports
        for id in ["p0", "p1", "p2", "p3", "p4"] { ports[id] = ports[id]!.offsetBy(dx: 0, dy: -40) }
        field.place(ports)
        XCTAssertEqual(field.ends["p0"], ports["p0"])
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
        var ports = field.ports
        ports[id] = ports[id]!.insetBy(dx: 20, dy: 10)
        field.place(ports)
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
        for rect in [CGRect(x: 0, y: 0, width: 280, height: 90), CGRect(x: 5, y: 7, width: 31, height: 30), master] {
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
