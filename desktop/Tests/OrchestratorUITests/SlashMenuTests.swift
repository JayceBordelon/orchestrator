import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI
import OrchestratorTestSupport

/// The `/` menu of the message box and a command run in the conversation: keys,
/// mouse, what is sent, the queue, and the pictures.
@MainActor
final class SlashMenuTests: XCTestCase {
    private var queue = QueueTests()

    override func tearDown() {
        queue.tearDown()
        super.tearDown()
    }

    static let commands: [SlashCommand] = [
        SlashCommand(name: "greet", description: "Greets a person by name in one short line.", argumentHint: "<name>", kind: .skill, source: .project),
        SlashCommand(name: "release-notes", description: "Writes the release notes of the branch.", argumentHint: "[version]", kind: .skill, source: .user),
        SlashCommand(name: "code-review", description: "Review the current diff for correctness bugs.", argumentHint: "[low|medium|high]", aliases: ["review"], kind: .skill, source: .builtin),
        SlashCommand(name: "compact", description: "Free up context by summarizing the conversation so far", argumentHint: "<optional custom summarization instructions>", kind: .command, source: .builtin),
        SlashCommand(name: "context", description: "Show current context usage", kind: .command, source: .builtin),
        SlashCommand(name: "model", description: "Set the AI model for Claude Code", argumentHint: "<model>", kind: .command, source: .builtin),
        SlashCommand(name: "vercel:deploy", description: "Deploy the current project to Vercel.", kind: .skill, source: .plugin("vercel")),
    ]

    static let hostFile = """
        {"version":1,"commands":[{"name":"greet","description":"Greets.","argument_hint":"<name>","aliases":[],"kind":"skill","source":"project","plugin":null}]}
        """

    static func line(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    func make(_ state: AgentState = .idle, hosted: Bool = true) -> (AppModel, QueueTests.Runtime, MessageText) {
        let (model, runtime) = queue.make(state, hosted: hosted)
        model.catalog.show(Self.commands)
        let field = queue.field(model)
        return (model, runtime, field)
    }

    func type(_ field: MessageText, _ text: String) { queue.type(field, text) }
    func key(_ field: MessageText, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) { queue.key(field, code, flags) }
    typealias Key = MessageText.Key

    func testASlashAtTheStartOpensTheMenuAndLettersFilterIt() {
        let story = Story()
        let (model, _, field) = make()
        story.when("the person types a slash")
        type(field, "/")
        story.expect(model.slash.open, true, "the menu opens")
        story.expect(model.slash.items.first?.name, "greet", "the project's skills first")
        story.expect(model.slash.items.count, Self.commands.count, "every command")
        story.when("then 'co'")
        type(field, "co")
        story.expect(model.slash.items.map(\.name).prefix(3), ["compact", "context", "code-review"], "names that start with it first")
        story.when("letters that fit nothing")
        type(field, "zzz")
        story.expect(model.slash.open, false, "no menu with nothing in it")
        story.when("a slash after other words")
        field.put("hello /co", replacing: true)
        story.expect(model.slash.open, false, "only at the very start")
    }

    func testArrowsMoveAndWrapAndTabPutsTheNameWithItsHint() {
        let story = Story()
        let (model, runtime, field) = make()
        type(field, "/")
        story.expect(model.slash.chosen?.name, "greet", "the first is chosen")
        key(field, Key.down)
        story.expect(model.slash.chosen?.name, "release-notes", "Down goes to the next")
        key(field, Key.up)
        key(field, Key.up)
        story.expect(model.slash.chosen?.name, "vercel:deploy", "Up from the first wraps to the last")
        key(field, Key.n, .control)
        story.expect(model.slash.chosen?.name, "greet", "Ctrl N as Down, and it wraps")
        story.when("Tab")
        key(field, Key.tab)
        story.expect(field.string, "/greet ", "the name and a space")
        story.expect(model.slash.open, false, "the menu closes for the arguments")
        story.expect(model.slash.hint, "<name>", "the argument hint after the name")
        type(field, "Ada")
        story.expect(model.slash.hint, nil, "gone once an argument is written")
        story.expect(runtime.said, [], "nothing was sent")
    }

    func testEnterRunsACommandWithoutArgumentsAndWaitsForThoseOfOneWithArguments() {
        let story = Story()
        let (model, runtime, field) = make()
        type(field, "/gre")
        key(field, Key.returnKey)
        story.expect(field.string, "/greet ", "a skill with arguments waits for them")
        story.expect(runtime.said, [], "nothing went yet")
        type(field, "Ada")
        key(field, Key.returnKey)
        queue.wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["prompt /greet Ada"], "the line goes as Claude Code runs it")
        story.when("Enter on a command that takes none")
        type(field, "/cont")
        key(field, Key.returnKey)
        queue.wait { runtime.said.count == 2 }
        story.expect(runtime.said.last, "prompt /context", "it runs at once")
        story.expect(field.string, "", "the box is empty")
        story.expect(model.recentCommands.names, ["context", "greet"], "both are the most recent now")
        story.when("the menu opens again")
        type(field, "/")
        story.expect(model.slash.items.prefix(2).map(\.name), ["context", "greet"], "recently used first")
    }

