import XCTest

@testable import OrchestratorCore

/// The skills and commands of the `/` menu: the stream host's file, the skill folders,
/// the order of the menu, and how a command run reads in the conversation.
final class SlashCommandsTests: XCTestCase {
    /// As `src/stream_master/commands.rs` writes it.
    static let hostFile = """
        {"version":1,"commands":[
        {"name":"greet","description":"Greets a person by name.","argument_hint":"<name>","aliases":[],"kind":"skill","source":"project","plugin":null},
        {"name":"mine","description":"A skill of the person","argument_hint":"","aliases":[],"kind":"skill","source":"user","plugin":null},
        {"name":"vercel:deploy","description":"Deploy the current project.","argument_hint":"","aliases":[],"kind":"skill","source":"plugin","plugin":"vercel"},
        {"name":"compact","description":"Free up context","argument_hint":"<optional custom summarization instructions>","aliases":[],"kind":"command","source":"builtin","plugin":null},
        {"name":"context","description":"Show current context usage","argument_hint":"","aliases":[],"kind":"command","source":"builtin","plugin":null},
        {"name":"code-review","description":"Review the current diff","argument_hint":"[low|high]","aliases":["review"],"kind":"skill","source":"builtin","plugin":null},
        {"name":"mcp__docs__explain","description":"Explain","argument_hint":"","aliases":[],"kind":"command","source":"mcp","plugin":null},
        {"name":"bad name","description":"never","argument_hint":"","aliases":[],"kind":"skill","source":"user","plugin":null},
        {"name":"greet","description":"twice","argument_hint":"","aliases":[],"kind":"skill","source":"user","plugin":null}
        ]}
        """

    static var commands: [SlashCommand] { SlashCommands.parse(Data(hostFile.utf8))! }

    func testTheHostsFileGivesEachCommandItsSourceHintAndKind() {
        let all = Self.commands
        XCTAssertEqual(all.map(\.name), ["greet", "mine", "vercel:deploy", "compact", "context", "code-review", "mcp__docs__explain"],
            "a name with a space and a second greet are left out")
        XCTAssertEqual(all[0], SlashCommand(name: "greet", description: "Greets a person by name.", argumentHint: "<name>", kind: .skill, source: .project))
        XCTAssertEqual(all[2].source, .plugin("vercel"))
        XCTAssertEqual(all[2].source.label, "vercel")
        XCTAssertEqual(all[3].kind, .command)
        XCTAssertEqual(all[3].source.label, "Claude Code")
        XCTAssertEqual(all[5].aliases, ["review"])
        XCTAssertNil(SlashCommands.parse(Data("{\"version\":2,\"commands\":[]}".utf8)), "another version is not read")
        XCTAssertEqual(SlashCommands.file(forLive: "master-live.jsonl"), "master-commands.json")
        XCTAssertEqual(SlashCommands.file(forLive: "master-live-w2.jsonl"), "master-commands-w2.json")
    }

    func testTheMenuOpensOnlyWhileANameIsWrittenAtTheStart() {
        XCTAssertEqual(SlashCommands.query("/"), "")
        XCTAssertEqual(SlashCommands.query("/gre"), "gre")
        XCTAssertEqual(SlashCommands.query("/vercel:de"), "vercel:de")
        XCTAssertNil(SlashCommands.query("/greet "), "a space: the arguments are written")
        XCTAssertNil(SlashCommands.query("hello /greet"))
        XCTAssertNil(SlashCommands.query(" /greet"))
        XCTAssertNil(SlashCommands.query("/usr/bin"), "a path is no command")
        XCTAssertNil(SlashCommands.query(""))
    }

    func testAnInvocationIsTheNameAndTheRest() {
        XCTAssertEqual(SlashCommands.invocation("/greet Ada Lovelace")?.name, "greet")
        XCTAssertEqual(SlashCommands.invocation("/greet Ada Lovelace")?.args, "Ada Lovelace")
        XCTAssertEqual(SlashCommands.invocation("  /context \n")?.args, "")
        XCTAssertEqual(SlashCommands.invocation("/compact keep\nthe plan")?.args, "keep\nthe plan")
        XCTAssertNil(SlashCommands.invocation("greet Ada"))
        XCTAssertNil(SlashCommands.invocation("/ space"))
        XCTAssertEqual(SlashCommands.find("review", in: Self.commands)?.name, "code-review", "an alias finds its command")
    }

