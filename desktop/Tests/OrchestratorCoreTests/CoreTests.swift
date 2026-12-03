import XCTest

@testable import OrchestratorCore

final class WireTests: XCTestCase {
    private func fixture() throws -> [String: Data] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/wire.txt")
        var found: [String: Data] = [:]
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: " ")
            var data = Data()
            var index = parts[2].startIndex
            while index < parts[2].endIndex {
                let next = parts[2].index(index, offsetBy: 2)
                data.append(UInt8(parts[2][index..<next], radix: 16)!)
                index = next
            }
            found["\(parts[0]) \(parts[1])"] = data
        }
        return found
    }

    func testWritesWhatRustWrites() throws {
        let fixture = try fixture()
        let messages: [String: ClientMessage] = [
            "hello": .hello(version: 22, cols: 300, rows: 50, cellWidth: 16, cellHeight: 70000),
            "input": .input(Data([0x1B, 0x5B, 0x41, 0xFF])),
            "clipboard_image": .clipboardImage(ext: "png", Data([1, 2, 3])),
            "resize": .resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16),
            "detach": .detach,
            "scroll": .scroll(up: false, lines: 3, column: 260, row: nil, modifiers: 4),
            "observe": .observe(target: "w1:p1"),
            "control": .control(target: "w1:p1", takeover: true),
            "mouse": .mouse(.drag(.middle), column: 9, row: 8, modifiers: 1),
        ]
        for (name, message) in messages {
            XCTAssertEqual(message.encoded(), fixture["client \(name)"], name)
        }
        XCTAssertEqual(messages.count, fixture.keys.filter { $0.hasPrefix("client") }.count)
    }

    func testReadsWhatRustWrites() throws {
        let fixture = try fixture()
        let messages: [String: ServerMessage] = [
            "welcome": .welcome(version: 22, error: "no"),
            "terminal": .terminal(
                seq: 70000, width: 80, height: 24, full: true, bytes: Data("\u{1b}[Hhi".utf8)),
            "graphics": .graphics(Data([9, 9, 9])),
            "shutdown": .shutdown(reason: nil),
            "notify": .notify(message: "m", body: "b"),
            "clipboard": .clipboard("aGk="),
            "mouse_capture": .mouseCapture(true),
            "bell": .bell(2),
            "keyboard": .keyboard(flags: 31, modifyOtherKeys: 2),
        ]
        for (name, message) in messages {
            XCTAssertEqual(try ServerMessage.decode(fixture["server \(name)"]!), message, name)
        }
        XCTAssertEqual(messages.count, fixture.keys.filter { $0.hasPrefix("server") }.count)
    }

    func testEveryTruncationIsAnErrorAndNotACrash() throws {
        for (name, data) in try fixture() where name.hasPrefix("server") {
            for end in 0..<data.count {
                XCTAssertThrowsError(try ServerMessage.decode(data.prefix(end)), "\(name) \(end)")
            }
            XCTAssertThrowsError(try ServerMessage.decode(data + [0]), name)
        }
    }

    func testRandomBytesNeverCrash() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<50_000 {
            let count = Int.random(in: 0..<64, using: &random)
            let data = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &random) })
            _ = try? ServerMessage.decode(data)
            var splitter = FrameSplitter(limit: 1024)
            _ = try? splitter.push(data)
        }
    }

    func testFramesComeOutHoweverTheyArrive() throws {
        let one = ClientMessage.observe(target: "a").framed()
        let two = ClientMessage.detach.framed()
        let stream = one + two + one
        for size in 1...stream.count {
            var splitter = FrameSplitter()
            var frames: [Data] = []
            var offset = 0
            while offset < stream.count {
                let end = min(offset + size, stream.count)
                frames += try splitter.push(stream.subdata(in: offset..<end))
                offset = end
            }
            XCTAssertEqual(frames, [one.dropFirst(4), two.dropFirst(4), one.dropFirst(4)].map { Data($0) })
        }
        var splitter = FrameSplitter(limit: 10)
        XCTAssertThrowsError(try splitter.push(Data([11, 0, 0, 0])))
    }

    func testUnknownMessagesAreSkipped() throws {
        XCTAssertEqual(try ServerMessage.decode(Data([77, 1, 2, 3])), .other(77))
    }
}

