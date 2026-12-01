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
        XCTAssertTrue(why.hasPrefix("The server did not start. It said: "), why)
        XCTAssertTrue(why.contains("the socket is in use"), why)
        XCTAssertFalse(why.unicodeScalars.contains { $0.value < 32 || $0.value == 0x2500 }, why)
        for said in [
            "the runtime is not answering yet. Run `orchestrator runtime teardown` to end it", "error: not answering\nhint: orchestrator server stop --force", "kill 5715 and start again, please",
        ] {
            let words = ServerLauncher.words(said)
            for word in ["teardown", "server stop", "--force", "kill"] { XCTAssertFalse(words.contains(word), words) }
            XCTAssertTrue(words.hasPrefix("The server did not start."), words)
        }
        XCTAssertTrue(ServerLauncher.words("error: the runtime is not answering yet\nRun `orchestrator runtime teardown`").contains("not answering yet"))
        guard case let .failed(nothing) = try await outcome("exit 1") else { return XCTFail("started") }
        XCTAssertTrue(nothing.contains("Show Logs"), nothing)
        guard case let .failed(long) = try await outcome("printf 'word %.0s' $(seq 900) >&2; exit 1") else { return XCTFail("started") }
        XCTAssertLessThan(long.count, 340)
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
        for phase in [Phase.offline("gone"), .versionMismatch(server: 9), .starting] {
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
        show(.offline("gone"))
        XCTAssertEqual(try strength(), 0.3, accuracy: 0.05)
        show(.live)
        XCTAssertEqual(try strength(), 1, accuracy: 0.01)
    }
}
