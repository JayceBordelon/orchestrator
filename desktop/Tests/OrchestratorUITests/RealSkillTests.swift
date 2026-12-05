import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI
import OrchestratorTestSupport

/// Skills and slash commands end to end: the app's own model on a runtime whose
/// orchestrator is real Claude Code (Haiku) in the stream host, in a scratch project
/// with its own skills. The menu lists them, Return runs one as Claude Code runs it,
/// a built in command prints into the conversation, a skill added on disk shows up,
/// a skill sent while the orchestrator works waits in Claude's queue, a skill's
/// question comes as the orchestrator's question, and /clear starts a new session.
/// Run by `scripts/skills-live-proof`, which makes the runtime and the project under
/// /tmp: REAL_SKILLS_DIR names the runtime's folder, REAL_SKILLS_PROJECT the project.
@MainActor
final class RealSkillTests: XCTestCase {
    private var model: AppModel!
    private var directory = ""
    private var project = ""
    private var field: MessageText!

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["REAL_SKILLS_DIR"], let project = environment["REAL_SKILLS_PROJECT"] else {
            throw XCTSkip("set REAL_SKILLS_DIR and REAL_SKILLS_PROJECT")
        }
        self.directory = directory
        self.project = project
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        store.claudeHome = ClaudeHome(home: URL(fileURLWithPath: NSHomeDirectory()))
        model = AppModel(store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "real-skills-\(UUID().uuidString)")!,
            messages: MessageFile(directory: URL(fileURLWithPath: directory + "/app-state-\(UUID().uuidString.prefix(6))")))
        field = MessageText()
        field.model = model
        model.messageText = field
        await store.refresh()
        XCTAssertNotNil(store.master, "the runtime has its orchestrator")
        let free = await until(90) { self.model.store.masterState == .idle || self.model.store.masterState == .done }
        XCTAssertTrue(free, "it is free")
    }

    private func until(_ seconds: Double, _ holds: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await model.store.refresh()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if holds() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return holds()
    }

    private func type(_ text: String) {
        field.insertText(text, replacementRange: field.selectedRange())
    }

    private func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        field.keyDown(with: event)
    }

    private var messages: [Conversation.Message] { model.feed.conversation.messages }

    private func free() async -> Bool {
        await until(120) { self.model.store.masterState == .idle || self.model.store.masterState == .done }
    }

    private var hostCommands: [SlashCommand] {
        SlashCommands.read(URL(fileURLWithPath: directory).appendingPathComponent("master-commands.json")) ?? []
    }

    func testSkillsAndCommandsRunFromTheMessageBox() async throws {
        let story = Story()

        story.when("the host has started")
        story.expect(await until(60) { self.hostCommands.contains { $0.name == "greet" } }, "the host wrote the session's commands")
        let greet = hostCommands.first { $0.name == "greet" }
        story.expect(greet?.source, .project, "the scratch skill is the project's")
        story.expect(greet?.argumentHint, "<name>", "with its argument hint")
        story.expect(hostCommands.contains { $0.name == "compact" && $0.source == .builtin }, "and Claude Code's own")
        story.expect(hostCommands.contains { $0.name == "doctor" || $0.name == "heapdump" }, false, "without those that make no sense here")

        story.when("the person types /gre and presses Return")
        type("/")
        story.expect(model.slash.open, "the menu opens")
        story.expect(model.slash.items.contains { $0.name == "greet" }, "it lists the scratch skill")
        type("gre")
        story.expect(model.slash.chosen?.name, "greet", "greet is chosen")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(field.string, "/greet ", "the name waits for its argument")
        story.expect(model.slash.hint, "<name>", "with the hint after it")
        type("Ada")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(60) { self.messages.contains { $0.kind == .command && $0.text == "/greet Ada" } },
            "the conversation shows the skill run")
        story.expect(await until(90) { self.messages.contains { $0.kind == .reply && $0.text.contains("Hello, Ada") } },
            "and the skill's answer as the orchestrator's reply")
        story.expect(messages.contains { $0.text.contains("Base directory for this skill") }, false, "the skill's own text is not shown")
        _ = await free()

        story.when("the person runs /context from the menu")
        type("/cont")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(60) { self.messages.contains { $0.kind == .command && $0.text == "/context" && ($0.output ?? "").contains("Context Usage") } },
            "its output shows under it")
        _ = await free()

        story.when("a skill is added on disk while the session runs")
        let later = URL(fileURLWithPath: project).appendingPathComponent(".claude/skills/later/SKILL.md")
        try FileManager.default.createDirectory(at: later.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nname: later\ndescription: Added while the session ran.\n---\nReply with exactly the word LATER and nothing else.\n"
            .write(to: later, atomically: true, encoding: .utf8)
        story.expect(await until(60) { self.hostCommands.contains { $0.name == "later" } }, "the host writes the new list")
        field.put("", replacing: true)
        type("/lat")
        story.expect(model.slash.items.first?.name, "later", "the menu has it")
        field.put("", replacing: true)
        model.closeSlash()

        story.when("a skill is sent while the orchestrator works")
        type("Run the shell command `sleep 6; echo one` with Bash, then say done.")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(60) { self.model.store.masterState == .working }, "it works")
        type("/greet Queue")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(20) { self.model.queued.contains { Outgoing($0.encoded).text == "/greet Queue" } }, "the skill waits in the queue")
        story.expect(await until(120) { self.messages.contains { $0.kind == .reply && $0.text.contains("Hello, Queue") } },
            "and runs once the turn is done")
        story.expect(model.queued.isEmpty, "nothing waits any more")
        _ = await free()

        story.when("a skill asks a question")
        type("/pick")
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(90) { self.model.store.masterState == .blocked && self.model.store.masterQuestion != nil },
            "the orchestrator asks, as a question card does")
        let question = model.store.masterQuestion
        story.expect(question?.options.contains { $0.lowercased().contains("blue") } ?? false, "with the skill's options")
        // The keys the card sends, typed into the master's pane as the app's own keys
        // are (the test has no terminal view for the card's own path).
        if let question, let at = question.options.firstIndex(where: { $0.lowercased().contains("blue") }) {
            for key in question.keys(for: at + 1) { _ = await model.store.typeToMaster(key, what: "Answer") }
        }
        story.expect(await until(90) { self.messages.contains { $0.kind == .reply && $0.text.uppercased().contains("BLUE") } },
            "the answer goes back to the skill")
        _ = await free()

        story.when("the person clears the conversation")
        let before = model.store.masterTranscript
        type("/clear")
        model.closeSlash()
        press(MessageText.Key.returnKey, [], "\r")
        story.expect(await until(90) { self.model.store.masterTranscript != nil && self.model.store.masterTranscript != before },
            "the app follows the new session's transcript")
        story.expect(await until(30) { self.messages.contains { $0.kind == .command && $0.text == "/clear" } }, "which starts with /clear")
        story.expect(messages.contains { $0.text.contains("Hello, Ada") }, false, "and nothing of before")
    }
}