final class QuestionTests: XCTestCase {
    let permission = """
        ⏺ I will run the tests now.

        ──────────────────────────────────
         Bash command

           rm -rf build/cache

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and do not ask again for rm commands
           3. No, and tell Claude what to do differently (esc)

         Esc to cancel
        """

    func testPermissionPromptKeepsItsExactText() {
        let question = Question.detect(screen: permission)
        XCTAssertEqual(
            question?.text, ["Bash command", "", "rm -rf build/cache", "", "Do you want to proceed?"])
        XCTAssertEqual(question?.options.count, 3)
        XCTAssertEqual(question?.options.first, "Yes")
    }

    func testAnOptionListInsideABox() {
        let question = Question.detect(screen: """
            ╭────────────────────╮
            │ Trust this folder? │
            │ ❯ 1. Yes           │
            │   2. No            │
            ╰────────────────────╯
            """)
        XCTAssertEqual(question?.text, ["Trust this folder?"])
        XCTAssertEqual(question?.options, ["Yes", "No"])
    }

    func testANumberedListInProseIsNotAMenuWhenItDoesNotStartAtOne() {
        let question = Question.detect(screen: "see\n2. b\n3. c\nAllow? (y/n)")
        XCTAssertEqual(question?.options, [])
        XCTAssertEqual(question?.text.last, "Allow? (y/n)")
    }

    func testAChangedCommandIsAnotherQuestion() {
        let other = permission.replacingOccurrences(of: "build/cache", with: "/")
        XCTAssertNotEqual(
            Question.detect(screen: permission)?.fingerprint,
            Question.detect(screen: other)?.fingerprint)
    }

    func testHiddenCharactersAreRemoved() {
        let question = Question.detect(
            screen: "Delete \u{202E}txt.a\u{202C}\u{200B}\u{7}?\n1. Yes\n2. No")
        XCTAssertEqual(question?.text, ["Delete txt.a?"])
    }

    func testEmptyScreens() {
        XCTAssertNil(Question.detect(screen: ""))
        XCTAssertNil(Question.detect(screen: "\n \n"))
    }

    func testSentences() {
        XCTAssertEqual(
            Text.sentence("# Task\n"), "Task")
        XCTAssertEqual(
            Text.sentence("Fix the login test that fails on CI. Then report back."),
            "Fix the login test that fails on CI.")
        XCTAssertEqual(Text.sentence(String(repeating: "a", count: 300)).count, 300)
        XCTAssertEqual(Text.sentence(""), "")
    }

    func testActivity() {
        XCTAssertEqual(
            Activity.line(screen: "⏺ Read file\n✻ Running the tests… (48s · esc)", state: .working),
            "Running the tests…")
        // A single word only turns to show that it lives.
        XCTAssertEqual(Activity.line(screen: "⏺ Read file\n✻ Brewing… (48s · esc)", state: .working), "Read file")
        XCTAssertEqual(Activity.line(screen: "✻ Brewing… (48s · esc)", state: .working), "Brewing…")
        // Wrapped rows are one sentence, what follows is not part of it.
        XCTAssertEqual(
            Activity.line(screen: "⏺ Both tests are red,\n  so I look.\n  ⎿  12 lines\n\n  other", state: .done),
            "Both tests are red, so I look.")
        XCTAssertEqual(
            Activity.line(screen: "⏺ Three things:\n  1. one\n  2. two", state: .done), "Three things:")
        // B58. A wrapped row that starts with an option of a command, a sign or a
        // quote mark is the same sentence. Only a mark with a space after it is a list.
        XCTAssertEqual(
            Activity.line(screen: "⏺ ZAL https://example.com/a?b=c\n  --dangerously-skip-permissions --model claude-opus-5-5", state: .idle),
            "ZAL https://example.com/a?b=c --dangerously-skip-permissions --model claude-opus-5-5")
        XCTAssertEqual(Activity.line(screen: "⏺ It costs\n  +4 MB and\n  >3 s", state: .idle), "It costs +4 MB and >3 s")
        XCTAssertEqual(Activity.line(screen: "⏺ Two things:\n  - one\n  + two", state: .done), "Two things:")
        XCTAssertEqual(Activity.line(screen: "⏺ Here:\n  > quoted", state: .done), "Here:")
        XCTAssertEqual(Activity.line(screen: "⏺ Before\n  ---", state: .done), "Before")
        let long = String(repeating: "word ", count: 30) + "end."
        XCTAssertEqual(Activity.line(screen: "⏺ \(long) And more.", state: .done), long)
        XCTAssertEqual(
            Activity.line(screen: "⏺ All 12 tests pass\n❯ ", state: .done), "All 12 tests pass")
        XCTAssertNil(Activity.line(screen: "", state: .idle))
        // Never a raw row, a command or a path.
        XCTAssertNil(Activity.line(screen: "total 48\ndrwxr-xr-x  6 me wheel\n$ ls -la /tmp", state: .working))
        XCTAssertEqual(Activity.line(screen: "⏺ Bash(cd /a/b && rm -rf x)", state: .working), "Running a command")
        XCTAssertEqual(Activity.line(screen: "⏺ Read(/Users/me/src/atlas.rs)", state: .working), "Reading atlas.rs")
        XCTAssertEqual(Activity.line(screen: "⏺ All good (see notes)", state: .done), "All good (see notes)")
    }
}

