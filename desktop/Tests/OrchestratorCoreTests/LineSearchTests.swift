import XCTest

@testable import OrchestratorCore

final class LineSearchTests: XCTestCase {
    func testFindsWhatAPersonMeans() {
        let search = LineSearch("Alpha\nbeta\nÉCLAIR\n日本語\nalpha beta\n")
        XCTAssertEqual(search.find("ALPHA").matches.map(\.line), [4, 0])
        XCTAssertEqual(search.find("eclair").matches.map(\.line), [2])
        XCTAssertEqual(search.find("本").count, 1)
        XCTAssertEqual(search.find("a\nb").count, 0)
        XCTAssertEqual(search.find("").count, 0)
        XCTAssertEqual(search.find("missing").count, 0)
        XCTAssertEqual(LineSearch("").find("x").count, 0)
    }

    func testALineCountsOnceAndMatchesAreBounded() {
        let search = LineSearch(String(repeating: "aa aa\n", count: 5000))
        XCTAssertEqual(search.find("a").count, 5000)
        XCTAssertEqual(search.find("a").matches.count, LineSearch.most)
        XCTAssertEqual(search.find("a").matches.first?.line, 4999)
    }

    /// The budget of the app: 100,000 lines in 200 ms.
    func testAHundredThousandLinesInTime() {
        let text = (0..<100_000).map { "line \($0) of the scrollback with some words in it, \($0 % 977)" }
            .joined(separator: "\n")
        let search = LineSearch(text)
        var worst = 0.0
        for query in ["scrollback", "line 99999", "nothing like it", "e"] {
            let start = CFAbsoluteTimeGetCurrent()
            _ = search.find(query)
            worst = max(worst, CFAbsoluteTimeGetCurrent() - start)
        }
        print(String(format: "MEASURED search: worst %.1f ms", worst * 1000))
        XCTAssertLessThan(worst, 0.2)
    }
}
