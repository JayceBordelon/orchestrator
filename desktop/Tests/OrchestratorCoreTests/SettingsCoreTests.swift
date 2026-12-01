import XCTest

@testable import OrchestratorCore

/// The files behind Settings, in a folder of the test's own.
final class SettingsCoreTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/nonexistent")
    private var files: SafeFiles { SafeFiles(backups: root.appendingPathComponent("backups")) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    @discardableResult private func put(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func at(_ url: URL) -> String? { SafeFiles.read(url).text }
    /// Nothing half written may lie around.
    private func leftovers() -> [String] { ClaudeHome.names(in: root).filter { $0.hasSuffix(".tmp") } }

    // MARK: Files

    func testAWriteIsOverWhatWasReadAndCanBeTakenBack() throws {
        let url = try put("a.md", "one")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let change = try files.write(url, "two", over: "one")
        XCTAssertEqual(at(url), "two")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o640)
        try files.undo(change)
        XCTAssertEqual(at(url), "one")
        XCTAssertEqual(leftovers(), [])
        let kept = ClaudeHome.names(in: root.appendingPathComponent("backups"))
        XCTAssertEqual(kept.count, 2)
        for name in kept {
            let mode = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("backups/\(name)").path)[.posixPermissions]
            XCTAssertEqual(mode as? Int, 0o600)
        }
    }

    func testWhatSomeoneElseWroteIsNeverOverwritten() throws {
        let url = try put("a.md", "theirs")
        XCTAssertThrowsError(try files.write(url, "mine", over: "one")) {
            XCTAssertEqual($0 as? SafeFileError, .changed(.text("theirs")))
        }
        XCTAssertThrowsError(try files.write(url, "mine", over: nil))
        XCTAssertThrowsError(try files.write(url, nil, over: "one"))
        XCTAssertThrowsError(try files.write(root.appendingPathComponent("gone.md"), "mine", over: "one"))
        let change = try files.write(url, "mine", over: "theirs")
        try put("a.md", "later")
        XCTAssertThrowsError(try files.undo(change))
        XCTAssertEqual(at(url), "later")
        XCTAssertEqual(leftovers(), [])
    }

    /// Between the look and the write is a moment, and an agent can be in it.
    func testAWriteInTheLastMomentIsNotLost() throws {
        let url = try put("a.md", "one")
        for (new, base) in [("mine", "one"), (nil, "one")] as [(String?, String)] {
            try put("a.md", "one")
            var files = files
            files.meanwhile = { try? Data("theirs".utf8).write(to: url, options: .atomic) }
            XCTAssertThrowsError(try files.write(url, new, over: base))
            XCTAssertEqual(at(url), "theirs", "\(new ?? "removed")")
        }
        let fresh = root.appendingPathComponent("b.md")
        var late = files
        late.meanwhile = { try? Data("theirs".utf8).write(to: fresh) }
        XCTAssertThrowsError(try late.write(fresh, "mine", over: nil))
        XCTAssertEqual(at(fresh), "theirs")
        XCTAssertEqual(leftovers(), [])
    }

    func testSeveralAreWrittenTogetherOrNotAtAll() throws {
        let a = try put("a.md", "a"), b = try put("b.md", "b")
        XCTAssertThrowsError(try files.write([(a, "A", "a"), (b, "B", "other")]))
        XCTAssertEqual(at(a), "a")
        XCTAssertEqual(at(b), "b")
        let made = try files.write([(a, "A", "a"), (b, nil, "b")])
        XCTAssertNil(at(b))
        for change in made.reversed() { try files.undo(change) }
        XCTAssertEqual([at(a), at(b)], ["a", "b"])
    }

    func testALinkStaysALink() throws {
        let real = try put("real.md", "one"), link = root.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        _ = try files.write(link, "two", over: "one")
        XCTAssertEqual(at(real), "two")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
    }

    func testWhatIsNoTextIsNotRead() throws {
        let binary = root.appendingPathComponent("b")
        try Data([0xFF, 0xFE, 0, 1]).write(to: binary)
        guard case .unreadable = SafeFiles.read(binary) else { return XCTFail() }
        guard case .unreadable = SafeFiles.read(root) else { return XCTFail() }
        let pipe = root.appendingPathComponent("pipe")
        mkfifo(pipe.path, 0o600)
        guard case .unreadable = SafeFiles.read(pipe) else { return XCTFail() }
        let big = try put("big", String(repeating: "x", count: SafeFiles.limit + 1))
        XCTAssertEqual(SafeFiles.read(big), .tooLarge(SafeFiles.limit + 1))
        XCTAssertEqual(SafeFiles.read(root.appendingPathComponent("none")), .missing)
        let locked = try put("locked", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        guard case .unreadable = SafeFiles.read(locked) else { return XCTFail() }
        let fixed = try put("fixed", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: fixed.path)
        XCTAssertThrowsError(try files.write(fixed, "y", over: "x"))
        XCTAssertEqual(at(fixed), "x")
    }

    func testATestRunWritesNothingOfThePersons() throws {
        let url = try put("a.md", "one")
        XCTAssertThrowsError(try SafeFiles(backups: root, mayWrite: false).write(url, "two", over: "one"))
        XCTAssertEqual(at(url), "one")
        let home = URL(fileURLWithPath: NSHomeDirectory())
        func place(_ environment: [String: String], test: Bool) -> String {
            ClaudeHome.forThisRun(environment: environment, isTest: test, home: home).home.path
        }
        XCTAssertEqual(place([:], test: true), "/nonexistent")
        XCTAssertEqual(place(["ORCHESTRATOR_RT_DESKTOP_HOME": home.path], test: true), "/nonexistent")
        XCTAssertEqual(place(["ORCHESTRATOR_RT_DESKTOP_HOME": root.path], test: true), root.path)
        XCTAssertEqual(place(["ORCHESTRATOR_RT_DESKTOP_HOME": root.path], test: false), home.path)
    }

    // MARK: Secrets

    func testNoSecretIsShownAndNoneIsLost() {
        let secrets = [
            "sk-ant-api03-abcdefghijklmnop", "ghp_abcdefghijklmnopqrstuvwx12", "AKIAABCDEFGHIJKLMNOP", "xoxb-1234567890-abc",
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abc_def-123",
            "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk\n-----END OPENSSH PRIVATE KEY-----",
        ]
        for secret in secrets {
            let text = "before \(secret) after"
            let masked = Masked(text)
            XCTAssertFalse(masked.shown.contains(secret), secret)
            XCTAssertEqual(masked.shown, "before ⟦secret 1⟧ after")
            XCTAssertEqual(masked.restore(masked.shown + " more"), text + " more")
        }
        for (text, secret) in [
            ("password: hunter2!x", "hunter2!x"), ("API_KEY=\"abc123def\"", "abc123def"), ("\"authToken\": \"q1w2e3r4\"", "q1w2e3r4"),
            ("postgres://me:pa55word@db/x", "me:pa55word"), ("Authorization: Bearer abcdef123456", "abcdef123456"),
            ("the password is hunter22", "hunter22"),
        ] {
            XCTAssertFalse(Masked.text(text).contains(secret), Masked.text(text))
            XCTAssertEqual(Masked(text).restore(Masked(text).shown), text)
        }
        for plain in [
            "Token: the one in 1Password", "The secret is out", "no-emdashes-or-semicolons", "token=$TOKEN", "commit 4011c663",
            "api_key: ${{ secrets.KEY }}", "skip-ahead-and-go-on-from-here",
        ] { XCTAssertEqual(Masked.text(plain), plain) }
    }

    func testTheMarkOfASecretIsNotTheFilesOwn() {
        let text = "⟦secret 1⟧ and ghp_abcdefghijklmnopqrstuvwx12"
        let masked = Masked(text)
        XCTAssertEqual(masked.restore(masked.shown), text)
        let many = (0..<30).map { "ghp_abcdefghijklmnopqrstuvwx\($0 + 10)" }.joined(separator: "\n")
        XCTAssertEqual(Masked(many).restore(Masked(many).shown), many)
        XCTAssertEqual(Masked(many).count, 30)
    }

    // MARK: JSON

    func testOneValueChangesAndNothingElse() throws {
        let text = "{\n  \"z\": 1.50,\n  \"on\": {\n    \"b@m\": true,\n    \"a\": \"x\\u00e9/\"\n  },\n  \"list\": [1, {\"q\":null}]\n}\n"
        XCTAssertEqual(try JSONText(text).setting(["on", "b@m"], to: false), text.replacingOccurrences(of: "true", with: "false"))
        XCTAssertEqual(
            try JSONText(text).setting(["on", "new"], to: true), text.replacingOccurrences(of: "x\\u00e9/\"", with: "x\\u00e9/\",\n    \"new\": true"))
        XCTAssertEqual(
            try JSONText(text).setting(["skills", "a b"], to: "off"),
            text.replacingOccurrences(of: "null}]", with: "null}],\n  \"skills\": {\n    \"a b\": \"off\"\n  }"))
        XCTAssertEqual(try JSONText("{}").setting(["a"], to: true), "{\n  \"a\": true\n}")
        XCTAssertEqual(try JSONText("{\"a\":1}").setting(["b"], to: true), "{\"a\":1,\n  \"b\": true}")
        for path in [["z"], ["on", "b@m"], ["on", "a"], ["list"], ["none", "x"]] {
            let after = try JSONText(text).removing(path)
            XCTAssertNoThrow(try JSONText(after), "\(path)")
        }
        XCTAssertEqual(try JSONText(try JSONText(text).setting(["n"], to: true)).removing(["n"]), text)
    }

    func testJSONThatIsNotUnderstoodIsNotTouched() throws {
        for text in ["", "[]", "{", "{\"a\":1,}", "{\"a\":1} x", "// c\n{}", "\u{FEFF}x", "{\"a\":1,\"a\":2}", "{'a':1}"] {
            XCTAssertThrowsError(try JSONText(text), text)
        }
        XCTAssertThrowsError(try JSONText(String(repeating: "{\"a\":", count: 400) + "1" + String(repeating: "}", count: 400)))
        XCTAssertThrowsError(try JSONText("{\"a\":[1]}").setting(["a", "b"], to: true))
    }

    // MARK: Memories

    private func memory(_ name: String, _ body: String = "Body.") -> String {
        "---\nname: \(name)\ndescription: \"What \(name) is\"\nmetadata:\n  node_type: memory\n  type: feedback\n---\n\n\(body)\n"
    }

    func testMemoriesAreReadWithTheirFaults() throws {
        try put("m/MEMORY.md", "- [A](a.md): x\n- [Gone](gone.md) and more\n")
        try put("m/a.md", memory("a", "See [[b]] and [[nothing]], not `[[bin]]`."))
        try put("m/b.md", "---\nname: b\ndescription: old form\ntype: user\n---\nkey is sk-ant-api03-abcdefghijklmnop")
        try put("m/broken.md", "no front")
        try put("m/empty.md", "")
        try put("outside.md", memory("outside"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("m/link.md"), withDestinationURL: root.appendingPathComponent("outside.md"))
        let found = MemoryFolder.read(root.appendingPathComponent("m"))
        XCTAssertEqual(found.memories.map(\.slug), ["a", "b", "broken", "empty"])
        XCTAssertEqual(found.memories.map(\.type), ["feedback", "user", "", ""])
        XCTAssertEqual(found.memories[0].summary, "What a is")
        XCTAssertEqual(found.memories[0].faults, ["Nothing is named nothing."])
        XCTAssertTrue(found.memories[1].faults[0].contains("index does not name"))
        XCTAssertFalse(found.memories[1].body.contains("sk-ant"))
        XCTAssertTrue(found.faults[0].contains("gone.md"))
        XCTAssertEqual(MemoryFolder.read(root.appendingPathComponent("none")).memories, [])
    }

    func testAMemoryIsMadeAndRemovedWithItsLineInTheIndex() throws {
        let folder = root.appendingPathComponent("m")
        try put("m/MEMORY.md", "- [A](a.md): x")
        let text = memory("Über new  thing!")
        let made = try files.write(try MemoryFolder.making(text, in: folder))
        XCTAssertEqual(at(folder.appendingPathComponent("uber-new-thing.md")), text)
        XCTAssertEqual(at(folder.appendingPathComponent("MEMORY.md")), "- [A](a.md): x\n- [Über new  thing!](uber-new-thing.md): What Über new  thing! is\n")
        XCTAssertThrowsError(try files.write(try MemoryFolder.making(text, in: folder)), "the name is taken")
        let gone = try files.write(try MemoryFolder.removing(folder.appendingPathComponent("uber-new-thing.md"), base: text))
        XCTAssertEqual(at(folder.appendingPathComponent("MEMORY.md")), "- [A](a.md): x\n")
        for change in gone.reversed() { try files.undo(change) }
        for change in made.reversed() { try files.undo(change) }
        XCTAssertEqual(at(folder.appendingPathComponent("MEMORY.md")), "- [A](a.md): x")
        XCTAssertEqual(ClaudeHome.names(in: folder), ["MEMORY.md"])
        for bad in ["", "x", memory(""), memory("日本"), memory("memory"), memory("../../x").replacingOccurrences(of: "---\n\n", with: "")] {
            XCTAssertThrowsError(try MemoryFolder.making(bad, in: folder), bad)
        }
        XCTAssertEqual(MemoryFolder.slug("../../etc/x"), "etc-x")
    }

    func testProjectsAreFoundByTheirFolder() throws {
        let home = ClaudeHome(home: root)
        XCTAssertEqual(ClaudeHome.folderName("/Users/me/a.b_c d"), "-Users-me-a-b-c-d")
        try put(".claude/projects/-x/memory/a.md", memory("a"))
        try put(".claude/projects/-x/1.jsonl", "junk\n{\"cwd\":\"/x\"}\n")
        XCTAssertEqual(home.memoryFolders().map(home.projectPlace), ["/x"])
        XCTAssertTrue(home.memoryFolder("/x").path.hasSuffix(".claude/projects/-x/memory"))
        try put(".claude/settings.json", "{\"autoMemoryDirectory\":\"~/mem\"}")
        XCTAssertEqual(home.memoryFolder("/x"), root.appendingPathComponent("mem"))
    }

    // MARK: Instructions, skills, hooks

    func testInstructionsStandInTheOrderInWhichTheyAreRead() throws {
        let home = ClaudeHome(home: root)
        for name in [".claude/CLAUDE.md", ".claude/rules/b/z.md", "CLAUDE.md", "p/CLAUDE.md", "p/q/CLAUDE.local.md", "p/q/CLAUDE.md",
            "p/q/.claude/rules/r.md", "p/q/AGENTS.md", ".zshrc.d/build-master.md"] { try put(name, "x") }
        let base = root.path + "/"
        func short(_ found: [Instruction]) -> [String] { found.map { $0.url.path.replacingOccurrences(of: base, with: "") } }
        XCTAssertEqual(short(home.sharedInstructions(system: root)), ["CLAUDE.md", ".claude/CLAUDE.md", ".claude/rules/b/z.md"])
        XCTAssertEqual(short(home.instructions(root.appendingPathComponent("p/q").path)), [
            "CLAUDE.md", "p/CLAUDE.md", "p/q/CLAUDE.md", "p/q/.claude/rules/r.md", "p/q/CLAUDE.local.md", "p/q/AGENTS.md",
        ])
        XCTAssertEqual(short(home.orchestratorRules()), [".zshrc.d/build-master.md"])
        // After the rename: once, under the name of today, with and without the link of before.
        let rules = root.appendingPathComponent(".zshrc.d")
        for (old, new) in [("build-master.md", "orchestrator.md"), ("build-agent.md", "orchestrator-agent.md")] {
            try? FileManager.default.removeItem(at: rules.appendingPathComponent(old))
            try put(".zshrc.d/" + new, "x")
            try FileManager.default.createSymbolicLink(atPath: rules.appendingPathComponent(old).path, withDestinationPath: new)
        }
        let today = [".zshrc.d/orchestrator.md", ".zshrc.d/orchestrator-agent.md"]
        XCTAssertEqual(short(home.orchestratorRules()), today)
        for old in ["build-master.md", "build-agent.md"] { try FileManager.default.removeItem(at: rules.appendingPathComponent(old)) }
        XCTAssertEqual(short(home.orchestratorRules()), today)
    }

    func testSkillsPluginsAndHooksAreReadAndSwitched() throws {
        let home = ClaudeHome(home: root)
        let settings = """
            {
              "permissions": {"allow": ["WebFetch"], "deny": ["Bash(rm:*)", 4]},
              "skillOverrides": {"b": "off", "c": "name-only"},
              "enabledPlugins": {"one@m": true, "gone@m": false},
              "hooks": {"Stop": [{"matcher": "x", "hooks": [{"type": "command", "command": "run --token=abc123def"}]}, 5], "Bad": 3}
            }
            """
        try put(".claude/settings.json", settings)
        for name in ["a", "b", "c"] { try put(".claude/skills/\(name)/SKILL.md", "---\nname: \(name)\ndescription: >\n  Does\n  \(name).\n---\n") }
        try put(".claude/skills/none/other.md", "")
        try put(".claude/plugins/installed_plugins.json", "{\"plugins\":{\"one@m\":[{\"installPath\":\"\(root.path)/one\"}],\"two@m\":7}}")
        try put("one/.claude-plugin/plugin.json", "{\"description\":\"First\"}")
        try put("one/skills/s/SKILL.md", "")
        let found = home.readExtensions()
        XCTAssertEqual(found.skills.map(\.isOn), [true, false, true])
        XCTAssertEqual(found.skills.map(\.other), [nil, nil, "name-only"])
        XCTAssertEqual(found.skills[0].summary, "Does a.")
        XCTAssertEqual(found.plugins.map(\.id), ["gone@m", "one@m", "two@m"])
        XCTAssertEqual(found.plugins.map(\.isOn), [false, true, false])
        XCTAssertEqual(found.plugins[1].skills, 1)
        XCTAssertEqual(found.hooks.map(\.command), ["run --token=⟦secret 1⟧"])
        XCTAssertEqual(found.deny, ["Bash(rm:*)"])
        XCTAssertTrue(found.hooksRun)
        _ = try files.write([try home.changingSettings(["skillOverrides", "b"], to: nil)])
        _ = try files.write([try home.changingSettings(["disableAllHooks"], to: true)])
        XCTAssertEqual(home.readExtensions().skills.map(\.isOn), [true, true, true])
        XCTAssertFalse(home.readExtensions().hooksRun)
        XCTAssertTrue(at(home.settings)!.contains("\"deny\": [\"Bash(rm:*)\", 4]"))
        try put(".claude/settings.json", "{ broken")
        XCTAssertNotNil(home.readExtensions().problem)
        XCTAssertThrowsError(try home.changingSettings(["disableAllHooks"], to: true))
        XCTAssertEqual(home.readExtensions().skills.count, 3)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".claude"))
        XCTAssertEqual(home.readExtensions(), Extensions())
    }

    // MARK: Transcripts

    private func line(_ type: String, _ text: String, _ more: String = "") -> String {
        "{\"type\":\"\(type)\",\"cwd\":\"/x\",\"timestamp\":\"2026-11-30T10:00:00.000Z\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}]\(more)}}"
    }

    func testSessionsAreListedAndSearched() throws {
        try put("s/1.jsonl", [
            "junk", line("user", "<command>hidden</command>"), line("user", "Please make the renderer fast. Then stop."),
            line("assistant", "The Atlas is ready, key sk-ant-api03-abcdefghijklmnop"),
            "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"text\":\"atlas tool\"}]}}", "{\"type\":\"user\",\"isMeta\":true,\"message\":{\"content\":\"atlas meta\"}}",
        ].joined(separator: "\n"))
        try put("s/2.jsonl", line("user", "hi") + "\n{\"type\":\"ai-title\",\"aiTitle\":\"Old\"}\n" + String(repeating: "{\"pad\":\"\(String(repeating: "x", count: 1000))\"}\n", count: 400)
            + "{\"type\":\"ai-title\",\"aiTitle\":\"Newest title\"}\n")
        try put("s/3.jsonl", "")
        try put("s/4.jsonl", String(repeating: "x", count: 1 << 21))
        let found = Transcript.sessions(root.appendingPathComponent("s"))
        XCTAssertEqual(Set(found.map(\.title)), ["Please make the renderer fast. Then stop.", "Newest title"])
        XCTAssertEqual(found[0].cwd, "/x")
        let said = Transcript.search(found, "atlas")
        XCTAssertEqual(said.map(\.text), ["The Atlas is ready, key ⟦secret 1⟧"])
        XCTAssertFalse(said[0].byPerson)
        XCTAssertNotNil(said[0].date)
        XCTAssertEqual(Transcript.search(found, "abcdefghij"), [])
        XCTAssertEqual(Transcript.search(found, " "), [])
    }

    func testUsageIsWhatTheFileSays() throws {
        func answer(_ id: String, _ input: String, _ out: Int, _ more: String = "") -> String {
            "{\"type\":\"assistant\",\"effort\":\"medium\"\(more),\"message\":{\"id\":\"\(id)\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":\(input),\"cache_read_input_tokens\":100,\"cache_creation_input_tokens\":10,\"output_tokens\":\(out)}}}"
        }
        let url = try put("u.jsonl", [answer("a", "1", 5), answer("a", "1", 20), answer("b", "2", 30), answer("c", "9", 900, ",\"isSidechain\":true"), "{"].joined(separator: "\n"))
        XCTAssertEqual(Transcript.usage(url), SessionUsage(model: "claude-opus-5-5", effort: "medium", context: 142, written: 50))
        XCTAssertNil(Transcript.usage(try put("none.jsonl", "{}\n")))
        XCTAssertNotNil(Transcript.usage(try put("odd.jsonl", answer("a", "\"many\"", -4))))
        let home = ClaudeHome(home: root), id = UUID().uuidString
        try put(".claude/projects/-x/\(id).jsonl", "")
        XCTAssertNotNil(Transcript.file(id, in: home, cwd: nil))
        XCTAssertNil(Transcript.file("../../x", in: home, cwd: "/x"))
    }

    /// B45. A title of spaces is none, and without words there is no row.
    func testASessionTitledWithSpacesIsNamedByItsFirstWords() throws {
        try put("t/1.jsonl", line("user", "Fix the parser") + "\n{\"type\":\"ai-title\",\"aiTitle\":\"   \"}\n")
        try put("t/2.jsonl", "{\"type\":\"ai-title\",\"aiTitle\":\" \\u200b \"}\n")
        XCTAssertEqual(Transcript.sessions(root.appendingPathComponent("t")).map(\.title), ["Fix the parser"])
    }

    /// A search over as much as a long day leaves.
    func testALongSessionIsSearchedFast() throws {
        let row = line("assistant", String(repeating: "word ", count: 300)) + "\n"
        let url = try put("s/1.jsonl", line("user", "start") + "\n" + String(repeating: row, count: 20_000) + line("user", "the needle") + "\n")
        XCTAssertGreaterThan((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int), 30 << 20)
        let sessions = Transcript.sessions(root.appendingPathComponent("s"))
        let start = Date()
        XCTAssertEqual(Transcript.search(sessions, "needle").count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}