final class RowTests: XCTestCase {
    func row(_ id: String, _ state: RowState) -> AgentRow {
        AgentRow(id: id, name: id, state: state, since: Date())
    }

    func testWhatNeedsYouLeadsAndTheRestKeepsItsPlace() {
        var order = RowOrder()
        let rows = [row("a", .done), row("b", .working), row("c", .needsYou), row("d", .failed), row("e", .working)]
        XCTAssertEqual(order.update(rows, frozen: false).map(\.id), ["c", "d", "a", "b", "e"])
        // A turn between working and done moves nobody.
        let turned = [row("a", .working), row("b", .done), row("c", .needsYou), row("d", .failed), row("e", .idle)]
        XCTAssertEqual(order.update(turned, frozen: false).map(\.id), ["c", "d", "a", "b", "e"])
    }

    func testNothingMovesWhileFrozen() {
        var order = RowOrder()
        _ = order.update([row("a", .working), row("b", .working)], frozen: false)
        let held = order.update(
            [row("a", .working), row("b", .needsYou), row("c", .needsYou)], frozen: true)
        XCTAssertEqual(held.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(held[1].state, .needsYou)
        let removed = order.update([row("b", .needsYou), row("c", .done)], frozen: true)
        XCTAssertEqual(removed.map(\.id), ["b", "c"])
    }

    func snapshot(status: String, agent: Bool = true) throws -> SessionSnapshot {
        let agents = agent
            ? """
            {"pane_id":"w1:p2","terminal_id":"t2","workspace_id":"w1","tab_id":"w1:t2",
             "name":"tests","agent":"claude","agent_status":"\(status)","state_change_seq":4,
             "revision":1,"focused":false}
            """ : ""
        let json = """
            {"version":"0.9.5","protocol":22,"layouts":[],
             "workspaces":[{"workspace_id":"w1","label":"a"}],
             "tabs":[{"tab_id":"w1:t1","workspace_id":"w1"},{"tab_id":"w1:t2","workspace_id":"w1"}],
             "panes":[
              {"pane_id":"w1:p1","terminal_id":"t1","workspace_id":"w1","tab_id":"w1:t1",
               "agent_status":"idle","revision":1},
              {"pane_id":"w1:p2","terminal_id":"t2","workspace_id":"w1","tab_id":"w1:t2",
               "agent_status":"\(status)","revision":1}],
             "agents":[\(agents)]}
            """
        return try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
    }

    func build(_ snapshot: SessionSnapshot, _ kinds: [JournalEntry.Kind]) -> [AgentRow] {
        let journal = kinds.enumerated().map { index, kind in
            JournalEntry(
                seq: UInt64(index + 1), atMs: UInt64(index) * 1000, kind: kind, paneID: "w1:p2",
                parentPaneID: kind == .spawned ? "w1:p1" : nil, name: "tests",
                text: kind == .prompted ? "Fix the failing tests in the parser. Report." : nil)
        }
        return RowBuilder.rows(
            snapshot: snapshot, journal: journal, screens: [:], places: [:], firstSeen: [:],
            now: Date())
    }

    func testMasterIsNotARow() throws {
        let rows = build(try snapshot(status: "working"), [.spawned, .prompted, .working])
        XCTAssertEqual(rows.map(\.id), ["w1:p2"])
        XCTAssertEqual(rows[0].task, "Fix the failing tests in the parser.")
        // Split from master's pane: the orchestrator is nobody's parent among the rows.
        XCTAssertNil(rows[0].parent)
        XCTAssertEqual(rows[0].since, Date(timeIntervalSince1970: 2))
    }

    /// An agent with agents of its own: joined by who opened its task, else by the pane it
    /// was split from, right after its parent, and never to the orchestrator or itself.
    func testAChildStandsWithItsParent() throws {
        func pane(_ n: Int) -> String {
            #"{"pane_id":"w1:p\#(n)","terminal_id":"t\#(n)","workspace_id":"w1","tab_id":"w1:t\#(n)","agent_status":"working","revision":1}"#
        }
        func agent(_ n: Int, _ name: String, _ status: String) -> String {
            #"{"pane_id":"w1:p\#(n)","terminal_id":"t\#(n)","workspace_id":"w1","tab_id":"w1:t\#(n)","name":"\#(name)","agent":"claude","agent_status":"\#(status)","state_change_seq":4,"revision":1,"focused":false}"#
        }
        let names = ["", "docs", "tests", "kid", "grandkid", "loop"]
        let json = """
            {"version":"0.9.6","protocol":22,"layouts":[],"workspaces":[{"workspace_id":"w1","label":"a"}],
             "tabs":[\((1...6).map { #"{"tab_id":"w1:t\#($0)","workspace_id":"w1"}"# }.joined(separator: ","))],
             "panes":[\((1...6).map(pane).joined(separator: ","))],
             "agents":[\((2...6).map { agent($0, names[$0 - 1], $0 == 3 ? "blocked" : "working") }.joined(separator: ","))]}
            """
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        // grandkid was split from kid's pane, kid and loop have tasks opened by others.
        let journal = [JournalEntry(seq: 1, atMs: 0, kind: .spawned, paneID: "w1:p5", parentPaneID: "w1:p4")]
        let rows = RowBuilder.rows(
            snapshot: snapshot, journal: journal, screens: [:], places: [:], firstSeen: [:], now: Date(),
            parents: TaskParent.of([("kid", "docs", "w1:p4"), ("docs", nil, "w1:p2"), ("loop", "loop", "w1:p6"), ("tests", "nobody-here", "w1:p3"), ("old", "docs", nil)]))
        let by = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
        XCTAssertEqual(by["kid"]?.parent, "w1:p2")
        XCTAssertEqual(by["kid"]?.parentName, "docs")
        XCTAssertEqual(by["grandkid"]?.parentName, "kid")
        XCTAssertNil(by["loop"]?.parent, "nobody is its own")
        XCTAssertNil(by["tests"]?.parent, "a parent that is no row is the orchestrator")
        // A new agent of an old name does not get the parent of the one before (138).
        let again = RowBuilder.rows(
            snapshot: snapshot, journal: [], screens: [:], places: [:], firstSeen: [:], now: Date(),
            parents: TaskParent.of([("kid", "docs", "w1:p9")]))
        XCTAssertNil(again.first { $0.name == "kid" }?.parent)
        var order = RowOrder()
        // tests asks, so it comes first, and each child right after its parent.
        XCTAssertEqual(order.update(rows, frozen: false).map(\.name), ["tests", "docs", "kid", "grandkid", "loop"])
        var circle = rows
        circle[circle.firstIndex { $0.name == "docs" }!].parent = by["grandkid"]?.id
        XCTAssertEqual(Set(RowOrder.joined(circle).map(\.id)), Set(rows.map(\.id)), "a circle loses nobody")
    }

    func testStates() throws {
        XCTAssertEqual(build(try snapshot(status: "blocked"), []).first?.state, .needsYou)
        XCTAssertEqual(build(try snapshot(status: "idle"), []).first?.state, .idle)
        XCTAssertEqual(
            build(try snapshot(status: "idle"), [.working, .finished]).first?.state, .done)
        XCTAssertEqual(
            build(try snapshot(status: "unknown", agent: false), [.prompted, .working])
                .first?.state, .failed)
        XCTAssertEqual(
            build(try snapshot(status: "unknown", agent: false), [.working, .finished])
                .first?.state, .done)
        XCTAssertEqual(build(try snapshot(status: "some_new_state"), []).first?.state, .idle)
    }

    func testAPlainShellIsNotAnAgent() throws {
        XCTAssertTrue(build(try snapshot(status: "unknown", agent: false), [.spawned]).isEmpty)
    }

    func testClock() {
        XCTAssertEqual(
            [-3, 5, 65, 3600, 3700, 90000].map { Clock.short($0) },
            ["0s", "5s", "1m", "1h", "1h 1m", "1d"])
    }

    func testPlaceOfAWorktree() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = root.appendingPathComponent("main/.git/worktrees/wt")
        let tree = root.appendingPathComponent("wt/src")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try "ref: refs/heads/fix/x\n".write(
            to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "gitdir: \(git.path)\n".write(
            to: root.appendingPathComponent("wt/.git"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Place.read(cwd: tree.path), Place(repo: "wt", branch: "fix/x"))
    }
}

final class LauncherTests: XCTestCase {
    func testLoginEnvironmentSurvivesNoiseAndDropsRuntimeVariables() {
        let found = ServerLauncher.loginEnvironment(
            base: [
                "HOME": "/nonexistent", "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin",
                "ORCHESTRATOR_RT_SOCKET_PATH": "/x", "KEEP": "a=b\nc",
            ])
        XCTAssertNil(found["ORCHESTRATOR_RT_SOCKET_PATH"])
        XCTAssertEqual(found["KEEP"], "a=b\nc")
    }

    /// Asked of the bundled runtime, with nothing of another one in its
    /// environment. What it can not say is never taken as a yes.
    func testBypassIsAskedOfTheRuntimeAndNeverGuessed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bypass-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func launcher(_ script: String) throws -> ServerLauncher {
            let file = folder.appendingPathComponent("runtime-\(UUID().uuidString)")
            try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return ServerLauncher(binary: file)
        }
        let said = folder.appendingPathComponent("said").path
        let real = try launcher("""
            env | grep ORCHESTRATOR_RT_ && exit 9
            if [ -n "$3" ]; then echo "$1 $2 $3" > \(said); fi
            cat \(said) 2>/dev/null | sed 's/.* //' | grep . || echo unset
            """)
        let first = await real.bypass()
        XCTAssertEqual(first, .unset)
        let on = await real.setBypass(true)
        XCTAssertEqual(on, .on)
        XCTAssertEqual(try String(contentsOfFile: said, encoding: .utf8), "config bypass-permissions on\n")
        let off = await real.setBypass(false)
        XCTAssertEqual(off, .off)
        for script in ["exit 2", "echo on; exit 1", "echo yes", "echo"] {
            let found = await (try launcher(script)).bypass()
            XCTAssertNil(found, script)
        }
        let none = await ServerLauncher(binary: nil).setBypass(true)
        XCTAssertNil(none)
    }

    func testAShellThatHangsDoesNotHangTheApp() {
        let base = ["SHELL": "/usr/bin/tail", "PATH": "/usr/bin", "A": "1"]
        XCTAssertEqual(ServerLauncher.loginEnvironment(base: base, timeout: 0.3)["A"], "1")
    }

    func testARuntimeOfTheOldNameIsFoundAndOneOfTodayWins() {
        let old = "/h/.config/build/build.sock", new = "/h/.config/orchestrator/orchestrator.sock"
        func place(_ up: Set<String>) -> RuntimeLocation {
            RuntimeLocation.resolve(environment: [:], home: "/h", bundled: nil, isUp: up.contains)
        }
        XCTAssertEqual(place([old]).apiSocket, old)
        XCTAssertEqual(place([old]).clientSocket, "/h/.config/build/build-client.sock")
        XCTAssertEqual(place([old, new]).apiSocket, new)
        XCTAssertEqual(place([new]).apiSocket, new)
        // Nothing is up: the place a new runtime will have.
        XCTAssertEqual(place([]).apiSocket, new)
    }

    func testAQuestionSaysWhatMatters() {
        let bash = Question(
            text: ["Bash command", "", "cargo nextest run --workspace", "Run the whole test suite", "", "Do you want to proceed?"],
            options: ["Yes", "No"])
        XCTAssertEqual(bash.matter, ["cargo nextest run --workspace", "Run the whole test suite"])
        XCTAssertEqual(bash.gist, "cargo nextest run --workspace?")
        // The agent's own question wins over the header of what it would run (breaker, mutation 19).
        let own = Question(
            text: ["Bash command", "", "psql -f migrate.sql", "", "Should I run the migration against the copy first?"],
            options: ["Yes", "No"])
        XCTAssertEqual(own.gist, "Should I run the migration against the copy first?")
        let plain = Question(text: ["Which color?"], options: ["Red", "Blue"])
        XCTAssertEqual(plain.gist, "Which color?")
        let edit = Question(text: ["Do you want to make this edit to src/a.rs?"], options: ["Yes"])
        XCTAssertEqual(edit.gist, "Do you want to make this edit to src/a.rs?")
        XCTAssertEqual(Question(text: ["Do you want to proceed?"], options: []).gist, "Do you want to proceed?")
        XCTAssertEqual(Question(text: [], options: []).gist, "")
    }

    func testTheInheritedSocketIsIgnored() {
        let location = RuntimeLocation.resolve(
            environment: ["ORCHESTRATOR_RT_SOCKET_PATH": "/live/orchestrator.sock"], home: "/h")
        XCTAssertEqual(location.apiSocket, "/h/.config/orchestrator/orchestrator.sock")
        XCTAssertEqual(
            RuntimeLocation.resolve(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": "/t"], home: "/h")
                .clientSocket, "/t/orchestrator-client.sock")
    }

    func testLogRotates() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = Log(directory: directory, limit: 500, keep: 2)
        for index in 0..<100 { log.info("line \(index)") }
        log.flush()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(files), ["desktop.log", "desktop.1.log", "desktop.2.log"])
    }
}