    func testTheArgumentHintShowsAfterTheNameUntilAnArgumentIsWritten() {
        let all = Self.commands
        XCTAssertEqual(SlashCommands.pendingHint("/greet ", all), "<name>")
        XCTAssertNil(SlashCommands.pendingHint("/greet", all), "not before the space")
        XCTAssertNil(SlashCommands.pendingHint("/greet A", all))
        XCTAssertNil(SlashCommands.pendingHint("/context ", all), "none to show")
        XCTAssertNil(SlashCommands.pendingHint("/nothing ", all))
    }

    func testTheOrderStartsWithWhatWasUsedThenWhatFits() {
        let all = Self.commands
        XCTAssertEqual(SlashCommands.rank("", all).map(\.name),
            ["greet", "mine", "code-review", "compact", "context", "vercel:deploy", "mcp__docs__explain"],
            "project, personal, Claude Code's, plugins, MCP")
        XCTAssertEqual(SlashCommands.rank("", all, recent: ["context", "vercel:deploy"]).prefix(3).map(\.name),
            ["context", "vercel:deploy", "greet"], "what was used last first")
        XCTAssertEqual(SlashCommands.rank("co", all).map(\.name).prefix(3), ["compact", "context", "code-review"], "names that start with it first")
        XCTAssertEqual(SlashCommands.rank("co", all, recent: ["code-review"]).first?.name, "code-review", "recent use breaks the tie")
        XCTAssertEqual(SlashCommands.rank("dep", all).first?.name, "vercel:deploy", "a plugin's skill by its own name")
        XCTAssertEqual(SlashCommands.rank("rev", all).first?.name, "code-review", "by an alias")
        XCTAssertEqual(SlashCommands.rank("cxt", all).first?.name, "context", "letters in order")
        XCTAssertEqual(SlashCommands.rank("usage", all).map(\.name), ["context"], "a description that holds the word")
        XCTAssertEqual(SlashCommands.rank("zzz", all), [])
    }

    func testRecentKeepsTheNewestFirstAndAFew() {
        var recent = RecentCommands()
        for name in ["a", "b", "a", "bad name"] { recent.used(name) }
        XCTAssertEqual(recent.names, ["a", "b"])
        for index in 0..<20 { recent.used("c\(index)") }
        XCTAssertEqual(recent.names.count, RecentCommands.most)
        XCTAssertEqual(recent.names.first, "c19")
    }

    // MARK: The folders, for a master without the host

    func testTheFoldersGiveThePersonsTheProjectsAndThePluginsSkills() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("slash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = ClaudeHome(home: root.appendingPathComponent("home"))
        func write(_ url: URL, _ text: String) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let project = root.appendingPathComponent("home/code/app")
        try write(project.appendingPathComponent(".claude/skills/greet/SKILL.md"),
            "---\nname: greet\ndescription: Greets a person.\nargument-hint: <name>\n---\nSay hello.\n")
        try write(project.appendingPathComponent(".claude/skills/hidden/SKILL.md"), "---\nname: hidden\nuser-invocable: false\n---\n")
        try write(project.appendingPathComponent(".claude/commands/shout.md"), "---\ndescription: Says it loud\n---\nShout $ARGUMENTS\n")
        try write(project.appendingPathComponent(".claude/commands/git/sync.md"), "Pull and push the branch.\n")
        try write(home.folder.appendingPathComponent("skills/mine/SKILL.md"), "---\ndescription: \"Mine, quoted\"\n---\n")
        try write(home.folder.appendingPathComponent("skills/greet/SKILL.md"), "---\ndescription: the person's greet\n---\n")
        let plugin = root.appendingPathComponent("plugins/tools")
        try write(plugin.appendingPathComponent("skills/lint/SKILL.md"), "---\nname: lint\ndescription: Lints.\n---\n")
        try write(home.folder.appendingPathComponent("plugins/installed_plugins.json"),
            "{\"version\":2,\"plugins\":{\"tools@market\":[{\"installPath\":\"\(plugin.path)\"}],\"off@market\":[{\"installPath\":\"/nowhere\"}]}}")
        try write(home.settings, "{\"enabledPlugins\":{\"off@market\":false}}")

        let found = SkillFolders.scan(home: home, cwd: project.path)
        XCTAssertEqual(found.map(\.name), ["greet", "git:sync", "shout", "mine", "tools:lint"])
        XCTAssertEqual(found[0].source, .project, "the project's greet wins over the person's")
        XCTAssertEqual(found[0].argumentHint, "<name>")
        XCTAssertEqual(found[2].kind, .command)
        XCTAssertEqual(found[1].description, "Pull and push the branch.", "a command without a description says its first line")
        XCTAssertEqual(found[3].description, "Mine, quoted")
        XCTAssertEqual(found[4].source, .plugin("tools"))
    }

