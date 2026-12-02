import AppKit
import SwiftUI
import XCTest
@testable import OrchestratorCore
@testable import OrchestratorUI

@MainActor
final class ReviewTests: XCTestCase {
    final class Runtime: @unchecked Sendable {
        let path: String
        let listener: Int32
        let lock = NSLock()
        var prompts: [String] = []
        var state = "idle"
        var delay = 0.0
        var cut = false
        var refuse = false
        init(_ path: String) {
            self.path = path
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            listen(listener, 32)
            Thread { [self] in
                while true {
                    let client = accept(listener, nil, nil)
                    guard client >= 0 else { return }
                    Thread { [self] in answer(client) }.start()
                }
            }.start()
        }
        func answer(_ client: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65536), data = Data()
            while !data.contains(0x0A) {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0 else { Darwin.close(client); return }
                data.append(contentsOf: buffer[0..<count])
            }
            let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let reply: String
            switch request?["method"] as? String ?? "" {
            case "agent.prompt":
                let text = (request?["params"] as? [String: Any])?["text"] as? String ?? ""
                lock.withLock { prompts.append(text) }
                Thread.sleep(forTimeInterval: delay)
                if cut { Darwin.close(client); return }
                reply = refuse ? "{\"id\":\"x\",\"error\":{\"code\":\"agent_gone\",\"message\":\"no\"}}\n" : "{\"id\":\"x\",\"result\":{}}\n"
            case "session.snapshot": reply = "{\"id\":\"x\",\"error\":{\"code\":\"busy\",\"message\":\"no\"}}\n"
            default: reply = "{\"id\":\"x\",\"error\":{\"code\":\"busy\",\"message\":\"no\"}}\n"
            }
            _ = Array(reply.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            Darwin.close(client)
        }
        func stop() { shutdown(listener, SHUT_RDWR); Darwin.close(listener); unlink(path) }
    }

