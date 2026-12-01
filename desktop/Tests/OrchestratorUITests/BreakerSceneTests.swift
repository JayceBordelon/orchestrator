import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Thirty hand made scenes, the worst that a real day brings, in both looks.
/// `BREAKER_OUT=dir` keeps the pictures. Each is checked by every oracle too.
@MainActor
final class BreakerSceneTests: XCTestCase {
    typealias Event = BreakerWorld.Event

    struct Scene {
        var name: String
        var size = CGSize(width: 1440, height: 900)
        var scale: CGFloat = 1
        var agents: [(String, String)] = BreakerSceneTests.day
        var events: [Event] = []
        var screen = BreakerSceneTests.talk
        var solid = false
        var moreContrast = false
        /// Frames after the last event, or all of them.
        var frames: Int?
    }

    /// A real day: names as they are in use, and what they were asked.
    static let day: [(String, String)] = [
        ("desktop", "Finish the window so it looks like the mockup, then the hidden run."), ("breaker", "Find every render bug in the Orchestrator app."),
        ("site-next", "Rebuild the project pages from the new copy."), ("fitness-race", "Find the race in the workout sync."),
        ("swe-pro", "Run the verified batch and write the table."), ("cj", "Read the statements and list what is missing."),
        ("fitness-bugs", "Reproduce the three crashes."), ("tests", "Run the whole suite."), ("docs", "Update the config reference."), ("lint", "Fix the warnings."),
    ]
    static let said: [Event] = [
        .say(0, "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width and asked it to stop guessing."),
        .say(1, "Baseline passes, 108 run and 1 skipped. Writing the oracles now."), .tool(2, "Edit(src/pages/projects/[slug].tsx)"), .say(3, "No race found."),
        .say(4, "Batch 07 of 12 is done, 41 of 50 solved."), .tool(5, "Read(/Users/someone/Documents/statements/2026-10.pdf)"),
        .say(6, "I could reproduce two of three."), .tool(7, "Bash(cargo nextest run --workspace)"), .say(8, "48 keys written"), .say(9, "14 warnings left"),
    ]
    static let talk = """
        \u{1b}[48;5;237m> Make the renderer faster and check everything \u{1b}[0m

        ⏺ I will split this in ten. The renderer is the one that holds up the rest, so it starts first and the suite waits for it.

          ┌──────────┬─────────┬──────────────────────────┐
          │ Agent    │ State   │ Result so far            │
          │ renderer │ working │ atlas draws, 2 tests red │
          └──────────┴─────────┴──────────────────────────┘

        ⏺ Next I will read the audit report.
        """
    static let wide = talk + "\n" + (0..<14).map { row in
        "│ " + (0..<18).map { "cell \(row).\($0)" }.joined(separator: " │ ") + " │"
    }.joined(separator: "\n")
    static let longName = "investigate-intermittent-websocket-reconnect-failures-on-ios-when-backgrounded-for-an-hour-x"
    static let twelve: [String] = [
        "I can fix the sync race in three ways and each changes what the phone sees.", "First: take the lock around the whole merge, which is safe and slow.",
        "Second: version each row, which is fast and needs a migration.", "Third: let the server win and show a notice.", "The migration touches 41,000 rows.",
        "It can be undone for a day.", "The app in the store reads both shapes.", "The watch app does not.", "I have a test for each.", "None of them needs new permissions.",
        "I would take the second.", "Which of the three shall I build?",
    ]
    static let options = ["The lock", "Versions, with the migration now and the watch app next week", "The server wins", "Stop and explain more"]
    static func asks(_ index: Int) -> Event { .ask(index, twelve, options) }

