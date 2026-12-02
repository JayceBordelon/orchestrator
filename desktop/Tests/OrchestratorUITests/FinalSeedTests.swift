import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The app faults that breaker's final run of 10,000 seeds found on b75a5c91, each
/// bug by its seeds and only by its own rule. Breaker's rules in full run on them in
/// `BreakerBugTests.testTheSeedsThatFoundSomething`.
@MainActor
final class FinalSeedTests: XCTestCase {
    private func check(_ seeds: [UInt64], _ kinds: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        for seed in seeds {
            try autoreleasepool {
                let found = try BreakerFuzzTests.run(BreakerCase(seed: seed)).filter { fault in kinds.contains { fault.kind.hasPrefix($0) } }
                XCTAssertEqual(found.map { "\($0.kind): \($0.detail.prefix(160))" }, [], "seed \(seed)", file: file, line: line)
            }
        }
    }

    /// B58. Said after a wrapped row that starts with an option of a command.
    func testB58TheNoteIsWhatWasSaidLast() throws {
        try check([1715, 1803, 1839, 1852, 1857, 1858, 1862, 1865], ["note is not what was said last"])
    }

    /// B59. The foot of the pane after an ask and after a join.
    func testB59TheFootOfThePaneDoesNotJump() throws {
        try check([1804, 6685], ["the foot of the pane jumps"])
    }

    /// B60. 'failed' on its red card in dark.
    func testB60FailedIsReadableInDark() throws {
        try check([3060, 7224], ["contrast under 4.5"])
    }

    /// B61. Chips only where cards do not fit.
    func testB61CardsWhereTheyFit() throws {
        try check([2146, 3411, 4520, 8097, 9681], ["ten do not fit in one row"])
    }

    /// B62. A card moves at most 7 pt in a frame.
    func testB62ACardDoesNotJump() throws {
        try check([1854, 2596, 2863, 4380, 8107, 8465], ["card jumps over 7 pt"])
    }

    /// B63. Text is laid out for the width a card has while it moves.
    func testB63TextIsNotCutWhileAWidthMoves() throws {
        try check([7212], ["text cut while a card's width moves"])
    }

    /// B64. A chip's name is laid out for the width the chip has while it moves.
    func testB64AChipNameIsNotCutWhileAWidthMoves() throws {
        try check([9128], ["text cut while a card's width moves"])
    }

    /// B65. A task of one line fills that line with its path.
    func testB65ATaskOfOneLineKeepsItsPath() throws {
        try check([5789], ["a task stops inside a clause"])
    }
}
