import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A real master transcript drawn by the app off screen, each message as the column
/// shows it, to look for what is drawn wrong. The transcript is the person's, so it
/// is never in the repository: REPLAY_TRANSCRIPT names it, REPLAY_SINCE
/// (ISO 8601) where to start, ORCHESTRATOR_RT_UI_SHOTS where the pictures go.
@MainActor
final class ChatReplayTests: XCTestCase {
    func testDrawARealChat() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["REPLAY_TRANSCRIPT"], let out = environment["ORCHESTRATOR_RT_UI_SHOTS"] else {
            throw XCTSkip("set REPLAY_TRANSCRIPT and ORCHESTRATOR_RT_UI_SHOTS")
        }
        let since = environment["REPLAY_SINCE"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast
        let tail = ConversationTail(url: URL(fileURLWithPath: path))
        tail.read()
        let all = tail.conversation
        let shown = all.messages.filter { ($0.date ?? .distantFuture) >= since }
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        var index = 0
        var list = ""
        for message in shown {
            index += 1
            for dark in [false, true] {
                let view = NSHostingView(rootView: MessageView(message: message)
                    .environment(\.textScale, 1)
                    .frame(width: Crew.column)
                    .padding(.horizontal, 28)
                    .background(Crew.ground))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let height = min(max(view.fittingSize.height, 20), 12_000)
                view.frame = NSRect(x: 0, y: 0, width: Crew.column + 56, height: height)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = view.appearance
                window.contentView = view
                for _ in 0..<3 {
                    view.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                }
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                window.contentView = nil
                try Shots.write(image, String(format: "%@/m%03d-%@.png", out, index, dark ? "dark" : "light"))
            }
            let kind: String = switch message.kind {
            case .you: "you"
            case .reply: "reply"
            case let .reported(from): "reported \(from)"
            case .command: "command"
            }
            let first = message.text.split(separator: "\n").first.map(String.init) ?? ""
            list += String(format: "m%03d %@ %@ lines %d: %@\n", index, kind, message.date.map { ISO8601DateFormatter().string(from: $0) } ?? "-",
                message.text.split(separator: "\n", omittingEmptySubsequences: false).count, String(first.prefix(100)))
        }
        try list.write(toFile: "\(out)/messages.txt", atomically: true, encoding: .utf8)
        XCTAssertFalse(shown.isEmpty, "no message after \(since)")
    }

    static func fixture(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("tests/fixtures/claude-screens/\(name).txt"), encoding: .utf8)
    }

    /// The whole window at three moments of the same chat: an agent asks while two
    /// work, the orchestrator is held by a question of its own, the orchestrator works.
    func testDrawTheMomentsOfARealChat() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["REPLAY_TRANSCRIPT"], let out = environment["ORCHESTRATOR_RT_UI_SHOTS"] else {
            throw XCTSkip("set REPLAY_TRANSCRIPT and ORCHESTRATOR_RT_UI_SHOTS")
        }
        let tail = ConversationTail(url: URL(fileURLWithPath: path))
        tail.read()
        let all = tail.conversation
        func upTo(_ iso: String) -> Conversation {
            let end = ISO8601DateFormatter().date(from: iso)!
            return Conversation(messages: all.messages.filter { ($0.date ?? .distantPast) <= end })
        }
        let at = { (iso: String) in ISO8601DateFormatter().date(from: iso)! }
        func row(_ id: String, _ number: Int, _ name: String, _ state: RowState, _ activity: String, _ model: String, question: Question? = nil) -> AgentRow {
            var row = AgentRow(id: id, number: number, name: name, kind: "claude", task: "Demo for Jayce", state: state,
                activity: activity, since: at("2026-12-03T02:02:20Z"), repo: "orchestrator-desktop", branch: "desktop", cwd: "/tmp",
                question: question)
            row.model = model
            row.live = state == .working ? (name == "counter" ? "Tallying…" : "Gestating…") : nil
            return row
        }
        let asker = try XCTUnwrap(Question.detect(screen: try Self.fixture("question-tool-described")))
        let held = try XCTUnwrap(Question.detect(screen: try Self.fixture("computer-use-permissions")))
        let moments: [(String, [AgentRow], Conversation, AgentState, Question?, String?)] = [
            ("a-asker-asks", [
                row("w1:p1G", 3, "asker", .needsYou, "", "Opus 5.5", question: asker),
                row("w1:p1F", 2, "counter", .working, "Counting the Swift and Rust files", "Haiku 5.5"),
                row("w1:p1E", 1, "scout", .working, "Reading the repo docs", "Sonnet 5.5"),
            ], upTo("2026-12-03T02:02:56Z"), .idle, nil, nil),
            ("b-master-held", [], upTo("2026-12-03T02:03:25Z"), .blocked, held, nil),
            ("c-master-works", [], upTo("2026-12-03T02:39:25Z"), .working, nil, "Gestating…"),
        ]
        for (name, rows, said, state, question, activity) in moments {
            for dark in [false, true] {
                let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
                let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
                let pool = TerminalPool(location: location, metal: false)
                let model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "replay-\(UUID().uuidString)")!, messages: PictureTests.messages())
                store.show(phase: .live, rows: rows, journal: [], master: PictureTests.master, masterState: state,
                    masterQuestion: question, masterActivity: activity)
                model.feed.show(said)
                let view = NSHostingView(rootView: MainView(model: model, now: at("2026-12-03T02:39:40Z"), scale: 1))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = view.appearance
                window.contentView = view
                for _ in 0..<8 {
                    view.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                }
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                window.contentView = nil
                try Shots.write(image, "\(out)/\(name)-\(dark ? "dark" : "light").png")
            }
        }
    }
}