    static let scenes: [Scene] = [
        Scene(name: "01-day", events: said),
        Scene(name: "02-day-one-asks-twelve-lines", events: said + [asks(7)]),
        Scene(name: "03-day-name-of-92", agents: [(longName, "Look into it.")] + day.dropFirst(), events: said),
        Scene(name: "04-row-opens-over-a-wide-table", events: [.say(0, "Started.")], screen: wide, frames: 24),
        Scene(name: "05-all-of-it", agents: [(longName, "Look into it.")] + day.dropFirst(), events: said + [asks(7), .ask(2, ["Delete the old pages?"], ["Yes", "No"])], screen: wide),
        Scene(name: "06-ten-ask-at-once", events: (0..<10).map { asks($0) }),
        Scene(name: "07-note-of-400-without-spaces", events: said + [.say(3, String(repeating: "x", count: 400))]),
        Scene(name: "08-every-state", events: said + [.finish(0), .finish(1), .idle(2), .fail(3), asks(4), .fail(7)]),
        Scene(name: "09-small-window", size: CGSize(width: 900, height: 600), events: said + [asks(7)]),
        Scene(name: "10-smallest-window", size: CGSize(width: 900, height: 480), events: said + [asks(7)]),
        Scene(name: "11-text-160-percent", scale: 1.6, events: said + [asks(7)]),
        Scene(name: "12-text-160-percent-small", size: CGSize(width: 900, height: 600), scale: 1.6, events: said),
        Scene(name: "13-text-85-percent", scale: 0.85, events: said),
        Scene(name: "14-5k", size: CGSize(width: 2560, height: 1440), events: said + [asks(7)]),
        Scene(name: "15-split-view-half", size: CGSize(width: 720, height: 900), events: said),
        Scene(name: "16-forty", agents: (0..<40).map { ("agent-\($0)", "Work") }, events: said + [asks(39)]),
        Scene(name: "17-one", agents: [day[0]], events: [said[0]]),
        Scene(name: "18-two-long", agents: [day[0], day[3]], events: [.say(0, String(repeating: "I looked at the whole file and moved the lock. ", count: 12)), said[3]]),
        Scene(name: "19-none", agents: []),
        Scene(name: "20-scripts", agents: [("日本語の名前", "修正"), ("مراجع-الكود", "مراجعة"), ("👩‍👩‍👧‍👦 family", "Ship"), ("e\u{301}\u{302}clair", "x")],
            events: [.say(0, Sample.sentences[11]), .say(1, Sample.sentences[10]), .say(2, Sample.sentences[12]), .say(3, "cafe\u{301} deja\u{300} vu")]),
        Scene(name: "21-same-names", agents: [("tests", "a"), ("Tests", "b"), ("TESTS", "c"), ("tests", "d")], events: [.say(0, "x"), .say(1, "y")]),
        Scene(name: "22-long-message", events: said + [.draft(String(repeating: "One more line of what I want.\n", count: 14))]),
        Scene(name: "23-queue-of-six", events: said + (0..<6).map { .queue("Then do step \($0) and tell me what came of it.") }),
        Scene(name: "24-queue-of-a-page", events: said + [.queue(String(repeating: "And then look at every file that was changed today. ", count: 60))]),
        Scene(name: "25-solid", events: said + [asks(7)], solid: true),
        Scene(name: "26-more-contrast", events: said + [asks(7)], solid: true, moreContrast: true),
        Scene(name: "27-agent-open", events: said + [.open(0)]),
        Scene(name: "28-reconnecting", events: said + [.reconnecting]),
        Scene(name: "29-notice-of-a-page", events: said + [.notice(String(repeating: "The server said no and why. ", count: 30))]),
        Scene(name: "30-person-and-prose", events: said, screen: "\u{1b}[48;5;237m> " + String(repeating: "日本語と絵文字👩‍👩‍👧‍👦 ", count: 6) + "\u{1b}[0m\n⏺ directly under it\n\u{1b}[48;5;237m> short \u{1b}[0m\n⏺ and under this"),
    ]

