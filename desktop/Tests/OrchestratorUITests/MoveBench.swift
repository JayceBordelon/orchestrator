import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// What ten moving cards cost the main thread, each way they could be moved.
/// Only with `ORCHESTRATOR_RT_BENCH=1`. It measures layout and drawing into
/// layers, not the compositor, so a real window is still to be measured.
@MainActor
final class MoveBench: XCTestCase {
    final class Places: ObservableObject {
        @Published var width: CGFloat = 200
        @Published var offset: CGFloat = 0
    }

    static func rows() -> [AgentRow] {
        (0..<10).map { index in
            AgentRow(
                id: "w1:p\(index + 2)", number: index + 1, name: "agent-\(index)",
                task: "Replace the line renderer with a glyph atlas and report what changed.", prompt: "",
                state: [.working, .needsYou, .done, .idle][index % 4], activity: "Editing src/atlas.rs",
                since: PictureTests.now.addingTimeInterval(-600), repo: "vcer", branch: "atlas")
        }
    }

    /// Width and place change on every frame.
    struct Resizing: View {
        @ObservedObject var places: Places
        let model: AppModel
        var body: some View {
            HStack(spacing: 8) {
                ForEach(MoveBench.rows()) { row in
                    AgentCard(model: model, row: row, now: PictureTests.now, width: 126, scale: 1).frame(width: places.width)
                }
            }
            .offset(x: places.offset)
        }
    }

    /// Only the place changes, the text keeps its width.
    struct Sliding: View {
        @ObservedObject var places: Places
        let model: AppModel
        var body: some View {
            HStack(spacing: 8) {
                ForEach(MoveBench.rows()) { row in
                    AgentCard(model: model, row: row, now: PictureTests.now, width: 126, scale: 1).frame(width: 126)
                        .offset(x: places.offset)
                }
            }
        }
    }

    private func model() -> AppModel {
        let model = PictureTests().model(rows: Self.rows())
        return model
    }

    private func time(_ name: String, _ frames: Int = 240, _ step: (Int) -> Void) {
        for index in 0..<30 { step(index) }
        var times: [Double] = []
        for index in 0..<frames {
            let start = CACurrentMediaTime()
            autoreleasepool { step(index) }
            times.append((CACurrentMediaTime() - start) * 1000)
        }
        times.sort()
        print(String(
            format: "BENCH %@: p50 %.2f ms, p95 %.2f ms, max %.2f ms", name, times[frames / 2],
            times[frames * 95 / 100], times[frames - 1]))
    }

    private func window(_ view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 400), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 400)
        window.contentView = view
        return window
    }

    private func flush(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(mode: .default, before: Date())
    }

    func testTenMovingCards() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_BENCH"] == "1")
        let model = model()
        let places = Places()

        let resizing = NSHostingView(rootView: Resizing(places: places, model: model))
        let first = window(resizing)
        time("SwiftUI, width and place") { index in
            places.width = 126 + CGFloat(index % 60)
            places.offset = CGFloat(index % 40)
            flush(resizing)
        }
        time("SwiftUI, width in steps of 8") { index in
            places.width = 126 + CGFloat((index % 60) / 8 * 8)
            places.offset = CGFloat(index % 40)
            flush(resizing)
        }
        first.contentView = nil

        let sliding = NSHostingView(rootView: Sliding(places: places, model: model))
        let second = window(sliding)
        time("SwiftUI, place only") { index in
            places.offset = CGFloat(index % 40)
            flush(sliding)
        }
        second.contentView = nil

        // One hosting view for each card, moved as a layer.
        let stage = NSView()
        stage.wantsLayer = true
        let hosts = Self.rows().enumerated().map { index, row -> NSView in
            let host = NSHostingView(rootView: AgentCard(model: model, row: row, now: PictureTests.now, width: 126, scale: 1).frame(width: 126))
            host.frame = NSRect(x: CGFloat(index) * 134, y: 100, width: 126, height: 180)
            stage.addSubview(host)
            return host
        }
        let third = window(stage)
        time("AppKit, place of each host") { index in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (card, host) in hosts.enumerated() {
                host.setFrameOrigin(NSPoint(x: CGFloat(card) * 134 + CGFloat(index % 40), y: 100))
            }
            CATransaction.commit()
            flush(stage)
        }
        time("AppKit, layer transform only") { index in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for host in hosts { host.layer?.setAffineTransform(CGAffineTransform(translationX: CGFloat(index % 40), y: 0)) }
            CATransaction.commit()
            flush(stage)
        }
        time("AppKit, width of each host") { index in
            for (card, host) in hosts.enumerated() {
                host.frame = NSRect(x: CGFloat(card) * 134, y: 100, width: 126 + CGFloat(index % 60), height: 180)
            }
            flush(stage)
        }
        third.contentView = nil
    }
}