    func testEscapeClosesTheMenuAndKeepsTheText() {
        let story = Story()
        let (model, _, field) = make(.working)
        type(field, "/mo")
        key(field, Key.escape)
        story.expect(model.slash.open, false, "closed")
        story.expect(field.string, "/mo", "the text stays")
        story.expect(model.escapedAt, nil, "the Escape was the menu's, it stopped nothing")
        type(field, "d")
        story.expect(model.slash.open, true, "another letter opens it again")
    }

    func testAClickRunsTheCommand() {
        let story = Story()
        let (model, runtime, field) = make()
        type(field, "/")
        let deploy = Self.commands.last!
        model.selectSlash(deploy)
        story.expect(model.slash.chosen, deploy, "the mouse chooses")
        model.acceptSlash(deploy, run: true)
        queue.wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["prompt /vercel:deploy"], "a click runs it")
    }

    /// While the orchestrator works in the stream host, a skill goes at once and waits
    /// in Claude's queue like any message, so Send now and Remove work on it.
    func testASkillWhileItWorksGoesToClaudesQueue() {
        let story = Story()
        let (model, runtime, field) = make(.working)
        type(field, "/greet Ada")
        key(field, Key.returnKey)
        queue.wait { runtime.said.count == 1 }
        story.expect(runtime.said, ["prompt /greet Ada"], "sent at once")
        model.feed.live.show([], waiting: [.init(id: "u1", text: "/greet Ada")], hosted: true)
        story.expect(model.queued.map(\.place), [.claude("u1")], "it shows as queued")
        story.when("Send now")
        key(field, Key.returnKey, .control)
        queue.wait { runtime.said.count == 2 }
        story.expect(runtime.said.last, QueueTests.sendNow, "Claude Code's send-now key")
    }

    /// Without the host the menu still has the skill folders and Claude Code's commands.
    func testWithoutTheHostTheFoldersAreRead() throws {
        let story = Story()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("slash-ui-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let skill = root.appendingPathComponent(".claude/skills/tidy/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\ndescription: Tidies up.\n---\n".write(to: skill, atomically: true, encoding: .utf8)
        let catalog = SlashCatalog()
        var changed = false
        catalog.onChange = { changed = true }
        catalog.refresh(hostFile: root.appendingPathComponent("none.json"), hosted: false, home: ClaudeHome(home: root), cwd: nil)
        queue.wait { changed }
        story.expect(catalog.commands.first?.name, "tidy", "the person's skill")
        story.expect(catalog.commands.contains { $0.name == "compact" }, true, "and Claude Code's commands")
        story.when("the host writes its list")
        let file = root.appendingPathComponent("master-commands.json")
        try Self.hostFile.write(to: file, atomically: true, encoding: .utf8)
        catalog.refresh(hostFile: file, hosted: true, home: ClaudeHome(home: root), cwd: nil)
        story.expect(catalog.commands.first?.name, "greet", "the host's list wins")
    }

    // MARK: Pictures

    func testTheMenuAndACommandRunAreDrawn() throws {
        let story = Story()
        Probes.on = true
        defer { Probes.on = false }
        let model = PictureTests().model(rows: CrewShotsTests.rows())
        model.catalog.show(Self.commands)
        var conversation = Conversation()
        conversation.take(Self.line(#"{"type":"user","uuid":"y1","message":{"role":"user","content":"How full is the context?"}}"#))
        conversation.take(Self.line(#"{"type":"user","uuid":"c1","message":{"role":"user","content":"<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>sonnet</command-args>"}}"#))
        conversation.take(Self.line(#"{"type":"system","subtype":"local_command","uuid":"c2","content":"<local-command-stdout>Set model to `Sonnet 5.5` for this session only</local-command-stdout>"}"#))
        conversation.take(Self.line(#"{"type":"user","uuid":"s1","message":{"role":"user","content":"<command-message>release-notes</command-message>\n<command-name>/release-notes</command-name>\n<command-args>2.4</command-args>"}}"#))
        conversation.take(Self.line(#"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Release 2.4 adds skills to the message box: type a slash to see every skill and command, with what each one does."}]}}"#))
        model.feed.show(conversation)
        let folder = Story.runFolder?.appendingPathComponent("skills-shots")
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        func shot(_ name: String) throws {
            for (suffix, dark) in [("light", false), ("dark", true)] {
                let image = PictureTests.render(model, size: NSSize(width: 1280, height: 820), dark: dark)
                XCTAssertTrue(PictureTests.isDrawn(image))
                if let folder { try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(suffix).png")) }
            }
        }
        model.draft = "/"
        try shot("menu")
        story.expect(Set(Probes.last.map(\.name)).contains("slash-menu"), true, "the menu is drawn")
        model.draft = "/re"
        try shot("menu-filtered")
        model.draft = ""
        try shot("command-run")
        story.expect(Set(Probes.last.map(\.name)).contains("slash-menu"), false, "no menu without a slash")
    }
}