    static let told: [Event] = [
        .progress(0, 3, 8, "Drawing the cards", 2), .progress(1, 0, 10, "", 0), .progress(2, 8, 8, "Finished and checked", 1), .progress(3, 1, 4, "Finding the race in the sync of the watch and the phone, which takes its time", 47),
        .progress(4, 41, 50, "Batch 07", 16), .progress(5, 999, 1000, "Reading a statement", 0), .progress(6, 0, 1, "", 600), .progress(7, 5, 40, "Running the suite", 0), .progress(8, 0, 0, "", 0), .progress(9, 999_999_999, 1_000_000_000, "Counting", 3),
    ]
    static let progressScenes: [Scene] = [
        Scene(name: "31-progress-cards", events: told), Scene(name: "32-progress-asks", events: told + [asks(3), .finish(2), .fail(4), .idle(5)]),
        Scene(name: "33-progress-small", size: CGSize(width: 1024, height: 600), events: told), Scene(name: "34-progress-chips", size: CGSize(width: 1400, height: 480), events: told + [.notice("One thing went wrong.")]),
        Scene(name: "35-progress-strip", size: CGSize(width: 440, height: 326), events: told + [asks(3)]), Scene(name: "36-progress-text-200", scale: 2, events: told),
        Scene(name: "37-progress-three", agents: Array(day.prefix(3)), events: Array(told.prefix(4))), Scene(name: "38-progress-ten-k-wide", size: CGSize(width: 3440, height: 1440), events: told),
        Scene(name: "39-progress-long-name", agents: [(longName, "Look into it.")] + day.dropFirst(), events: told),
    ]

    func testThirtyScenes() throws {
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        let wanted = ProcessInfo.processInfo.environment["BREAKER_SCENE"]
        if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
        var report = ""
        for scene in Self.scenes + Self.progressScenes where wanted.map({ scene.name.contains($0) }) ?? true {
            var frames: [String] = []
            for dark in [true, false] {
                try autoreleasepool {
                    var world = BreakerWorld()
                    let rig = try BreakerRig(
                        size: scene.size, scale: scene.scale, dark: dark, moves: scene.frames != nil, solid: scene.solid,
                        moreContrast: scene.moreContrast, screen: scene.screen)
                    defer { rig.close() }
                    let store = rig.model.store
                    for (name, prompt) in scene.agents { world.apply(.join(name, prompt)) }
                    for event in scene.events {
                        world.apply(event)
                        switch event {
                        case let .draft(text): rig.model.messageText?.put(text, replacing: true)
                        case let .queue(text): rig.model.outbox.append(text)
                        case let .notice(text): rig.model.notice = text
                        default: break
                        }
                    }
                    let isOffline = scene.events.contains { if case .reconnecting = $0 { true } else { false } }
                    store.show(
                        phase: isOffline ? .reconnecting(since: PictureTests.now) : .live, rows: world.rows(), journal: world.journal,
                        master: PictureTests.master, masterState: .working)
                    for case let .open(index) in scene.events { rig.model.select(store.rows[index].id) }
                    rig.turn(4)
                    // Long enough for strands to be grown and lights to be lit.
                    for _ in 0..<(scene.frames ?? 1) { _ = rig.frame() }
                    if scene.frames == nil { for _ in 0..<120 { _ = rig.frame(0.05) } }
                    rig.turn(4)
                    var found: [Violation] = Oracles.places(rig)
                    found += Oracles.words(rig)
                    if scene.frames == nil { found += Oracles.inSight(rig) }
                    found += Oracles.shortened(rig)
                    found += Oracles.askedElsewhere(rig)
                    found += Oracles.form(rig)
                    if scene.frames == nil { found += BreakerReader.check(rig) }
                    found += Oracles.field(rig)
                    found += Oracles.said(rig)
                    found += Oracles.notes(rig, world)
                    found += Oracles.cardInk(rig)
                    found += Oracles.contrast(rig)
                    for fault in found { report += "\(scene.name) \(dark ? "dark" : "light"): \(fault.kind): \(fault.detail)\n" }
                    let f = rig.stage.frames
                    frames.append("\(f.row) \(f.pane) \(f.bar) \(rig.cards.map(\.frame))")
                    if let out { try MockupGateTests.write(try rig.picture(), "\(out)/\(scene.name)-\(dark ? "dark" : "light").png") }
                }
            }
            if frames[0] != frames[1] { report += "\(scene.name): light and dark differ in layout\n" }
        }
        print(report)
        XCTAssertEqual(report, "")
    }
}
