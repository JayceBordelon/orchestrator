import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A frame while ten cards with long names move, and what a new set of rows costs.
@MainActor
final class LongNameBench: XCTestCase {
    func testTenLongNames() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: true)
        defer { rig.close() }
        let long = "investigate-intermittent-websocket-reconnect-failures-on-ios-when-backgrounded-for-an-hour-and-more-"
        var world = BreakerWorld()
        func show() { rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working) }
        var changes: [Double] = [], frames: [Double] = []
        for index in 0..<10 {
            world.apply(.join(long + "\(index)", "Look at it."))
            let began = CACurrentMediaTime()
            show()
            rig.stage.layoutSubtreeIfNeeded()
            changes.append((CACurrentMediaTime() - began) * 1000)
            for _ in 0..<30 {
                let start = CACurrentMediaTime()
                _ = rig.frame()
                frames.append((CACurrentMediaTime() - start) * 1000)
            }
        }
        for number in 0..<20 {
            world.apply(.work(number % 10, "Reading file \(number)."))
            let began = CACurrentMediaTime()
            show()
            rig.stage.layoutSubtreeIfNeeded()
            changes.append((CACurrentMediaTime() - began) * 1000)
        }
        func line(_ list: [Double]) -> String {
            let sorted = list.sorted()
            return String(format: "p50 %.2f, p95 %.2f, max %.2f ms", sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted[sorted.count - 1])
        }
        print("longnames frame \(line(frames))")
        print("longnames change \(line(changes))")
    }
}