    // MARK: In the conversation

    /// Lines as Claude Code 2.1.329 wrote them in the probes (claude-code-skills.md).
    static func line(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    func testASkillRunIsOneQuietItemAndItsAnswerAReply() {
        var conversation = Conversation()
        conversation.take(Self.line(#"{"type":"user","uuid":"u1","timestamp":"2026-12-05T15:29:10.575Z","message":{"role":"user","content":"<command-message>greet</command-message>\n<command-name>/greet</command-name>\n<command-args>Ada</command-args>"}}"#))
        XCTAssertNotNil(conversation.work, "the skill starts work")
        conversation.take(Self.line(#"{"type":"user","uuid":"u2","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /p/.claude/skills/greet\n\nSay hello to Ada."}]}}"#))
        conversation.take(Self.line(#"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Hello, Ada."}]}}"#))
        XCTAssertEqual(conversation.messages.map(\.kind), [.command, .reply], "the skill's text is never shown")
        XCTAssertEqual(conversation.messages[0].text, "/greet Ada")
        XCTAssertEqual(conversation.messages[0].command?.name, "greet")
        XCTAssertEqual(conversation.messages[0].command?.args, "Ada")
        XCTAssertNil(conversation.messages[0].output)
    }

    func testABuiltInCommandShowsWhatItPrinted() {
        var conversation = Conversation()
        conversation.take(Self.line(#"{"type":"user","uuid":"c0","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>The command below was run directly in Claude Code.</local-command-caveat>"}}"#))
        conversation.take(Self.line(#"{"type":"user","uuid":"c1","message":{"role":"user","content":"<command-name>/model</command-name>\n            <command-message>model</command-message>\n            <command-args>sonnet</command-args>"}}"#))
        conversation.take(Self.line(#"{"type":"system","subtype":"local_command","uuid":"c2","content":"<local-command-stdout>Set model to `Sonnet 5.5` for this session only</local-command-stdout>"}"#))
        XCTAssertEqual(conversation.messages.count, 1)
        XCTAssertEqual(conversation.messages[0].text, "/model sonnet")
        XCTAssertEqual(conversation.messages[0].output, "Set model to `Sonnet 5.5` for this session only")
        XCTAssertNil(conversation.work, "a command of Claude Code's own is done when it printed")
        // /compact prints in a user line.
        conversation.take(Self.line(#"{"type":"user","uuid":"c3","message":{"role":"user","content":"<command-name>/compact</command-name>\n<command-message>compact</command-message>\n<command-args></command-args>"}}"#))
        conversation.take(Self.line(#"{"type":"user","uuid":"c4","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"}}"#))
        XCTAssertEqual(conversation.messages.map(\.text), ["/model sonnet", "/compact"])
        XCTAssertEqual(conversation.messages[1].output, "Compacted")
        // A stray output with no command before it is not a message.
        conversation.take(Self.line(#"{"type":"system","subtype":"local_command","uuid":"c5","content":"<local-command-stdout>more</local-command-stdout>"}"#))
        XCTAssertEqual(conversation.messages.count, 2)
        XCTAssertEqual(conversation.messages[1].output, "Compacted", "the first output stays")
    }

    func testAnUnknownCommandIsWhatThePersonSaid() {
        var conversation = Conversation()
        conversation.take(Self.line(#"{"type":"user","uuid":"x","message":{"role":"user","content":"/nosuchthing hi"}}"#))
        XCTAssertEqual(conversation.messages.map(\.kind), [.you])
        XCTAssertEqual(conversation.messages[0].text, "/nosuchthing hi")
    }

    func testASkillTheModelCallsIsAStepOfItsWork() {
        XCTAssertEqual(Conversation.step("Skill", ["skill": "greet", "args": "Ada"]), "Used the greet skill")
        XCTAssertEqual(Conversation.step("Skill", [:]), "Used a skill")
    }
}
