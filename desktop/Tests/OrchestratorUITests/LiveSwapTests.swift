import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The reply as it is written, drawn in a window the way the app draws it: the host's
/// stream is written to a file line by line, `LiveFeed` follows it with its file watch,
/// and the finished reply comes from the transcript under its message id. At each step
/// the window must look exactly as a fresh window that shows the same thing, so a view
/// that keeps an old drawing is seen.
///
/// Dec 3: a reply whose text was block 0 of its message (text right after a tool
/// result) froze at its first words. Its live block and the finished message had the
/// same view id in one lazy stack, and the stack kept the old drawing for the new one.
@MainActor
final class LiveSwapTests: XCTestCase {
    // MARK: The stream, as the host writes it

    /// Lines of the host's stream and the transcript lines Claude Code writes for them.
    struct Script {
        enum Step {
            case stream(String)
            /// The transcript has this line now.
            case transcript([String: Any])
            /// The window is compared here.
            case look
        }
        var steps: [Step] = []
        private var message = ""

        private static func json(_ object: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }

        private mutating func event(_ event: [String: Any]) {
            steps.append(.stream(Self.json(["type": "stream_event", "parent_tool_use_id": NSNull(), "event": event, "api_message_id": message])))
        }

        mutating func start(_ id: String) {
            message = id
            event(["type": "message_start", "message": ["id": id, "type": "message", "role": "assistant", "content": []]])
        }

        /// A finished block: the stream's assistant line, and the transcript's own line
        /// for it (Claude Code writes each block of a message as a line of its own).
        private mutating func finished(_ block: [String: Any]) {
            let line: [String: Any] = ["type": "assistant", "parent_tool_use_id": NSNull(), "message": ["id": message, "role": "assistant", "content": [block]]]
            steps.append(.stream(Self.json(line)))
            steps.append(.transcript(["type": "assistant", "uuid": UUID().uuidString, "message": ["id": message, "role": "assistant", "content": [block]]]))
        }

        /// A text block in pieces, looked at after each piece in `looks` (all when nil).
        mutating func text(_ index: Int, _ pieces: [String], looks: Set<Int>? = nil) {
            event(["type": "content_block_start", "index": index, "content_block": ["type": "text", "text": ""]])
            for (at, piece) in pieces.enumerated() {
                event(["type": "content_block_delta", "index": index, "delta": ["type": "text_delta", "text": piece]])
                if looks?.contains(at) ?? true { steps.append(.look) }
            }
            finished(["type": "text", "text": pieces.joined()])
            event(["type": "content_block_stop", "index": index])
            steps.append(.look)
        }

        mutating func thinking(_ index: Int) {
            event(["type": "content_block_start", "index": index, "content_block": ["type": "thinking", "thinking": ""]])
            event(["type": "content_block_delta", "index": index, "delta": ["type": "thinking_delta", "thinking": "Let me look."]])
            finished(["type": "thinking", "thinking": "Let me look.", "signature": "x"])
            event(["type": "content_block_stop", "index": index])
        }