/// A unit test runs in the person's own home, and what the app writes stays out of
/// their Library. The log of the UI tests landed in it before (Dec 2).
final class HomeTests: XCTestCase {
    func testATestWritesNothingIntoThePersonsLibrary() {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        XCTAssertFalse(Log.shared.directory.path.hasPrefix(library), Log.shared.directory.path)
        XCTAssertFalse(MessageFile.directory(testRun: nil).path.hasPrefix(library), MessageFile.directory(testRun: nil).path)
    }
}

/// The real Claude Code screens of Dec 2, from tests/fixtures/claude-screens.
final class RealScreenTests: XCTestCase {
    static func screen(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("tests/fixtures/claude-screens/\(name).txt"), encoding: .utf8)
    }

    /// What Claude Code asks is read with its options, numbered or not, and its gist
    /// says what is asked, not the title or the tip above it.
    func testTheRealQuestionsAreReadWithTheirOptions() throws {
        let trust = try XCTUnwrap(Question.detect(screen: try Self.screen("folder-trust")))
        XCTAssertEqual(trust.options, ["No, exit", "Yes, I trust this folder"])
        XCTAssertTrue(trust.gist.contains("trust"), trust.gist)
        let permission = try XCTUnwrap(Question.detect(screen: try Self.screen("permission")))
        XCTAssertEqual(permission.options.count, 4)
        XCTAssertEqual(permission.options.last, "No")
        XCTAssertEqual(permission.gist, "Create empty file made-by-a-test.txt?")
        let plan = try XCTUnwrap(Question.detect(screen: try Self.screen("plan-approval")))
        XCTAssertEqual(plan.options, ["Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change"])
        XCTAssertEqual(plan.gist, "Would you like to proceed?")
        let asked = try XCTUnwrap(Question.detect(screen: try Self.screen("question-tool")))
        XCTAssertEqual(asked.options, ["Yes, trust it (Recommended)", "No, close them", "Type something.", "Chat about this"])
        XCTAssertEqual(asked.gist, "Trust it for both?")
    }
}
