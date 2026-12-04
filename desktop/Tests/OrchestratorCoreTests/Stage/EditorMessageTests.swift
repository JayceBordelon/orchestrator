import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// The words between the app and the editor page: every one of them goes out and comes
/// in as it should, and what is not on the list does nothing.
final class EditorMessageTests: XCTestCase {
    static let theme = EditorTheme(
        dark: true, colors: ["editor.background": "#0B2226"], rules: [["token": "comment", "foreground": "7FA39D"]],
        marks: ["wash": "#5FE0C82E"], motion: ["quick": 120], ease: [0.2, 0.7, 0.2, 1], reduced: false,
        fontFamily: "ui-monospace", fontSize: 13, lineHeight: 20)

    static let commands: [EditorCommand] = [
        .theme(theme), .open(id: "/p/a.ts", path: "/p/a.ts", text: "a\nb\n", show: true, line: 3, focus: true),
        .show(id: "/p/a.ts", line: 7, focus: false), .close(id: "/p/a.ts"),
        .apply(id: "/p/a.ts", edits: [LineEdit(start: 1, remove: 2, lines: ["x", "y"])], base: 9, agent: "scout", follow: true, animate: true, force: false),
        .replace(id: "/p/a.ts", text: "new", force: true), .saved(id: "/p/a.ts", version: 4), .seen(id: "/p/a.ts"), .follow(true),
        .reveal(id: "/p/a.ts", line: 12, select: true), .compare(id: "/p/a.ts", original: "old"), .endCompare, .clearFlag, .flag(id: "/p/a.ts", line: 3, name: "scout", follow: true), .focus, .blur,
        .find, .save(id: nil), .idle, .undo, .redo, .state(id: "/p/a.ts"), .text(id: "/p/a.ts"), .colors, .startMeasure(scroll: 4), .endMeasure, .type("k"),
        .select(startLine: 1, startColumn: 2, endLine: 3, endColumn: 4), .scroll(top: 120),
    ]