    func make(_ directory: String) -> (AppModel, Runtime, MessageFile) {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let runtime = Runtime(directory + "/orchestrator.sock")
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        let messages = MessageFile(directory: URL(fileURLWithPath: directory + "/state"))
        let model = AppModel(store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!, messages: messages)
        return (model, runtime, messages)
    }
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func show(_ model: AppModel, _ state: AgentState) {
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: state)
    }

    /// 4. What is typed while a message is on its way stays.
    func testTextTypedWhileSendingStays() {
        let (model, runtime, _) = make("/tmp/rv4\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.6
        show(model, .idle)
        model.draft = "first"
        model.sendMessage()
        XCTAssertEqual(model.draft, "", "it left the bar")
        spin(0.2)
        model.draft = "and a second sentence"
        spin(1.5)
        XCTAssertEqual(runtime.prompts, ["first"])
        XCTAssertEqual(model.draft, "and a second sentence")
        XCTAssertEqual(model.sent, ["first"])
    }

    /// 4. A refused one is back, before what was written meanwhile.
    func testARefusedOneIsBack() {
        let (model, runtime, messages) = make("/tmp/rva\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.4
        runtime.refuse = true
        show(model, .idle)
        model.draft = "first"
        model.sendMessage()
        spin(0.1)
        XCTAssertEqual(messages.load().sending, "first", "on disk before it goes")
        model.draft = "second"
        spin(1)
        XCTAssertEqual(model.draft, "first\n\nsecond")
        XCTAssertNil(messages.load().sending)
        XCTAssertNotNil(model.notice)
    }

    /// 5. An uncertain one is not sent again by itself, and nothing behind it goes.
    func testAnUncertainOneGoesBackToTheBar() {
        let (model, runtime, messages) = make("/tmp/rv5\(getpid())")
        defer { runtime.stop() }
        runtime.cut = true
        show(model, .working)
        for text in ["delete the old branch", "then push"] {
            model.draft = text
            model.sendMessage()
        }
        spin(0.1)
        show(model, .idle)
        spin(0.8)
        XCTAssertEqual(runtime.prompts, ["delete the old branch"])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "delete the old branch\n\nthen push")
        runtime.cut = false
        for state in [AgentState.working, .idle, .done, .working, .idle] {
            show(model, state)
            spin(0.2)
        }
        spin(2.5)
        XCTAssertEqual(runtime.prompts, ["delete the old branch"], "never by itself")
        XCTAssertNil(messages.load().sending)
    }

    /// 5. A crash while one is on its way.
    func testWhatWasOnItsWayAtACrashIsTextAgain() throws {
        let directory = "/tmp/rvc\(getpid())"
        try MessageFile(directory: URL(fileURLWithPath: directory + "/state")).save(.init(draft: "more", queue: ["two"], sending: "one"))
        let (model, runtime, _) = make(directory)
        defer { runtime.stop() }
        for state in [AgentState.idle, .working, .idle] {
            show(model, state)
            spin(0.4)
        }
        XCTAssertEqual(runtime.prompts, [])
        XCTAssertEqual(model.draft, "one\n\ntwo\n\nmore")
        XCTAssertEqual(model.notice?.contains("not certain"), true)
    }

    /// 6. Nothing is sent by itself after a start.
    func testAnOldQueueIsNotSentAtLaunch() throws {
        let directory = "/tmp/rv6\(getpid())"
        try MessageFile(directory: URL(fileURLWithPath: directory + "/state")).save(.init(draft: "", queue: ["written last week"]))
        let (model, runtime, _) = make(directory)
        defer { runtime.stop() }
        show(model, .idle)
        spin(0.6)
        XCTAssertEqual(runtime.prompts, [])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "written last week")
    }

    /// Those that wait go in order, each once, also where no state tells when.
    func testAQueueGoesInOrderEachOnce() {
        let (model, runtime, _) = make("/tmp/rvq\(getpid())")
        defer { runtime.stop() }
        show(model, .working)
        for text in ["one", "two", "three"] {
            model.draft = text
            model.sendMessage()
        }
        show(model, .idle)
        spin(0.1)
        show(model, .working)
        spin(0.1)
        show(model, .idle)
        spin(6)
        XCTAssertEqual(runtime.prompts, ["one", "two", "three"])
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.draft, "")
    }

    /// One sent while another is on its way goes behind it.
    func testTwoInARowKeepTheirOrder() {
        let (model, runtime, _) = make("/tmp/rvt\(getpid())")
        defer { runtime.stop() }
        runtime.delay = 0.5
        show(model, .idle)
        for text in ["one", "two"] {
            model.draft = text
            model.sendMessage()
        }
        XCTAssertEqual(model.draft, "")
        spin(4.5)
        XCTAssertEqual(runtime.prompts, ["one", "two"])
    }

    /// 42. Only seconds in sight count for what was answered for the person.
    func testABannerIsNotGoneBeforeItWasSeen() {
        final class State: ObservableObject { @Published var isSeen = false }
        struct Around: View {
            @ObservedObject var state: State
            let gone: () -> Void
            var body: some View { Banner(text: "The orchestrator answered tests with 2, No.", dismiss: gone, seconds: 1).environment(\.isSeen, state.isSeen) }
        }
        let state = State()
        var gone = 0
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Around(state: state) { gone += 1 })
        window.contentView?.layoutSubtreeIfNeeded()
        spin(2)
        XCTAssertEqual(gone, 0, "never seen")
        state.isSeen = true
        spin(0.6)
        state.isSeen = false
        spin(2)
        XCTAssertEqual(gone, 0, "seen for half of it")
        state.isSeen = true
        spin(1.4)
        XCTAssertEqual(gone, 1)
    }

    /// 42. What was asked and what was sent stays in History.
    func testHistoryShowsWhatWasAnswered() throws {
        let screen = " Bash command\n\n   cargo test\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel"
        let entry = JournalEntry(seq: 7, atMs: 1, kind: .answered, paneID: "w1:p4", text: "2\n" + screen, fromPaneID: "w1:p1")
        XCTAssertEqual(HistoryView.story([entry]).map(\.kind), [.answered])
        func tall(_ entry: JournalEntry) -> CGFloat {
            let host = NSHostingView(rootView: StepLine(entry: entry, name: "tests").frame(width: 600))
            return host.fittingSize.height
        }
        var bare = entry
        bare.text = nil
        XCTAssertGreaterThan(tall(entry), tall(bare) + 10, "a line more")
    }

    /// 21. After a refused one, Send goes on while the orchestrator is idle.
    func testSendGoesOnAfterARefusedOne() {
        let (model, runtime, _) = make("/tmp/rvb\(getpid())")
        defer { runtime.stop() }
        runtime.refuse = true
        show(model, .working)
        model.draft = "one"
        model.sendMessage()
        show(model, .idle)
        spin(0.5)
        XCTAssertEqual(model.outbox, ["one"], "refused, so it waits")
        runtime.refuse = false
        model.draft = "two"
        model.sendMessage()
        spin(4)
        XCTAssertEqual(runtime.prompts, ["one", "one", "two"], "the refused one and then this, each once")
        XCTAssertEqual(model.outbox, [])
    }

    /// 23. A startup file that never ends does not hold the app.
    func testAShellThatHangsIsNotWaitedFor() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func environment(_ rc: String, timeout: Double) -> (found: [String: String], seconds: Double) {
            try? Data(rc.utf8).write(to: home.appendingPathComponent(".zshrc"))
            let began = Date()
            let found = ServerLauncher.loginEnvironment(
                base: ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "MARK": "base"], timeout: timeout)
            return (found, Date().timeIntervalSince(began))
        }
        for rc in ["trap '' TERM INT HUP; sleep 60", "while true; do :; done", "read x < /dev/tty; sleep 60", "sleep 60 & wait"] {
            let hung = environment(rc, timeout: 1.5)
            XCTAssertLessThan(hung.seconds, 5, rc)
            XCTAssertEqual(hung.found["MARK"], "base", rc)
        }
        // One that works is whole, and its own background jobs do not hold it.
        let good = environment("export FROM_RC='a b\nc'\necho noise\nsleep 30 &!", timeout: 15)
        XCTAssertEqual(good.found["FROM_RC"], "a b\nc")
        XCTAssertLessThan(good.seconds, 10)
        XCTAssertNil(good.found["SHLVL"])
    }

    /// 24. One agent's change touches its own card only.
    func testOneChangeShowsOneCard() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        defer { rig.close() }
        var world = BreakerWorld()
        for index in 0..<10 { world.apply(.join("agent-\(index)", "Work")) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        rig.turn(4)
        let before = rig.stage.shows
        world.apply(.work(3, "Something else now."))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        rig.turn(2)
        XCTAssertLessThanOrEqual(rig.stage.shows - before, 1)
        XCTAssertTrue(rig.cards.contains { $0.card.row.activity.contains("Something else") || $0.card.row.state == .working })
    }

    /// 49. The time of a quiet card goes on in its hint and for VoiceOver.
    func testTheTimeOfAQuietCardGoesOn() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: true)
        defer { rig.close() }
        let row = AgentRow(id: "w1:p2", number: 1, name: "tests", task: "Run.", prompt: "Run.", state: .idle, activity: "", since: Date().addingTimeInterval(-60 * 5))
        rig.model.store.show(phase: .live, rows: [row], journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(3)
        let shows = rig.stage.shows
        rig.stage.minutePassed()
        XCTAssertEqual(rig.stage.shows, shows + 1)
        rig.stage.isShown = { false }
        rig.stage.minutePassed()
        XCTAssertEqual(rig.stage.shows, shows + 1, "not where no one sees it")
    }

    /// Who answered is said as the runtime says it, and one that nobody knows stays.
    func testWhoAnsweredIsSaidAsItWas() throws {
        let screen = " Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel"
        func entry(_ source: String?, by: String? = nil) throws -> JournalEntry {
            var object: [String: Any] = ["seq": 1, "at_ms": 1, "kind": "answered", "pane_id": "w1:p4", "text": "2\n" + screen]
            object["source"] = source
            object["by"] = by
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        func said(_ source: String?, by: String? = nil) throws -> AppModel.PassedAnswer { AppModel.passedAnswer(try entry(source, by: by), name: "tests") }
        for source in [nil, "orchestrator"] as [String?] { XCTAssertTrue(try said(source).sentence.hasPrefix("The orchestrator answered tests with 2, No.")) }
        XCTAssertTrue(try said("terminal").sentence.hasPrefix("You answered tests at the terminal"))
        XCTAssertTrue(try said("app_stop").sentence.hasPrefix("tests was stopped by you."))
        for source in ["unknown", "from a newer version"] {
            let shown = try said(source, by: "evil\u{1b}[31m (pid 7) of zsh")
            XCTAssertTrue(shown.sentence.hasPrefix("Something else answered for tests with 2, No."), shown.sentence)
            XCTAssertTrue(shown.sentence.contains("(pid 7) of zsh"))
            XCTAssertFalse(shown.sentence.unicodeScalars.contains { $0.value < 32 })
            XCTAssertTrue(shown.stays)
            XCTAssertNil(Traffic.pulse(try entry(source), master: "w1:p1"))
        }
        for source in ["terminal", "app_stop", "orchestrator"] { XCTAssertFalse(try said(source).stays) }
        XCTAssertNotNil(Traffic.pulse(try entry("orchestrator"), master: "w1:p1"))
        XCTAssertFalse(try said("unknown").sentence.contains("orchestrator"))
    }

    func testABannerThatStaysGoesOnlyByHand() {
        var gone = 0
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Banner(text: "Something else answered.", dismiss: { gone += 1 }, stays: true, seconds: 0.4).environment(\.isSeen, true))
        window.contentView?.layoutSubtreeIfNeeded()
        spin(2)
        XCTAssertEqual(gone, 0)
    }

    /// B44. Whole clauses first, words only where not one clause fits.
    func testANoteEndsAtAClauseAlsoWithALongWordInIt() {
        let long = String(repeating: "Internationalization", count: 3)
        for (text, ends) in [("Reading \(long), then the parser, then the tests and the rest of it all.", ["Reading \(long),", "parser,"]), ("Word one, word two, word three, word four, word five.", [","])] {
            for most in (text.hasPrefix("Reading") ? 6 : 3)...8 {
                let shown = Lines.layout(text, style: .small, scale: 1, room: 110, most: most).lines.joined(separator: " ").replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{2011}", with: "-")
                XCTAssertTrue(shown.hasSuffix(",") || shown.hasSuffix(".") || !text.replacingOccurrences(of: " ", with: "").hasPrefix(shown), "\(most): \(shown) of \(ends)")
            }
        }
    }

    /// B57, breaker seed 965. A path wider than the card goes on, broken at its
    /// slashes, down to the end of the note's last line, and is cut only there.
    func testAPathFillsTheNoteToTheEndOfItsLastLine() {
        let text = "Reading /Users/someone/Library/Application Support/Very Long Folder/config.json ab 48 keys written 48 keys written?"
        let font = TextStyle.small.nsFont(1)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "\u{200B}" } }
        var cuts = 0
        defer { XCTAssertGreaterThan(cuts, 8, "the path is cut inside too seldom to tell") }
        for room in [80, 90, 100, 110] as [CGFloat] {
            for most in 2...5 {
                let lines = Lines.layout(text, style: .small, scale: 1, room: room, most: most).lines
                XCTAssertEqual(lines.count, most, "\(room) \(most): \(lines)")
                XCTAssertTrue(plain(text).hasPrefix(plain(lines.joined())), "\(room) \(most): \(lines)")
                XCTAssertTrue(lines.allSatisfy { width($0) <= room + 0.5 }, "\(room) \(most): \(lines)")
                // Inside the path, its next character has no room on the last line. At
                // the end of a whole word the note may stop.
                var kept = plain(lines.joined()).count, rest = Substring(text)
                while kept > 0, let first = rest.first { if !first.isWhitespace { kept -= 1 }; rest = rest.dropFirst() }
                guard let next = rest.first, !next.isWhitespace else { continue }
                XCTAssertGreaterThan(width(lines.last! + String(next)), room, "\(room) \(most): \(lines)")
                cuts += 1
            }
        }
    }

    /// B65: a task of one line whose path would start the next line fills that line
    /// with it and is cut where the next character has no room.
    func testAPathFillsATaskOfOneLine() {
        let text = "Reading /Users/someone/Library/Application Support/Very Long Folder/config.json"
        let font = TextStyle.body.nsFont(1)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "\u{200B}" } }
        for room in stride(from: 120, through: 400, by: 20).map({ CGFloat($0) }) {
            let lines = Lines.layout(text, style: .body, scale: 1, room: room, most: 1).lines
            XCTAssertEqual(lines.count, 1, "\(room): \(lines)")
            XCTAssertTrue(plain(text).hasPrefix(plain(lines.joined())), "\(room): \(lines)")
            XCTAssertTrue(lines.allSatisfy { width($0) <= room + 0.5 }, "\(room): \(lines)")
            var kept = plain(lines.joined()).count, rest = Substring(text)
            while kept > 0, let first = rest.first { if !first.isWhitespace { kept -= 1 }; rest = rest.dropFirst() }
            guard let next = rest.first(where: { !$0.isWhitespace }) else { continue }
            let gap = rest.first?.isWhitespace == true ? " " : ""
            XCTAssertGreaterThan(width(lines.last! + gap + String(next)), room, "\(room): \(lines)")
        }
    }

    /// A client that is not ours. The person's own is in History, nobody's is loud.
    func testAForeignClientIsLoud() throws {
        func entry(_ source: String, _ text: String) throws -> JournalEntry {
            try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: ["seq": 1, "at_ms": 1, "kind": "attached", "pane_id": "w1:p4", "text": text, "source": source, "by": "sh (7) of evil"]))
        }
        let loud = AppModel.told(try entry("unknown", "took the terminal over"), name: "tests")
        XCTAssertEqual(loud.sentence, "Something unknown took the terminal of tests over. It came from sh (7) of evil.")
        XCTAssertTrue(loud.stays)
        XCTAssertTrue(AppModel.isShown(try entry("unknown", "opened the board")))
        XCTAssertTrue(AppModel.isShown(try entry("newer", "opened the board")))
        XCTAssertFalse(AppModel.isShown(try entry("terminal", "opened the board")))
        XCTAssertEqual(HistoryView.story([try entry("terminal", "attached to the terminal")]).count, 1)
        // It is no work of the agent's.
        XCTAssertEqual(RowBuilder.state(agent: nil, steps: [JournalEntry(seq: 1, atMs: 1, kind: .finished, paneID: "w1:p4"), try entry("unknown", "attached to the terminal")]), .done)
    }

    func testAnAgentThatDoesNotGoOnIsToldOfOnce() throws {
        let entry = try JSONDecoder().decode(JournalEntry.self, from: Data(#"{"seq":3,"at_ms":1,"kind":"stands","pane_id":"w1:p4","text":"3/8 waits for the build"}"#.utf8))
        XCTAssertTrue(AppModel.isShown(entry))
        let told = AppModel.told(entry, name: "tests")
        XCTAssertEqual(told.sentence, "tests does not go on. 3/8 waits for the build")
        XCTAssertTrue(told.stays)
        XCTAssertEqual(HistoryView.story([entry]).count, 1)
        XCTAssertEqual(RowBuilder.state(agent: nil, steps: [JournalEntry(seq: 1, atMs: 1, kind: .finished, paneID: "w1:p4"), entry]), .done)
    }

    /// What was laid out before is what would be laid out now, for whatever the answer
    /// depends on: each thing alone, and all of them together.
    func testALayoutRememberedIsTheLayout() {
        let texts = [
            "agent", "investigate-intermittent-websocket-reconnect-failures-on-ios-when-backgrounded", String(repeating: "日", count: 29), "Internationalization",
            "Reading the parser, then its tests, then the rest of it.", "مراجع-الكود", "ünïcödé wörds äll över", "a b c", "", "  ", "🚀 ships", "WWWWWWWWWWWWWWWWWWWWWWWWWWWW", "one\ttab", "e\u{301}e\u{301}e\u{301}",
        ]
        let styles: [TextStyle] = [.title, .body, .small]
        func same(_ text: String, _ style: TextStyle, _ scale: CGFloat, _ room: CGFloat, _ most: Int, _ tall: CGFloat?) {
            for _ in 0..<2 {
                let now = Lines.laidOut(text, style: style, scale: scale, room: room, most: most, tall: tall)
                let known = Lines.layout(text, style: style, scale: scale, room: room, most: most, tall: tall)
                XCTAssertEqual(known.lines, now.lines, "\(text) \(style) \(scale) \(room) \(most) \(String(describing: tall))")
                XCTAssertEqual(known.size, now.size)
            }
        }
        // One thing at a time, around one place.
        for text in texts { same(text, .title, 1, 110, 3, nil) }
        for style in styles { same(texts[1], style, 1, 110, 3, nil) }
        for scale in [0.8, 1, 1.3, 1.6, 2] as [CGFloat] { same(texts[1], .title, scale, 110, 3, nil) }
        for room in [64, 64.5, 80, 110, 110.25, 300] as [CGFloat] { same(texts[1], .title, 1, room, 3, nil) }
        for most in [1, 2, 3, 8, .max] { same(texts[1], .title, 1, 110, most, nil) }
        for tall in [nil, 20, 22.5, 40, 67.5, 90] as [CGFloat?] { same(texts[1], .title, 1, 110, .max, tall) }
        // And together, in an order of its own each time.
        var random = SystemRandomNumberGenerator()
        for _ in 0..<1500 {
            same(
                texts.randomElement(using: &random)!, styles.randomElement(using: &random)!, [0.8, 1, 1.3, 1.6, 2].randomElement(using: &random)!,
                CGFloat(Int.random(in: 60...340, using: &random)), [1, 2, 3, 5, .max].randomElement(using: &random)!, [nil, 45, 67.5].randomElement(using: &random)!)
        }
        // More than it keeps, and then the first again.
        for index in 0..<4200 { _ = Lines.layout("text \(index)", style: .small, scale: 1, room: 100) }
        same(texts[1], .title, 1, 110, 3, nil)
    }

    /// S2. What a person sees of a server that is slow, and of one that does not start.
    func testAServerThatIsSlowOrDoesNotStartIsSaidInWords() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // No startup file of the person runs for a test.
        let shell = getenv("SHELL").map { String(cString: $0) }
        setenv("SHELL", "/usr/bin/false", 1)
        defer { if let shell { setenv("SHELL", shell, 1) } else { unsetenv("SHELL") } }
        func outcome(_ script: String) async throws -> ServerLauncher.Outcome {
            let file = folder.appendingPathComponent("server-\(UUID().uuidString)")
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return await ServerLauncher(binary: file).start(location: RuntimeLocation(directory: folder))
        }
        let began = Date()
        let slow = try await outcome("sleep 8")
        XCTAssertEqual(slow, .ready)
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 7.5, "it is waited for")
        let dump = "printf '\\033[2J\\033[1;31m──────────────\\n\\033[0m  error: the socket is in use by another server\\n   at src/server.rs:10\\n──────\\n' >&2; exit 1"
        guard case let .failed(why) = try await outcome(dump) else { return XCTFail("started") }
        XCTAssertEqual(why, "It did not start: the socket is in use by another server.")
        XCTAssertEqual(
            ServerLauncher.words(#"Error: Custom { kind: Other, error: "/a/b.sock does not answer like a Orchestrator runtime, leaving it alone" }"#),
            "/a/b.sock does not answer like a Orchestrator runtime, leaving it alone")
        XCTAssertFalse(why.unicodeScalars.contains { $0.value < 32 || $0.value == 0x2500 }, why)
        for said in [
            "the runtime is not answering yet. Run `orchestrator runtime teardown` to end it", "error: not answering\nhint: orchestrator server stop --force", "kill 5715 and start again, please",
        ] {
            let words = ServerLauncher.words(said)
            for word in ["teardown", "server stop", "--force", "kill"] { XCTAssertFalse(words.contains(word), words) }
            XCTAssertTrue(words.hasPrefix("It did not start"), words)
        }
        XCTAssertTrue(ServerLauncher.words("error: the runtime is not answering yet\nRun `orchestrator runtime teardown`").contains("not answering yet"))
        // What the runtime says of one that is there (fixer 27535e28).
        let waits = try await outcome("echo 'not answering yet'; echo 'orchestrator: waiting for the runtime that is there (process 7)' >&2; echo 'orchestrator: a runtime is there and does not answer yet. It is process 7, its log is /a/b.log. Nothing was ended and nothing was started.' >&2")
        XCTAssertEqual(waits, .waiting("A runtime is there and does not answer yet. It is process 7, its log is /a/b.log. Nothing was ended and nothing was started."))
        let gone = try await outcome("echo 'orchestrator: a runtime is there but its API socket /a/b.sock is gone. It is process 7, its log is /a/b.log. Nothing was ended. `orchestrator attach` still shows it.' >&2; exit 1")
        XCTAssertEqual(gone, .unreachable("A runtime is there but its API socket /a/b.sock is gone. It is process 7, its log is /a/b.log. Nothing was ended. `orchestrator attach` still shows it."))
        guard case let .unreachable(ends) = try await outcome("echo 'orchestrator: a runtime is there but its API is silent. Run orchestrator runtime teardown' >&2; exit 1") else { return XCTFail("started") }
        XCTAssertFalse(ends.contains("teardown"), ends)
        // 136: a start that does not end is waited for so long, and said.
        let hangBegan = Date()
        let file = folder.appendingPathComponent("hangs")
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let hangs = ServerLauncher(binary: file)
        hangs.limit = 1
        let hung = await hangs.start(location: RuntimeLocation(directory: folder))
        XCTAssertEqual(hung, .waiting("The start did not end in 1 seconds. Nothing was ended. Waiting."))
        XCTAssertLessThan(Date().timeIntervalSince(hangBegan), 10)
        guard case let .failed(nothing) = try await outcome("exit 1") else { return XCTFail("started") }
        XCTAssertTrue(nothing.contains("logs"), nothing)
        guard case let .failed(long) = try await outcome("printf 'word %.0s' $(seq 900) >&2; exit 1") else { return XCTFail("started") }
        XCTAssertLessThan(long.count, 340)
    }

    /// 117. A server that is there and does not answer is never called gone, and nothing
    /// is started over it. One that is proven gone may be started, by the person.
    @MainActor
    func testAServerThatIsThereAndDoesNotAnswer() async throws {
        let folder = URL(fileURLWithPath: "/tmp/na-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = RuntimeLocation(directory: folder)
        let started = folder.appendingPathComponent("started")
        let binary = folder.appendingPathComponent("server")
        try Data("#!/bin/sh\ntouch \(started.path)\necho 'error: the disk is full' >&2\nexit 1\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        // A listener of another process, that takes nobody.
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        other.arguments = [
            "-c", "import socket,sys,time\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\nprint('up',flush=True)\ntime.sleep(300)",
            location.apiSocket,
        ]
        let up = Pipe()
        other.standardOutput = up
        try other.run()
        defer { if other.isRunning { other.terminate() } }
        _ = up.fileHandleForReading.readData(ofLength: 2)
        XCTAssertEqual(UnixSocket.holder(of: location.apiSocket), .process(other.processIdentifier))
        XCTAssertEqual(UnixSocket.holder(of: location.apiSocket + "x"), .nobody)
        // Another user's place, one that is a link, and a folder that is closed.
        XCTAssertEqual(UnixSocket.holder(of: "/var/run/syslog"), .unknown)
        let link = folder.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: location.apiSocket)
        XCTAssertEqual(UnixSocket.holder(of: link), .unknown)
        XCTAssertEqual(UnixSocket.holder(of: "/var/root/x"), .unknown)
        // Its folder by a link (132).
        let byLink = folder.path + "/by-link"
        try FileManager.default.createSymbolicLink(atPath: byLink, withDestinationPath: folder.path)
        XCTAssertEqual(UnixSocket.holder(of: byLink + "/" + (location.apiSocket as NSString).lastPathComponent), .process(other.processIdentifier))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: binary))
        let shell = getenv("SHELL").map { String(cString: $0) }
        setenv("SHELL", "/usr/bin/false", 1)
        defer { if let shell { setenv("SHELL", shell, 1) } else { unsetenv("SHELL") } }
        for _ in 0..<3 {
            await store.refresh()
            XCTAssertEqual(store.phase, .notAnswering(pid: other.processIdentifier))
            store.tryAgain()
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "nothing is started over it")
        XCTAssertTrue(other.isRunning)
        other.terminate()
        other.waitUntilExit()
        // When the kernel does not say, it is never called gone and never started.
        store.holder = { _ in .unknown }
        for _ in 0..<2 {
            await store.refresh()
            guard case .there(_, waits: true) = store.phase else { return XCTFail("\(store.phase)") }
            store.tryAgain()
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "nothing is started on a guess")
        let fresh = SessionStore(location: location, launcher: ServerLauncher(binary: binary))
        fresh.holder = { _ in .unknown }
        await fresh.refresh()
        guard case .there(_, waits: true) = fresh.phase else { return XCTFail("\(fresh.phase)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "nor at the app's start")
        store.holder = { UnixSocket.holder(of: $0) }
        await store.refresh()
        XCTAssertEqual(store.phase, .offline("It ended by itself."))
        await store.refresh()
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "not by itself")
        store.tryAgain()
        for _ in 0..<100 where store.phase != .offline("It did not start: the disk is full.") {
            await store.refresh()
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.phase, .offline("It did not start: the disk is full."))
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path))
    }

    /// 134. The app's own look at the kernel, with the kernel's answers refused one kind at a
    /// time by the runtime's library (tests/support/kernel_hides.c). Without it, the same
    /// program finds the holder, and with it the library is seen to answer.
    func testWhatTheKernelRefusesIsUnknown() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
        let folder = URL(fileURLWithPath: "/tmp/kh-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let core = root.appendingPathComponent("desktop/Sources/OrchestratorCore")
        try Data("""
            import Darwin
            if CommandLine.arguments[1] == "--refused" {
                errno = 0
                print(proc_listallpids(nil, 0) == 0 && errno == EPERM ? "refused" : "answered")
            } else {
                switch UnixSocket.holder(of: CommandLine.arguments[1]) {
                case let .process(pid): print("process \\(pid)")
                case .nobody: print("nobody")
                case .unknown: print("unknown")
                }
            }
            """.utf8).write(to: folder.appendingPathComponent("main.swift"))
        func run(_ tool: String, _ arguments: [String], _ environment: [String: String] = [:]) throws -> String {
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path, "TMPDIR": folder.path + "/"].merging(environment) { $1 }
            process.standardOutput = out
            process.standardError = out
            try process.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(arguments): \(text)")
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let look = folder.appendingPathComponent("look").path, library = folder.appendingPathComponent("hides.dylib").path
        _ = try run("/usr/bin/xcrun", ["swiftc", "-O", "-module-cache-path", folder.path + "/cache", "-o", look,
            core.appendingPathComponent("UnixSocket.swift").path, core.appendingPathComponent("Bincode.swift").path,
            folder.appendingPathComponent("main.swift").path])
        _ = try run("/usr/bin/xcrun", ["clang", "-dynamiclib", "-o", library, root.appendingPathComponent("tests/support/kernel_hides.c").path])
        let socket = folder.appendingPathComponent("s").path
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        other.arguments = ["-c", "import socket,sys,time\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\nprint('up',flush=True)\ntime.sleep(120)", socket]
        let up = Pipe()
        other.standardOutput = up
        try other.run()
        defer { other.terminate() }
        _ = up.fileHandleForReading.readData(ofLength: 2)
        XCTAssertEqual(try run(look, [socket]), "process \(other.processIdentifier)", "the control")
        XCTAssertEqual(try run(look, ["--refused"], ["DYLD_INSERT_LIBRARIES": library, "KERNEL_HIDES": "list"]), "refused", "the library answers")
        XCTAssertEqual(try run(look, [socket], ["DYLD_INSERT_LIBRARIES": library]), "process \(other.processIdentifier)", "it refuses nothing by itself")
        for hidden in ["list", "others", "descriptors", "sockets"] {
            XCTAssertEqual(try run(look, [socket], ["DYLD_INSERT_LIBRARIES": library, "KERNEL_HIDES": hidden]), "unknown", hidden)
            XCTAssertEqual(try run(look, [socket + "x"], ["DYLD_INSERT_LIBRARIES": library, "KERNEL_HIDES": hidden]), "unknown", "nobody, as far as it can say: \(hidden)")
        }
    }

    /// 133 and the button: the kernel is looked at once in three seconds, and only after the
    /// kernel did not say for a while may the person start one, which the runtime refuses
    /// while anything has the place.
    @MainActor
    func testWhatCanNotBeToldIsStartedOnlyByHandAndLate() async throws {
        let folder = URL(fileURLWithPath: "/tmp/sa-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appendingPathComponent("server"), started = folder.appendingPathComponent("started")
        try Data("#!/bin/sh\ntouch \(started.path)\necho 'not answering yet'\necho 'orchestrator: the system does not say whether a runtime is there, and nothing answers yet, its log is /a/b.log. Nothing was ended and nothing was started.' >&2\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let store = SessionStore(location: RuntimeLocation(directory: folder), launcher: ServerLauncher(binary: binary, environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path]))
        final class Count: @unchecked Sendable { var looks = 0 }
        let count = Count()
        store.holder = { _ in count.looks += 1; return .unknown }
        for _ in 0..<5 { await store.refresh() }
        XCTAssertEqual(count.looks, 1, "once in three seconds")
        guard case .there(_, waits: true) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertNotNil(store.unknownSince)
        store.startAnyway()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "not before its time")
        store.beforeStart = 0
        store.startAnyway()
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: started.path) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path), "the runtime was asked")
        XCTAssertEqual(store.phase, .there("The system does not say whether a runtime is there, and nothing answers yet, its log is /a/b.log. Nothing was ended and nothing was started.", waits: true))
        // Who is found later ends the offer.
        store.holder = { _ in .process(1) }
        store.tryAgain()
        for _ in 0..<40 where store.unknownSince != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(store.unknownSince)
    }

    /// 117 against the real runtime, when its binary is given: one that has the place and
    /// never answers, and one that the kernel does not tell, in a home of the test's own.
    @MainActor
    func testTheRealRuntimeSaysWhatIsThere() async throws {
        guard let path = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_RUNTIME"] else { throw XCTSkip("no runtime given") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
        let folder = URL(fileURLWithPath: "/tmp/rr-\(getpid())")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = RuntimeLocation(directory: folder)
        let library = folder.appendingPathComponent("hides.dylib").path
        let clang = Process()
        clang.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        clang.arguments = ["clang", "-dynamiclib", "-o", library, root.appendingPathComponent("tests/support/kernel_hides.c").path]
        clang.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path + "/home", "TMPDIR": folder.path + "/"]
        try clang.run()
        clang.waitUntilExit()
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        other.arguments = ["-c", "import socket,sys,time\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\nprint('up',flush=True)\ntime.sleep(300)", location.apiSocket]
        let up = Pipe()
        other.standardOutput = up
        try other.run()
        defer { other.terminate() }
        _ = up.fileHandleForReading.readData(ofLength: 2)
        let home = ["PATH": "/usr/bin:/bin", "HOME": folder.path + "/home", "TMPDIR": folder.path + "/", "SHELL": "/bin/sh"]
        let there = await ServerLauncher(binary: URL(fileURLWithPath: path), environment: home).start(location: location)
        // A runtime that took the place is ended by its pid, it is of this test's home.
        defer { Self.endServers(of: folder.path + "/home") }
        guard case let .waiting(words) = there else { return XCTFail("bound and not listening: \(there)") }
        XCTAssertTrue(words.contains("process \(other.processIdentifier)") && words.contains("Nothing was ended"), words)
        let hidden = await ServerLauncher(binary: URL(fileURLWithPath: path), environment: home.merging(["DYLD_INSERT_LIBRARIES": library, "KERNEL_HIDES": "others"]) { $1 }).start(location: location)
        guard case let .waiting(told) = hidden else { return XCTFail("\(hidden)") }
        XCTAssertTrue(told.contains("does not say"), told)
        for word in ["teardown", "kill", "--force", "server stop"] { XCTAssertFalse((words + told).contains(word)) }
        XCTAssertTrue(other.isRunning, "it was left alone")
        // One that takes the connection and never answers.
        other.terminate()
        other.waitUntilExit()
        try? FileManager.default.removeItem(atPath: location.apiSocket)
        let taker = Process()
        taker.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        taker.arguments = ["-c", "import socket,sys,time\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\ns.listen(64)\nprint('up',flush=True)\ntime.sleep(300)", location.apiSocket]
        let ready = Pipe()
        taker.standardOutput = ready
        try taker.run()
        defer { taker.terminate() }
        _ = ready.fileHandleForReading.readData(ofLength: 2)
        let silent = await ServerLauncher(binary: URL(fileURLWithPath: path), environment: home).start(location: location)
        guard case let .waiting(said) = silent else { return XCTFail("\(silent)") }
        XCTAssertFalse(said.contains("Custom {"), said)
        XCTAssertTrue(taker.isRunning)
        XCTAssertTrue(said.contains("does not answer yet"), said)
        print("real runtime, one that takes and does not answer:", said)
        print("real runtime:", words, "|", told)
    }

    /// Servers that a test started in its own home, found by that home alone.
    static func endServers(of home: String) {
        let list = Process(), out = Pipe()
        list.executableURL = URL(fileURLWithPath: "/bin/ps")
        list.arguments = ["-Ewwax", "-o", "pid=,command="]
        list.standardOutput = out
        try? list.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        list.waitUntilExit()
        for line in text.split(separator: "\n") where line.contains(" server ") && line.contains("HOME=\(home) ") {
            if let pid = Int32(line.split(separator: " ").first ?? "") { kill(pid, SIGTERM) }
        }
    }

    /// A message that can not be kept on disk is said, stays, and the notice goes when a
    /// save works again. The write fails here by a folder that can not be written, as it
    /// does on a full disk.
    func testTextThatCanNotBeKeptIsSaidAndStays() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = PictureTests().model()
        let files = MessageFile(directory: folder.appendingPathComponent("inner"))
        model.messageFile = files
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        model.draft = "a long plan"
        model.saveMessagesNow()
        XCTAssertEqual(model.notice, AppModel.notKept)
        XCTAssertEqual(model.draft, "a long plan")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        model.saveMessagesNow()
        XCTAssertNil(model.notice)
        XCTAssertEqual(files.load().draft, "a long plan")
    }

    /// A runtime folder that can not be read is never called gone and nothing is started.
    @MainActor
    func testAFolderWithoutPermissionIsNotTakenForNothing() async throws {
        let folder = URL(fileURLWithPath: "/tmp/np-\(getpid())")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let started = URL(fileURLWithPath: "/tmp/np-\(getpid())-started")
        defer { try? FileManager.default.removeItem(at: started) }
        let binary = URL(fileURLWithPath: "/tmp/np-\(getpid())-server")
        defer { try? FileManager.default.removeItem(at: binary) }
        try Data("#!/bin/sh\ntouch \(started.path)\nexit 1\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        let store = SessionStore(location: RuntimeLocation(directory: folder.appendingPathComponent("inner")), launcher: ServerLauncher(binary: binary, environment: ["PATH": "/usr/bin:/bin"]))
        store.patience = 0
        for _ in 0..<3 { await store.refresh() }
        guard case .there(_, waits: true) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path), "nothing is started")
    }

    /// S2. No light and no question where there is no runtime.
    func testNobodyWorksAndNobodyAsksWhereNoRuntimeIs() {
        let model = PictureTests().model()
        func show(_ phase: Phase, master: PaneInfo?) {
            model.store.show(phase: phase, rows: [], journal: [], master: master, masterState: .working)
            spin(0.1)
        }
        show(.live, master: PictureTests.master)
        XCTAssertTrue(model.strands.masterWorks)
        for phase in [Phase.offline("gone"), .notAnswering(pid: 1), .there("x", waits: false), .versionMismatch(server: 9), .starting] {
            show(phase, master: PictureTests.master)
            XCTAssertFalse(model.strands.masterWorks, "\(phase)")
        }
        XCTAssertTrue(Phase.offline("").isGone)
        XCTAssertFalse(Phase.reconnecting(since: Date()).isGone, "its last picture stays readable")
        show(.live, master: PictureTests.master)
        XCTAssertTrue(model.strands.masterWorks)
    }

    /// The last picture of a runtime that is gone stands back, and comes forward again.
    func testALastPictureStandsBack() throws {
        let rig = try BreakerRig(size: CGSize(width: 1180, height: 800), scale: 1, dark: true, moves: false)
        defer { rig.close() }
        func strength() throws -> CGFloat {
            var strength: CGFloat = 1, view: NSView? = try XCTUnwrap(rig.terminal)
            while let now = view, now !== rig.stage {
                strength *= min(now.alphaValue, CGFloat(now.layer?.opacity ?? 1))
                view = now.superview
            }
            return strength
        }
        func show(_ phase: Phase) {
            rig.model.store.show(phase: phase, rows: [], journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(3)
            rig.stage.layoutSubtreeIfNeeded()
        }
        show(.live)
        XCTAssertEqual(try strength(), 1, accuracy: 0.01)
        for gone in [Phase.notAnswering(pid: 1), .versionMismatch(server: 9)] {
            show(gone)
            XCTAssertEqual(try strength(), 0.3, accuracy: 0.05)
        }
        show(.offline("gone"))
        XCTAssertEqual(try strength(), 0.3, accuracy: 0.05)
        // From the real layers, which the other pictures do not draw.
        do {
            let layer = try XCTUnwrap(rig.stage.layer)
            let size = rig.stage.bounds.size
            let image = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image)).cgContext
            context.setFillColor(CGColor(red: 0.03, green: 0.16, blue: 0.17, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
            }
            let screen = try XCTUnwrap(rig.terminal).screen
            screen.feed(text: (0..<60).map { "\($0) " + String(repeating: "a word of the last picture ", count: 5) }.joined(separator: "\r\n"))
            spin(0.3)
            screen.display()
            rig.stage.displayIfNeeded()
            layer.render(in: context)
            // Between its rim and its words the card is of one color.
            let near = stride(from: 290, to: 470, by: 1).flatMap { y in
                stride(from: 376, to: 480, by: 3).compactMap { image.colorAt(x: $0, y: y)?.usingColorSpace(.deviceRGB)?.greenComponent }
            }
            XCTAssertLessThan((near.max() ?? 1) - (near.min() ?? 0), 0.02, "text shows through it")
            if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try MockupGateTests.write(image, "\(directory)/stands-back-layers.png")
            }
        }
        show(.live)
        XCTAssertEqual(try strength(), 1, accuracy: 0.01)
    }
}
