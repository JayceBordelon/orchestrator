import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// He and an agent change the same file. Every state and every way from one to the
/// next, as a table, and a proof over random histories that no path loses text.
final class FileConflictTests: XCTestCase {
    typealias Event = FileConflict.Event
    typealias Effect = FileConflict.Effect

    /// A state in short: what is set, in a fixed order.
    private func name(_ state: FileConflict) -> String {
        var parts = [state.dirty ? "dirty" : "clean"]
        if let incoming = state.incoming { parts.append("holds \(incoming.text.debugDescription) of \(incoming.agent ?? "the disk")") }
        if state.gone { parts.append("gone") }
        if state.comparing { parts.append("comparing") }
        return parts.joined(separator: ", ")
    }

    private func reach(_ events: [Event]) -> FileConflict {
        var state = FileConflict()
        for event in events { _ = state.take(event) }
        return state
    }

    func testEveryStateAndEveryWayFromOneToTheNext() {
        let story = Story()
        let theirs = Event.diskChanged(text: "theirs", agent: "scout")
        let newer = Event.diskChanged(text: "newer", agent: "fixer")
        // Where it starts (by the events that lead there), what happens, what must be done, where it ends.
        let table: [(String, [Event], Event, [Effect], String)] = [
            ("clean, he types", [], .typed, [], "dirty"),
            ("clean, an agent writes: it goes in live", [], theirs, [.apply(text: "theirs", agent: "scout")], "clean"),
            ("clean, something else writes: it goes in live without a name", [], .diskChanged(text: "x", agent: nil), [.apply(text: "x", agent: nil)], "clean"),
            ("clean, a save is asked by the key: there is nothing to write", [], .saveAsked(byKey: true), [], "clean"),
            ("clean, a save is asked after a pause: nothing to write", [], .saveAsked(byKey: false), [], "clean"),
            ("clean, the file is deleted", [], .diskDeleted, [], "clean, gone"),
            ("clean, take theirs with nothing held: nothing", [], .takeTheirs, [], "clean"),
            ("clean, keep mine with nothing held: nothing", [], .keepMine, [], "clean"),
            ("clean, show the difference with nothing held: nothing", [], .showDiff, [], "clean"),
            ("dirty, he saves with the key", [.typed], .saveAsked(byKey: true), [.write], "dirty"),
            ("dirty, he pauses: his text is written", [.typed], .saveAsked(byKey: false), [.write], "dirty"),
            ("dirty, the write is done", [.typed, .saveAsked(byKey: true)], .saved, [], "clean"),
            ("dirty, he undoes back to the saved text", [.typed], .untyped, [], "clean"),
            ("dirty, an agent writes: it is held back and the bar is up", [.typed], theirs, [], "dirty, holds \"theirs\" of scout"),
            ("dirty, the file is deleted: his text stays", [.typed], .diskDeleted, [], "dirty, gone"),
            ("held, he types on", [.typed, theirs], .typed, [], "dirty, holds \"theirs\" of scout"),
            ("held, he pauses: nothing is written over the agent's change", [.typed, theirs], .saveAsked(byKey: false), [], "dirty, holds \"theirs\" of scout"),
            ("held, he saves with the key: the bar is pointed at, nothing is written", [.typed, theirs], .saveAsked(byKey: true), [.nudge], "dirty, holds \"theirs\" of scout"),
            ("held, a second agent writes: the newer change takes its place", [.typed, theirs], newer, [], "dirty, holds \"newer\" of fixer"),
            ("held, take theirs: the editor gets their text", [.typed, theirs], .takeTheirs, [.replaceEditor("theirs")], "clean"),
            ("held, keep mine: his text is written to disk", [.typed, theirs], .keepMine, [.write], "dirty"),
            ("held, show the difference", [.typed, theirs], .showDiff, [.compare(theirs: "theirs")], "dirty, holds \"theirs\" of scout, comparing"),
            ("held, he undoes all his typing: what waited goes in", [.typed, theirs], .untyped, [.apply(text: "theirs", agent: "scout")], "clean"),
            ("held, the file is deleted: the change that waited is of a file that is gone", [.typed, theirs], .diskDeleted, [], "dirty, gone"),
            ("comparing, show it again: nothing", [.typed, theirs, .showDiff], .showDiff, [], "dirty, holds \"theirs\" of scout, comparing"),
            ("comparing, hide the difference", [.typed, theirs, .showDiff], .hideDiff, [.endCompare], "dirty, holds \"theirs\" of scout"),
            ("comparing, a second agent writes: the difference shows the newer one", [.typed, theirs, .showDiff], newer, [.compare(theirs: "newer")], "dirty, holds \"newer\" of fixer, comparing"),
            ("comparing, take theirs", [.typed, theirs, .showDiff], .takeTheirs, [.endCompare, .replaceEditor("theirs")], "clean"),
            ("comparing, keep mine", [.typed, theirs, .showDiff], .keepMine, [.endCompare, .write], "dirty"),
            ("comparing, he saves with the key: he must choose first", [.typed, theirs, .showDiff], .saveAsked(byKey: true), [.nudge], "dirty, holds \"theirs\" of scout, comparing"),
            ("comparing, the file is deleted", [.typed, theirs, .showDiff], .diskDeleted, [.endCompare], "dirty, gone"),
            ("kept mine, the write is done", [.typed, theirs, .keepMine], .saved, [], "clean"),
            ("gone and dirty, he pauses: nothing is written by itself", [.typed, .diskDeleted], .saveAsked(byKey: false), [], "dirty, gone"),
            ("gone and dirty, he saves with the key: he must choose first", [.typed, .diskDeleted], .saveAsked(byKey: true), [.nudge], "dirty, gone"),
            ("gone and dirty, keep mine: the file is written again", [.typed, .diskDeleted], .keepMine, [.write], "dirty"),
            ("gone and dirty, the file comes back with a text: it is held", [.typed, .diskDeleted], theirs, [], "dirty, holds \"theirs\" of scout"),
            ("gone and clean, keep mine: the file is written again", [.diskDeleted], .keepMine, [.write], "clean"),
            ("gone and clean, the file comes back: it goes in live", [.diskDeleted], theirs, [.apply(text: "theirs", agent: "scout")], "clean"),
            ("gone and clean, he types", [.diskDeleted], .typed, [], "dirty, gone"),
            ("hide the difference where none is shown: nothing", [.typed, theirs], .hideDiff, [], "dirty, holds \"theirs\" of scout"),
        ]
        story.given("\(table.count) rows: a state, an event, what must be done, the state after")
        for (scenario, before, event, effects, after) in table {
            var state = reach(before)
            let done = state.take(event)
            story.expect(done, effects, "\(scenario): what must be done")
            story.expect(name(state), after, "\(scenario): the state after")
        }
        // Every kind of event was tried from every kind of state that can be reached.
        let kinds = ["clean", "dirty", "held", "comparing", "gone"]
        story.expect(Set(table.map { row in kinds.first { row.0.hasPrefix($0) } ?? "other" }).isSuperset(of: Set(kinds)), "every state is in the table", actual: "one is missing")
    }

