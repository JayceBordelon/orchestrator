import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Cards that change all day do not grow the heap.
@MainActor
final class GrowthTests: XCTestCase {
    private func blocks() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.blocks_in_use)
    }

    /// What there is, by class, where a file is asked for.
    private func heap(_ name: String) {
        guard let place = ProcessInfo.processInfo.environment["GROWTH_HEAP"] else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "/usr/bin/heap \(getpid()) > \(place)-\(name).txt 2>&1"]
        try? process.run()
        process.waitUntilExit()
    }

    /// Blocks for a change of one card's note, after it has settled.
    private func growth(_ changes: Int) throws -> Double {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: true)
        defer { rig.close() }
        var world = BreakerWorld()
        for index in 0..<4 { world.apply(.join("agent-\(index)", "Work")) }
        func change(_ number: Int) {
            world.apply(.work(number % 4, "Reading file \(number % 7) of the parser and its tests."))
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
            rig.stage.layoutSubtreeIfNeeded()
            rig.turn(1)
            for _ in 0..<3 { _ = rig.frame(0.1) }
            CATransaction.flush()
        }
        for number in 0..<60 { change(number) }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        heap("a")
        let before = autoreleasepool { blocks() }
        for number in 0..<changes { autoreleasepool { change(number) } }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let after = autoreleasepool { blocks() }
        heap("b")
        return Double(after - before) / Double(changes)
    }

    func testChangesOfCardsDoNotGrow() throws {
        let each = try growth(300)
        print("growth \(String(format: "%.2f", each)) blocks a change")
        XCTAssertLessThan(each, 0.5)
    }
}
