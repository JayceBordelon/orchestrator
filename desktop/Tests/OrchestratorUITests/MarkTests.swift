import CoreGraphics
import XCTest

@testable import OrchestratorUI

final class MarkTests: XCTestCase {
    /// No ridge: the direction of a strand never turns by much from one sample
    /// to the next, and never back and forth.
    func testEveryStrandIsOneFluidLine() {
        for size in [CGFloat(1024), 64, 32, 16] {
            for strand in Mark.strands(for: size) {
                var turns: [CGFloat] = []
                for index in 2..<strand.count {
                    let (a, b, c) = (strand[index - 2].at, strand[index - 1].at, strand[index].at)
                    var turn = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
                    if turn > .pi { turn -= 2 * .pi }
                    if turn < -.pi { turn += 2 * .pi }
                    turns.append(turn)
                }
                let jumps = zip(turns, turns.dropFirst()).map { abs($1 - $0) }
                XCTAssertLessThan(turns.map(abs).max()!, 0.05)
                XCTAssertLessThan(jumps.max()!, 0.002, "size \(size)")
            }
        }
    }

    func testTheTailEndsInAPointAndTheHeadIsTheWidest() {
        for strand in Mark.strands(for: 1024) {
            XCTAssertLessThan(strand.first!.width, 0.01)
            XCTAssertEqual(strand.last!.width, strand.map(\.width).max()!, accuracy: 0.001)
        }
    }

    func testItFitsItsSquareAndSitsInTheMiddle() {
        let square = CGRect(x: 0, y: 0, width: 100, height: 100)
        for size in [CGFloat(1024), 64, 32, 16] {
            let box = Mark.glyph(in: square, size: size).boundingBoxOfPath
            XCTAssertTrue(square.contains(box), "\(size): \(box)")
            XCTAssertEqual(box.midX, 50, accuracy: 3)
            XCTAssertEqual(box.midY, 50, accuracy: 3)
        }
    }

    func testSmallerIsFewerAndBolder() {
        let counts = [CGFloat(1024), 64, 32, 16].map { Mark.strands(for: $0).count }
        XCTAssertEqual(counts, [5, 5, 3, 2])
    }
}