    func testTheBarAsksOnlyWhileSomethingWaitsAndSaysWhoChangedTheFile() {
        let story = Story()
        story.expect(reach([]).asks, false, "a clean file asks nothing")
        story.expect(reach([.typed]).asks, false, "a file he types in asks nothing")
        let held = reach([.typed, .diskChanged(text: "t", agent: "scout")])
        story.expect(held.asks, true, "a held change asks him to choose")
        story.expect(held.words(file: "cart.ts") ?? "", "scout changed this file while you have text in it that is not saved.", "the bar names the agent")
        story.expect(reach([.typed, .diskChanged(text: "t", agent: nil)]).words(file: "cart.ts") ?? "",
            "This file changed on disk while you have text in it that is not saved.", "without an agent it says that it changed on disk")
        story.expect(reach([.typed, .diskDeleted]).words(file: "cart.ts") ?? "", "cart.ts was deleted on disk. Your text is still here.", "a deleted file with his text says that his text is still here")
        story.expect(reach([.diskDeleted]).words(file: "cart.ts") ?? "", "cart.ts was deleted on disk.", "a deleted file without his text says only that")
        story.expect(reach([.typed, .diskChanged(text: "t", agent: "scout"), .takeTheirs]).words(file: "cart.ts"), nil, "after he chose there is no bar")
    }

    /// A small world that does what the effects say: an editor, a disk, and what waits.
    private struct World {
        var state = FileConflict()
        var editor = "start"
        var disk = "start"
        var typedCount = 0
        var log: [String] = []

        mutating func send(_ event: FileConflict.Event) {
            for effect in state.take(event) {
                switch effect {
                case let .apply(text, _), let .replaceEditor(text): editor = text
                case .write:
                    disk = editor
                    _ = state.take(.saved)
                case .nudge, .compare, .endCompare: break
                }
            }
        }
    }

