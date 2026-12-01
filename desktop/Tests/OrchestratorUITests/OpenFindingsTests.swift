import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// One test for each finding that was still open, by its number in BUGS.md.
@MainActor
final class OpenFindingsTests: XCTestCase {
    /// B46. A long paste while a question stands: the field has its height at once,
    /// so what stands over it gives way at once too, in every frame.
    func testB46APasteUnderAQuestionLeavesTheWindowItsHalf() throws {
        for (size, scale) in [
            (CGSize(width: 900, height: 600), 1), (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 600), 1.6),
            (CGSize(width: 1180, height: 640), 1.3), (CGSize(width: 700, height: 560), 1),
        ] as [(CGSize, CGFloat)] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(3) { world.apply(.join(name, prompt)) }
            world.apply(.ask(0, BreakerSceneTests.twelve, BreakerSceneTests.options))
            for index in 0..<3 { rig.model.outbox.append("Then run step \(index) and tell me what came of it.") }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
            rig.turn(4)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            rig.turn(3)
            rig.model.messageText?.put(String(repeating: "And then look at every file that was changed. ", count: 60), replacing: true)
            var most: CGFloat = 0, at = 0
            for step in 0..<240 {
                if step % 4 == 0 { rig.turn(1) }
                if rig.stage.frames.bar.height > most { (most, at) = (rig.stage.frames.bar.height, step) }
                _ = rig.frame()
            }
            XCTAssertLessThanOrEqual(most, size.height * 0.5, "\(size), text \(scale): the bar is \(Int(most)) of \(Int(size.height)) at frame \(at)")
        }
    }

    /// B48. Also while what stands over it comes and goes, the field is in its bar
    /// and on the window, in every frame, however many frames are dropped.
    func testB48TheFieldIsInItsBarWhileItMoves() throws {
        for (size, scale) in [
            (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 480), 0.85), (CGSize(width: 1368, height: 810), 1.6),
        ] as [(CGSize, CGFloat)] { for dropped in [0, 1, 5] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(3) { world.apply(.join(name, prompt)) }
            func show() { rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working) }
            show()
            rig.turn(4)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            var worst: CGFloat = 0, what = ""
            func watch(_ name: String) {
                for step in 0..<120 {
                    rig.turn(1)
                    let scroll = rig.model.messageText!.enclosingScrollView!
                    let box = scroll.convert(scroll.bounds, to: rig.stage), bar = rig.stage.frames.bar
                    let off = max(box.maxY - bar.maxY, bar.minY - box.minY, 0)
                    if off > worst { (worst, what) = (off, "\(name), frame \(step), field \(box) bar \(bar)") }
                    _ = rig.frame(Double(dropped + 1) / 120)
                }
            }
            for index in 0..<3 { rig.model.outbox.append("Then run step \(index) and tell me what came of it.") }
            watch("a queue comes")
            world.apply(.ask(0, BreakerSceneTests.twelve, BreakerSceneTests.options))
            show()
            watch("one asks")
            rig.model.outbox = []
            watch("the queue goes")
            XCTAssertLessThanOrEqual(worst, 0.5, "\(size), text \(scale), \(dropped) dropped: \(what)")
            for _ in 0..<200 { rig.turn(1); if !rig.frame(0.05) { break } }
            rig.turn(3)
            XCTAssertEqual(Oracles.pane(rig, hasContent: true) + Oracles.field(rig), [], "\(size), text \(scale), \(dropped) dropped, at rest")
        } }
    }
}
