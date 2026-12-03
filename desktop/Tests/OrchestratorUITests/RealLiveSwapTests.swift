import AppKit
import OrchestratorCore
import SwiftUI
import XCTest

@testable import OrchestratorUI

/// The reply of Dec 3 in its shape, end to end on a real Claude Code in stream mode: a
/// tool call first, then text with inline code and a code block, so the text is block 0
/// of its message. The app's own model follows the host's stream and the transcript, and
/// its window is drawn while the reply is written and after it is finished. The finished
/// window must look as a fresh one that opens on the same conversation. Run by hand
/// against a dev runtime whose master pane runs `orchestrator master`: REAL_STREAM_DIR
/// names its runtime folder, REAL_CLAUDE_HOME the home whose transcripts it reads.
@MainActor
final class RealLiveSwapTests: XCTestCase {
    func testAReplyAfterAToolCallIsDrawnWholeAndStays() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["REAL_STREAM_DIR"], let home = environment["REAL_CLAUDE_HOME"] else {
            throw XCTSkip("set REAL_STREAM_DIR and REAL_CLAUDE_HOME")
        }
        let location = RuntimeLocation(directory: URL(fileURLWithPath: directory))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        store.claudeHome = ClaudeHome(home: URL(fileURLWithPath: home))
        let pool = TerminalPool(location: location, metal: false)
        // The test reads, it attaches to no terminal (the runtime would name it as unknown).
        pool.fixtures = [:]
        defer { pool.closeAll() }
        let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "reallive-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        let view = NSHostingView(rootView: MainView(model: model, now: Date(), scale: 1))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = view.appearance
        window.contentView = view
        defer { window.contentView = nil }

        func pump(_ seconds: Double) async {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                await store.refresh()
                model.feed.read()
                view.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await pump(2)
        XCTAssertNotNil(store.master, "the dev runtime has its orchestrator")
        let marker = "ZEBRA\(Int.random(in: 1000...9999))"
        let told = await store.tellOrchestrator("""
            First run the shell command `echo \(marker)` with your Bash tool. Then, with no tool, reply in this shape: \
            one sentence that names the file `~/.config/demo/settings.json` in inline code, then a json code block \
            of eight lines that sets "word" to "\(marker)", then two sentences about it.
            """)
        XCTAssertEqual(told, .sent)

        // While it is written: the live block grows, and the window shows it.
        var grew: [Int] = []
        let deadline = Date().addingTimeInterval(120)
        var finished: Conversation.Message?
        while Date() < deadline {
            await pump(0.3)
            if let text = model.feed.live.blocks.last?.text, grew.last != text.count { grew.append(text.count) }
            finished = model.feed.conversation.messages.last { $0.kind == .reply && $0.text.contains("```") && $0.text.contains(marker) }
            if finished != nil, model.feed.live.blocks.isEmpty, store.masterState == .idle { break }
        }
        print("REAL live sizes \(grew)")
        let reply = try XCTUnwrap(finished, "the transcript has the reply")
        XCTAssertTrue(model.feed.live.blocks.isEmpty, "the finished reply took the live one's place")
        XCTAssertFalse(grew.isEmpty, "the reply was drawn while it was written")
        XCTAssertTrue(reply.id.hasSuffix(" 0"), "the text is block 0 of its message, the shape that froze: \(reply.id)")
        await pump(1.5)

        // The window as it stands, and a fresh one on the same conversation.
        func image(_ view: NSView) -> NSBitmapImageRep {
            var last: NSBitmapImageRep?
            for _ in 0..<25 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: image)
                if let last, last.tiffRepresentation == image.tiffRepresentation { return image }
                last = image
            }
            return last!
        }
        let seen = image(view)
        let freshModel = AppModel(store: SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent")), launcher: ServerLauncher(binary: nil)),
            pool: TerminalPool(location: location, metal: false), defaults: UserDefaults(suiteName: "reallive-fresh-\(UUID().uuidString)")!,
            messages: PictureTests.messages())
        freshModel.store.show(phase: .live, rows: store.rows, journal: store.journal, master: store.master, masterState: store.masterState)
        let freshView = NSHostingView(rootView: MainView(model: freshModel, now: Date(), scale: 1))
        freshView.appearance = view.appearance
        freshView.frame = view.frame
        let freshWindow = NSWindow(contentRect: freshView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        freshWindow.appearance = view.appearance
        freshWindow.contentView = freshView
        defer { freshWindow.contentView = nil }
        freshView.layoutSubtreeIfNeeded()
        freshModel.feed.show(model.feed.conversation)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let wanted = image(freshView)
        if let out = environment["ORCHESTRATOR_RT_UI_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            try Shots.write(seen, "\(out)/real-seen.png")
            try Shots.write(wanted, "\(out)/real-wanted.png")
        }
        XCTAssertEqual(seen.pixelsWide, wanted.pixelsWide)
        // The two may stand a few points apart in their scroll, so the best of small
        // shifts counts, over the rows both show, without the title bar and the entry box.
        var off = Int.max
        if let a = seen.bitmapData, let b = wanted.bitmapData {
            let step = seen.bitsPerPixel / 8
            let scale = seen.pixelsHigh / Int(view.frame.height)
            let top = 80 * scale, bottom = seen.pixelsHigh - 140 * scale
            for shift in stride(from: -60 * scale, through: 60 * scale, by: 1) {
                var count = 0
                for y in top..<bottom {
                    let other = y + shift
                    guard other >= top, other < bottom else { continue }
                    let ra = y * seen.bytesPerRow, rb = other * wanted.bytesPerRow
                    for x in 0..<(seen.pixelsWide * 68 / 100) where memcmp(a + ra + x * step, b + rb + x * step, step) != 0 { count += 1 }
                    if count >= off { break }
                }
                off = min(off, count)
                if off == 0 { break }
            }
        }
        XCTAssertEqual(off, 0, "the finished reply is drawn as a fresh window draws it")
    }
}