    func testOverTenThousandRandomHistoriesNoTextIsEverLost() {
        let story = Story()
        var seed: UInt64 = 0xDEAD_BEEF_CAFE_F00D
        func next(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(max(below, 1)))
        }
        story.given("10,000 histories of 30 steps each: he types, pauses, saves, undoes, agents write, the file is deleted, and he chooses at the bar or does not")
        var failures: [String] = []
        for history in 0..<10_000 where failures.count < 3 {
            var world = World()
            var steps: [String] = []
            for step in 0..<30 {
                // His text, and the text that is on disk, before this step.
                let mine = world.editor, theirs = world.state.incoming?.text
                let disk = world.disk
                let wasDirty = world.state.dirty
                let choice = next(10)
                var explicit = false
                switch choice {
                case 0, 1:
                    world.typedCount += 1
                    world.editor += " mine\(world.typedCount)"
                    world.send(.typed)
                    steps.append("types")
                case 2:
                    let text = "agent \(history).\(step)"
                    world.disk = text
                    world.send(.diskChanged(text: text, agent: next(2) == 0 ? "scout" : nil))
                    steps.append("agent writes")
                case 3:
                    world.send(.saveAsked(byKey: false))
                    steps.append("pauses")
                case 4:
                    world.send(.saveAsked(byKey: true))
                    steps.append("saves")
                case 5:
                    explicit = true
                    world.send(.takeTheirs)
                    steps.append("takes theirs")
                case 6:
                    explicit = true
                    world.send(.keepMine)
                    steps.append("keeps mine")
                case 7:
                    world.send(next(2) == 0 ? .showDiff : .hideDiff)
                    steps.append("shows or hides the difference")
                case 8:
                    world.send(.diskDeleted)
                    steps.append("file deleted")
                default:
                    steps.append("waits")
                }
                // Unless he chose at the bar: unsaved text of his is still in the editor.
                if wasDirty, !explicit, !world.editor.hasPrefix(mine) {
                    failures.append("history \(history), after \(steps.joined(separator: ", ")): his unsaved text \(mine.debugDescription) is not in the editor any more, which holds \(world.editor.debugDescription)")
                }
                // Unless he chose to keep his: what an agent wrote is on disk, in the editor or waiting.
                if !explicit, choice != 2, choice != 8, let theirs, world.disk != theirs, world.editor != theirs, world.state.incoming?.text != theirs {
                    failures.append("history \(history), after \(steps.joined(separator: ", ")): the agent's text \(theirs.debugDescription) is nowhere any more")
                }
                // A pause never writes his text over a change that waits or over a deleted file.
                if choice == 3, theirs != nil, world.disk != disk {
                    failures.append("history \(history), after \(steps.joined(separator: ", ")): a pause wrote over the agent's change that waited")
                }
                // A change that waits is always the one that is on disk.
                if let held = world.state.incoming?.text, held != world.disk {
                    failures.append("history \(history), after \(steps.joined(separator: ", ")): what waits (\(held.debugDescription)) is not what is on disk (\(world.disk.debugDescription))")
                }
                // Without unsaved text and without a deleted file, the editor shows what is on disk.
                if !world.state.dirty, !world.state.gone, world.state.incoming == nil, choice != 8, world.editor != world.disk {
                    failures.append("history \(history), after \(steps.joined(separator: ", ")): the file is clean but the editor (\(world.editor.debugDescription)) is not what is on disk (\(world.disk.debugDescription))")
                }
            }
        }
        story.expect(failures, [], "in no history is his unsaved text lost, an agent's text lost, or a clean file different from the disk")
    }

    func testAReferenceNamesAFileAndItsLines() {
        let story = Story()
        story.expect(FileReference.make(path: "/p/src/cart.ts", from: 14, to: 19), "/p/src/cart.ts:14-19", "several lines are first to last")
        story.expect(FileReference.make(path: "/p/src/cart.ts", from: 7, to: 7), "/p/src/cart.ts:7", "one line is only its number")
        story.expect(FileReference.make(path: "/p/a.ts", from: 9, to: 3), "/p/a.ts:3-9", "the smaller number is first, however he selected")
        let parsed = FileReference.parse("/p/src/cart.ts:14-19")
        story.expect(parsed?.path ?? "", "/p/src/cart.ts", "the file of a reference is read back")
        story.expect(parsed?.lines ?? "", "14-19", "and its lines")
        story.expect(FileReference.parse("/p/src/cart.ts") == nil, "a plain path is no reference", actual: "it was read as one")
        story.expect(FileReference.parse("/p/odd:name.ts") == nil, "a colon in a file's name alone is no reference", actual: "it was read as one")
    }
}