        mutating func tool(_ index: Int, _ id: String) {
            event(["type": "content_block_start", "index": index, "content_block": ["type": "tool_use", "id": id, "name": "Bash", "input": [:]]])
            event(["type": "content_block_delta", "index": index, "delta": ["type": "input_json_delta", "partial_json": "{\"command\":\"ls\"}"]])
            finished(["type": "tool_use", "id": id, "name": "Bash", "input": ["command": "ls"]])
            event(["type": "content_block_stop", "index": index])
            event(["type": "message_stop"])
            let result: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "a\nb"]]]]
            steps.append(.stream(Self.json(result)))
            var line = result
            line["uuid"] = UUID().uuidString
            steps.append(.transcript(line))
        }

        mutating func end() {
            event(["type": "message_stop"])
            steps.append(.stream(Self.json(["type": "result", "subtype": "success", "stop_reason": "end_turn"])))
            steps.append(.look)
        }
    }

    // MARK: A window as the app has it

    @MainActor final class Rig {
        let model: AppModel
        let view: NSHostingView<MainView>
        let window: NSWindow

        /// The window opens empty and the conversation comes after, as the app reads the
        /// transcript after its window is there (a lazy stack that opens on a long
        /// conversation shows nothing until it is scrolled).
        init(_ conversation: Conversation, after earlier: Conversation? = nil, height: CGFloat = 900) {
            model = CrewShotsTests().model(rows: [], conversation: Conversation(), state: .idle)
            view = NSHostingView(rootView: MainView(model: model, now: CrewShotsTests.now, scale: 1))
            view.appearance = NSAppearance(named: .darkAqua)
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: height)
            window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = view.appearance
            window.contentView = view
            settle()
            if let earlier {
                model.feed.show(earlier)
                RunLoop.main.run(until: Date().addingTimeInterval(1))
            }
            model.feed.show(conversation)
            // The view scrolls to its end in steps, the last 0.8 s after the conversation came.
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            // A lazy stack that opened on a tall column can stand on an estimate past its
            // end and draw nothing. A change of size lays it out again, as a person's
            // resize would.
            view.setFrameSize(NSSize(width: view.frame.width, height: height + 1))
            settle()
            view.setFrameSize(NSSize(width: view.frame.width, height: height))
            settle()
        }

        func settle() {
            for _ in 0..<8 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            }
        }

        /// What the window shows once it rests: a lazy stack in a fresh window lays out
        /// over a few passes, so the picture is taken again until two agree.
        func image() -> NSBitmapImageRep {
            var last: NSBitmapImageRep?
            for _ in 0..<25 {
                settle()
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: image)
                if let last, last.tiffRepresentation == image.tiffRepresentation { return image }
                last = image
            }
            return last!
        }

        func close() { window.contentView = nil }
    }

    /// Pixels that differ in the conversation's column. The scroll bar beside it is left
    /// out: a fresh scroll view shows it for a moment.
    private func differ(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let pa = a.bitmapData, let pb = b.bitmapData else { return .max }
        let step = a.bitsPerPixel / 8
        var count = 0
        for y in 0..<a.pixelsHigh {
            let row = y * a.bytesPerRow
            for x in 0..<(a.pixelsWide * 68 / 100) where memcmp(pa + row + x * step, pb + row + x * step, step) != 0 { count += 1 }
        }
        return count
    }

    /// The conversation before the reply, longer than the window as a real one is.
    private static func before() -> Conversation {
        var said = Conversation()
        for turn in 0..<6 {
            said.take(["type": "user", "uuid": "q\(turn)", "message": ["role": "user", "content": "question \(turn)"]])
            let text = (0..<4).map { "Paragraph \($0) of answer \(turn), " + String(repeating: "with some words that wrap. ", count: 6) }.joined(separator: "\n\n")
            said.take(["type": "assistant", "uuid": "a\(turn)", "message": ["id": "msg_old\(turn)", "content": [["type": "text", "text": text]]]])
        }
        said.take(["type": "user", "uuid": "q-last", "message": ["role": "user", "content": "let me see"]])
        return said
    }

    /// Plays a script into a window and compares it, at each look, with a fresh window
    /// that shows the same conversation and the same live blocks.
    /// `keep` keeps only the last transcript lines, for a replay longer than a fresh
    /// window lays out off screen (its lazy stack shows nothing there).
    private func play(_ script: Script, name: String, height: CGFloat = 900, keep: Int? = nil, history: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let before = history ? Self.before() : Conversation()
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("live-swap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(LiveFeed.file)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }

        var conversation = before
        let rig = Rig(conversation, height: height)
        defer { rig.close() }
        rig.model.feed.live.follow(url)
        rig.settle()
        // What the app should show live, from the same lines.
        var expected = LiveReply()
        var lines: [[String: Any]] = []
        var earlier: Conversation?
        var looks = 0
        for step in script.steps {
            switch step {
            case let .stream(text):
                writer.write(Data((text + "\n").utf8))
                expected.take(try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any])
            case let .transcript(object):
                earlier = conversation
                lines.append(object)
                if let keep {
                    conversation = before
                    for kept in lines.suffix(keep) { conversation.take(kept) }
                } else {
                    conversation.take(object)
                }
                rig.model.feed.show(conversation)
                // The tail forgets what the conversation had, as the app's does.
                expected.drop(LiveReply.said(conversation.messages))
            case .look:
                looks += 1
                let want = expected.pending(besides: LiveReply.said(conversation.messages))
                let deadline = Date().addingTimeInterval(3)
                while rig.model.feed.live.blocks != want && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                XCTAssertEqual(rig.model.feed.live.blocks, want, "\(name) look \(looks): the live blocks", file: file, line: line)
                let fresh = Rig(conversation, after: earlier, height: height)
                fresh.model.feed.live.show(want)
                let wanted = fresh.image()
                fresh.close()
                let seen = rig.image()
                let off = differ(seen, wanted)
                if off > 0, let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try? Shots.write(seen, "\(directory)/swap-\(name)-\(looks)-seen.png")
                    try? Shots.write(wanted, "\(directory)/swap-\(name)-\(looks)-wanted.png")
                }
                XCTAssertEqual(off, 0, "\(name) look \(looks): the window shows what a fresh one shows", file: file, line: line)
            }
        }
        // The finished reply has the text that was streamed, and nothing stays live.
        XCTAssertTrue(rig.model.feed.live.blocks.isEmpty, "\(name): the finished reply took the live one's place", file: file, line: line)
    }

    // MARK: The cases

    /// The reply of Dec 3 in its shape: text right after a tool result, so its block is
    /// 0, with an open inline code at its first piece and a code fence.
    func testTextAfterAToolResultIsReplacedByTheFinishedOne() throws {
        var script = Script()
        script.start("msg_tool")
        script.tool(0, "toolu_1")
        script.start("msg_text")
        script.text(0, ["Here's the top of `~", "/.config/app.", "json`. Line 3,", " `\"mode\": \"fast\"", "`, is new", ":\n\n```json", "\n{\n  \"mode\": \"fast\"\n}", "\n```\n\nWant me", " to change it?"])
        script.end()
        try play(script, name: "after-tool")
    }

    /// A reply as long and as finely cut as the one of Dec 3: 68 pieces of the same sizes,
    /// with bold, a list and inline code, looked at every 15 pieces.
    func testAReplyOfManyPiecesAfterAToolResult() throws {
        let text = """
            Update 7 is in and the runtime started again. Replies come through the stream now, and both agents work.

            **Please check once:** do replies arrive word by word, does a card take an answer, and does Escape stop a turn? (Version `0.9.6`, the log ended in DONE.)

            **Agents:**

            - **ide** took phase 2 up again from its last commit. It also puts the window code of the other agent into the app.
            - **ide-projects** waits for the file watch, then builds the switcher between checkouts. Meanwhile it reads a test that failed.
            - The restart lost their names again, so the tasks showed them as gone. I named them again.

            **One thing to know:** the restart started both on another model, so I set them back with `/model fable` and that became the default in `~/.config/app.json`. Should I put it back?
            """
        let sizes = [21, 22, 17, 12, 5, 8, 29, 23, 16, 12, 5, 14, 23, 26, 24, 18, 9, 12, 15, 17, 17, 3, 22, 5, 2, 13, 15, 21, 29, 17, 26, 21, 27, 34, 12, 12, 30, 12, 1, 38, 10, 11, 10, 11, 22, 17, 5, 11, 10, 11, 1, 27, 27, 29, 16, 20, 28, 6, 25, 18, 4, 16, 19, 12, 16, 5, 19, 27]
        var pieces: [String] = []
        var rest = Substring(text)
        for size in sizes where !rest.isEmpty {
            pieces.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        if !rest.isEmpty { pieces.append(String(rest)) }
        var script = Script()
        script.start("msg_tool")
        script.tool(0, "toolu_1")
        script.start("msg_long")
        script.text(0, pieces, looks: Set(stride(from: 0, to: pieces.count, by: 15)))
        script.end()
        try play(script, name: "many")
    }

    func testUnbalancedInlineCode() throws {
        var script = Script()
        script.start("msg_a")
        script.text(0, ["Run `cargo", " nextest run", "` and then `just", " linux-check`."])
        script.end()
        try play(script, name: "inline")
    }

    func testACodeFenceOpensMidStream() throws {
        var script = Script()
        script.start("msg_b")
        script.text(0, ["The fix:\n\n``", "`swift\nlet a", " = 1\nlet b = 2", "\n``", "`\n\nThat is all."])
        script.end()
        try play(script, name: "fence")
    }

    func testATable() throws {
        var script = Script()
        script.start("msg_c")
        script.text(0, ["| Name | State |\n|---", "|---|\n| ide | working", " |\n| docs | idle |", "\n\nTwo agents."])
        script.end()
        try play(script, name: "table")
    }

    func testAList() throws {
        var script = Script()
        script.start("msg_d")
        script.text(0, ["Three things:\n\n- one", "\n- two with **bo", "ld**\n  - nested\n", "1. first\n2. sec", "ond"])
        script.end()
        try play(script, name: "list")
    }

    func testThinkingBeforeText() throws {
        var script = Script()
        script.start("msg_e")
        script.thinking(0)
        script.text(1, ["After thinking, ", "the answer is `4", "2`."])
        script.end()
        try play(script, name: "thinking")
    }

    func testAToolCallBetweenTexts() throws {
        var script = Script()
        script.start("msg_f")
        script.text(0, ["Let me check `ls`", " first."])
        script.tool(1, "toolu_2")
        script.start("msg_g")
        script.text(0, ["Got", " it, two files: `a` and `b`."])
        script.end()
        try play(script, name: "between")
    }

    func testAVeryLongReply() throws {
        var script = Script()
        script.start("msg_h")
        let pieces = (0..<160).map { index in index % 20 == 19 ? " word \(index).\n\n" : " word \(index)" }
        script.text(0, ["A long one:"] + pieces, looks: [0, 40, 100, 160])
        script.end()
        try play(script, name: "long")
    }

    /// The recorded stream of Dec 3, replayed whole. It is the person's, so it is never in
    /// the repository: LIVE_REPLAY names the copy of `master-live.jsonl`. Its own
    /// assistant lines stand for the transcript, which writes the same blocks.
    func testTheRecordedStream() throws {
        guard let path = ProcessInfo.processInfo.environment["LIVE_REPLAY"] else { throw XCTSkip("set LIVE_REPLAY") }
        var script = Script()
        var deltas = 0
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            script.steps.append(.stream(String(line)))
            let event = object["event"] as? [String: Any]
            if (event?["delta"] as? [String: Any])?["type"] as? String == "text_delta" {
                deltas += 1
                if deltas % 15 == 1 { script.steps.append(.look) }
            }
            if object["type"] as? String == "assistant", object["parent_tool_use_id"] == nil || object["parent_tool_use_id"] is NSNull,
                let message = object["message"] as? [String: Any]
            {
                for block in message["content"] as? [[String: Any]] ?? [] {
                    script.steps.append(.transcript(["type": "assistant", "uuid": UUID().uuidString, "message": ["id": message["id"] ?? "", "role": "assistant", "content": [block]]]))
                }
                script.steps.append(.look)
            }
        }
        try play(script, name: "recorded", keep: 2, history: false)
    }
}