    func testEveryCommandIsOneJSONObjectWithTheVersionAndItsName() throws {
        let story = Story()
        story.given("one command of every kind the app can send, \(Self.commands.count) in all")
        story.expect(Set(Self.commands.map(\.name)), Set(EditorCommand.names), "the list of names has exactly the kinds there are")
        for command in Self.commands {
            story.when("\(command.name) is put into JSON")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(command.json.utf8)) as? [String: Any], "\(command.name) is no JSON object: \(command.json)")
            story.expect(object["v"] as? Int, EditorProtocol.version, "\(command.name) carries version \(EditorProtocol.version)")
            story.expect(object["type"] as? String, command.name, "\(command.name) carries its own name as type")
        }
    }

    func testAnApplyCarriesItsHunksItsBaseAndWhoWroteThem() throws {
        let story = Story()
        story.given("an agent's change of two hunks to a file of 9 lines")
        let command = EditorCommand.apply(
            id: "/p/a.ts", edits: [LineEdit(start: 0, remove: 0, lines: ["first"]), LineEdit(start: 4, remove: 2, lines: [])], base: 9, agent: "scout", follow: true)
        let object = command.object
        story.then("the page gets each hunk as start, remove and lines, in order")
        let edits = try XCTUnwrap(object["edits"] as? [[String: Any]])
        story.expect(edits.map { $0["start"] as? Int }, [0, 4], "the starts of both hunks, in the lines of the text before")
        story.expect(edits.map { $0["remove"] as? Int }, [0, 2], "how many lines go in each hunk")
        story.expect(edits.map { $0["lines"] as? [String] }, [["first"], []], "the lines that come in each hunk")
        story.expect(object["base"] as? Int, 9, "the count of lines the hunks were made against")
        story.expect(object["agent"] as? String, "scout", "the name of the agent that wrote")
        story.expect(object["follow"] as? Bool, true, "that the editor should follow")
        story.expect(object["force"] as? Bool, false, "that his unsaved text is not to be written over")
    }

    func testEveryEventOfThePageIsRead() {
        let story = Story()
        let cases: [(String, EditorEvent)] = [
            (#"{"v":1,"type":"ready","monaco":"0.52.2"}"#, .ready(monaco: "0.52.2")),
            (#"{"v":1,"type":"failed","text":"The editor could not be loaded."}"#, .failed("The editor could not be loaded.")),
            (#"{"v":1,"type":"log","text":"hello"}"#, .log("hello")),
            (#"{"v":1,"type":"dirty","id":"/p/a.ts","dirty":true}"#, .dirty(id: "/p/a.ts", dirty: true)),
            (#"{"v":1,"type":"save","id":"/p/a.ts","text":"x\n","version":7,"why":"idle"}"#, .save(id: "/p/a.ts", text: "x\n", version: 7, why: "idle")),
            (#"{"v":1,"type":"key","key":"quickOpen"}"#, .key(.quickOpen, reference: nil)),
            (#"{"v":1,"type":"key","key":"reference","id":"/p/a.ts","from":3,"to":5,"text":"abc"}"#,
                .key(.reference, reference: EditorReference(id: "/p/a.ts", from: 3, to: 5, text: "abc"))),
            (#"{"v":1,"type":"followPaused","why":"scroll"}"#, .followPaused(why: "scroll")),
            (#"{"v":1,"type":"focus","on":false}"#, .focus(false)),
            (#"{"v":1,"type":"cursor","id":"/p/a.ts","line":4,"column":9,"selected":true}"#, .cursor(id: "/p/a.ts", line: 4, column: 9, selected: true)),
        ]
        story.given("one message of every kind the page can send, \(cases.count) in all")
        var kinds: Set<String> = []
        for (raw, expected) in cases {
            story.when("the app reads \(raw)")
            switch EditorEvent.decode(raw) {
            case let .success(event): story.expect(event, expected, "it is read as \(expected)")
            case let .failure(refusal): story.expect(false, "it is read as \(expected)", actual: "refused: \(refusal.reason)")
            }
            if let type = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])?["type"] as? String { kinds.insert(type) }
        }
        story.expect(kinds, Set(EditorEvent.names), "every kind on the list was read at least once")
    }

    func testFieldsThatAreNotKnownArePassedOver() {
        let story = Story()
        story.given("a dirty message of a newer page, with two fields this app does not know")
        let raw = #"{"v":1,"type":"dirty","id":"/p/a.ts","dirty":false,"since":12.5,"extra":{"a":[1,2]}}"#
        story.when("the app reads it")
        switch EditorEvent.decode(raw) {
        case let .success(event): story.expect(event, .dirty(id: "/p/a.ts", dirty: false), "what it knows is read, the rest is passed over")
        case let .failure(refusal): story.expect(false, "the message is read", actual: "refused: \(refusal.reason)")
        }
    }

    func testAMessageOfAnotherVersionIsRefusedWithAReason() {
        let story = Story()
        for (raw, expected) in [
            (#"{"v":2,"type":"ready"}"#, EditorEvent.Refusal.version(2)), (#"{"type":"ready"}"#, .version(nil)), (#"{"v":"1","type":"ready"}"#, .version(nil)),
        ] {
            story.when("the app reads \(raw)")
            guard case let .failure(refusal) = EditorEvent.decode(raw) else {
                story.expect(false, "a message that is not of version \(EditorProtocol.version) is refused", actual: "it was taken")
                continue
            }
            story.expect(refusal, expected, "it is refused for its version")
            story.expect(refusal.reason.contains("the app speaks \(EditorProtocol.version)"), "the reason for the log names both versions", actual: refusal.reason)
        }
    }

    func testAMessageThatIsNotOnTheListDoesNothing() {
        let story = Story()
        for (raw, expected) in [
            (#"{"v":1,"type":"runScript","source":"alert(1)"}"#, EditorEvent.Refusal.unknown("runScript")),
            (#"{"v":1,"type":"openURL","url":"https://example.invalid"}"#, .unknown("openURL")),
            (#"{"v":1}"#, .unknown("")), ("not json at all", .notJSON), ("[1,2,3]", .notJSON), ("", .notJSON),
            (#"{"v":1,"type":"dirty","id":"/p/a.ts"}"#, .malformed("dirty")), (#"{"v":1,"type":"key","key":"deleteEverything"}"#, .malformed("key")),
            (#"{"v":1,"type":"save","id":"/p/a.ts","version":3}"#, .malformed("save")),
        ] {
            story.when("the page sends \(raw.isEmpty ? "nothing" : raw)")
            guard case let .failure(refusal) = EditorEvent.decode(raw) else {
                story.expect(false, "it is refused", actual: "it was taken as an event")
                continue
            }
            story.expect(refusal, expected, "it is refused and gives no event, so the app does nothing")
            story.expect(!refusal.reason.isEmpty, "the refusal has a reason for the log", actual: "an empty reason")
        }
    }
}
