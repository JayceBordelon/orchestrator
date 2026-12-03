import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The live reply has the size the finished one will have, so nothing moves when
/// the transcript brings it, and it grows as the text does.
@MainActor
final class LiveTextTests: XCTestCase {
    private func height<V: View>(_ view: V, width: CGFloat = 700) -> CGFloat {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    func testTheLiveTextIsAsHighAsTheFinishedOne() {
        for text in ["One line.", CrewShotsTests.liveText, String(repeating: "A long sentence that wraps around. ", count: 30)] {
            let live = height(LiveText(text: text))
            let finished = height(MarkdownText(text: text))
            XCTAssertGreaterThan(finished, 0)
            XCTAssertEqual(live, finished, accuracy: 1, text)
        }
    }

    /// It starts where the finished reply starts, not set in.
    func testItStandsWhereTheFinishedOneStands() {
        let host = NSHostingView(rootView: VStack(alignment: .leading) { LiveText(text: "Short.").frame(maxWidth: .infinity, alignment: .leading) }.frame(width: 700))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
        host.layoutSubtreeIfNeeded()
        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: image)
        // Ink in the first fifth of the width, none in the right half.
        func ink(_ xs: StrideTo<Int>) -> Bool {
            xs.contains { x in (0..<image.pixelsHigh).contains { y in (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 } }
        }
        let w = image.pixelsWide
        XCTAssertTrue(ink(stride(from: 0, to: w / 5, by: 1)), "the text starts at the left")
        XCTAssertFalse(ink(stride(from: w / 2, to: w, by: 2)), "nothing is set in")
    }

    func testItGrowsWithItsText() {
        let short = height(LiveText(text: "Hello"))
        let long = height(LiveText(text: String(repeating: "Hello there, this grows. ", count: 40)))
        XCTAssertGreaterThan(long, short * 3)
    }
}
