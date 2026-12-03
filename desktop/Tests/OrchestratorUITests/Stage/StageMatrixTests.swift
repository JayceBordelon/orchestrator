import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The stage laid out at every window size of the matrix, every text size, 0 to 12
/// agents and names of every shape. Each case is laid out in the real views and judged
/// from where its parts are: nothing outside the window, nothing over another part.
@MainActor
final class StageMatrixTests: XCTestCase {
    static let agents = [0, 1, 2, 3, 5, 8, 12]

    /// A project with long and odd names, and deep folders.
    static func oddProject() throws -> URL {
        try StageFixture.make([
            "a-file-with-a-very-long-name-that-goes-on-and-on-and-does-not-stop-before-the-edge.config.generated.ts": "export {}\n",
            "深い/フォルダ/設計レビューのためのとても長い名前のファイル.md": "# 長い\n",
            "deep/one/two/three/four/five/six/seven/eight/nine/ten/leaf.ts": "export {}\n",
            "🚀 rocket file.txt": "go\n",
        ])
    }

    func lay(_ story: Story, _ size: CGSize, project: URL, rows: [AgentRow], scale: CGFloat = 1, dark: Bool = false, open: [String] = ["src/cart.ts"],
             folders: [String] = ["src"], arrange: (StageRig) -> Void = { _ in }) -> (StageRig, [String]) {
        let rig = StageRig(story, project: project, size: NSSize(width: size.width, height: size.height), dark: dark, scale: scale, rows: rows,
            conversation: CrewShotsTests.conversation(), state: .working, page: false)
        for folder in folders { rig.bench.tree.toggle(project.appendingPathComponent(folder).path) }
        for name in open { rig.bench.open(project.appendingPathComponent(name).path, focus: false) }
        let end = Date().addingTimeInterval(5)
        while Date() < end, rig.bench.tree.phase != .shown || rig.bench.tabs.contains(where: { $0.body == .loading }) { rig.turn(0.005) }
        arrange(rig)
        rig.turn(0.03)
        rig.turn(0.01)
        return (rig, Self.faults(rig, size: size, rows: rows.count, scale: scale))
    }

    /// What is wrong with a case, in words that name the part and where it is.
    static func faults(_ rig: StageRig, size: CGSize, rows: Int, scale: CGFloat) -> [String] {
        var out: [String] = []
        let window = CGRect(origin: .zero, size: size)
        func one(_ name: String) -> CGRect? { rig.frames(name).first }
        guard let editor = one("editor") else { return ["no editor"] }
        let tree = one("tree") ?? .zero, rail = one("rail") ?? .zero
        let widths = StageView.widths(window: size.width, tree: Double(Stage.tree), rail: Double(Stage.rail), treeShown: rig.bench.treeShown, railShown: rig.bench.railShown)
        if abs(tree.width - widths.tree) > 0.5 { out.append("the tree is \(tree.width) wide, expected \(widths.tree)") }
        if abs(rail.width - widths.rail) > 0.5 { out.append("the rail is \(rail.width) wide, expected \(widths.rail)") }
        if editor.width < Stage.editorLeast - 0.5 { out.append("the editor is \(editor.width) wide, less than its least \(Stage.editorLeast)") }
        for (name, frame) in [("tree", tree), ("editor", editor), ("rail", rail)] where frame.width > 0 {
            if frame.minX < -0.5 || frame.maxX > window.maxX + 0.5 || frame.maxY > window.maxY + 0.5 || frame.minY < -0.5 {
                out.append("the \(name) is outside the window: \(frame)")
            }
        }
        if tree.width > 0, tree.maxX > editor.minX + 0.5 { out.append("the tree lies over the editor: \(tree) and \(editor)") }
        if rail.width > 0, editor.maxX > rail.minX + 0.5 { out.append("the editor lies under the rail: \(editor) and \(rail)") }
        for tab in rig.frames("tab") where tab.width > 0 {
            if tab.minY < editor.minY - 0.5 || tab.maxY > editor.minY + Stage.tabs + 0.5 { out.append("a tab is not in the tab bar: \(tab)") }
            if tab.width > (Stage.tabMost * scale + 60) { out.append("a tab is wider than its most: \(tab.width)") }
        }
        if tree.width > 0 {
            for file in rig.frames("file") where file.width > 0 && (file.minX < tree.minX - 0.5 || file.maxX > tree.maxX + 0.5) {
                out.append("a file row runs out of the tree: \(file), tree \(tree)")
            }
        }
        if rail.width > 0 {
            for agent in rig.frames("agent") where agent.width > 0 {
                if agent.minX < rail.minX - 0.5 || agent.maxX > rail.maxX + 0.5 { out.append("an agent row runs out of the rail: \(agent), rail \(rail)") }
            }
            let shown = rig.frames("agent").filter { $0.height > 0 }
            for (a, b) in zip(shown, shown.dropFirst()) where a.intersects(b.insetBy(dx: 0, dy: 0.5)) { out.append("two agent rows overlap: \(a) and \(b)") }
            if let entry = one("entry") {
                if entry.minX < rail.minX - 0.5 || entry.maxX > rail.maxX + 0.5 { out.append("the entry box runs out of the rail: \(entry), rail \(rail)") }
                if entry.maxY > window.maxY - 4 || entry.minY < 0 { out.append("the entry box is not wholly in sight: \(entry)") }
                if entry.width < min(240, rail.width - 40) { out.append("the entry box is too narrow to write in: \(entry.width)") }
                // The agents never push the entry box out: they scroll within their share.
                if let lowest = shown.map(\.maxY).max(), lowest > entry.minY { out.append("agent rows reach down to the entry box: \(lowest) and \(entry)") }
            } else if rig.model.openRows.isEmpty {
                out.append("no entry box in the rail")
            }
            if rows == 0, one("agents-word") == nil { out.append("no word in the rail where there are no agents") }
        }
        return out
    }

    func testEveryWindowSizeOfTheMatrix() throws {
        let story = Story()
        let project = try StageFixture.make()
        let cells = BreakerMatrix.cells(least: Stage.least(1))
        story.given("the project open with one file, 4 agents, at each of \(cells.count) window sizes")
        // One window, made each size in turn, as a person drags it.
        let (rig, first) = lay(story, CGSize(width: 1440, height: 900), project: project, rows: CrewMatrixTests.rows(4))
        defer { rig.close() }
        var faults = first.map { "1440x900: \($0)" }
        for (cell, name) in cells {
            let size = CGSize(width: cell.width, height: cell.height)
            rig.resize(size)
            faults += Self.faults(rig, size: size, rows: 4, scale: 1).map { "\(cell.width)x\(cell.height) (\(name)): \($0)" }
        }
        story.expect(cells.count > 100, "the matrix has more than 100 different window sizes", actual: "\(cells.count)")
        story.expect(Array(faults.prefix(30)), [], "no part is clipped, outside the window or over another, at any of \(cells.count) sizes")
    }

    func testEveryCountOfAgentsFromNoneToTwelve() throws {
        let story = Story()
        let project = try StageFixture.make()
        var faults: [String] = []
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 900, height: 700), Stage.least(1), CGSize(width: 2560, height: 1440)] {
            for count in Self.agents {
                story.when("\(count) agents in a \(Int(size.width)) by \(Int(size.height)) window")
                let (rig, found) = lay(story, size, project: project, rows: CrewMatrixTests.rows(count))
                faults += found.map { "\(Int(size.width))x\(Int(size.height)), \(count) agents: \($0)" }
                rig.close()
            }
        }
        story.expect(faults, [], "with 0 to 12 agents the rail keeps its rows in it and the entry box in sight")
    }

    func testEveryTextSize() throws {
        let story = Story()
        let project = try StageFixture.make()
        var faults: [String] = []
        for scale in BreakerMatrix.scales {
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 900, height: 640), CGSize(width: 1024, height: 665)] {
                let least = Stage.least(scale)
                let size = CGSize(width: max(size.width, least.width), height: max(size.height, least.height))
                story.when("text at \(scale) in a \(Int(size.width)) by \(Int(size.height)) window")
                let (rig, found) = lay(story, size, project: project, rows: CrewMatrixTests.rows(5), scale: scale)
                faults += found.map { "\(Int(size.width)) at \(scale): \($0)" }
                rig.close()
            }
        }
        story.expect(faults, [], "at every text size from 0.8 to 2 nothing is clipped or overlaps")
    }

    func testLongAndOddNamesStayInTheirPlaceAndCanBeReadWhole() throws {
        let story = Story()
        let project = try Self.oddProject()
        var faults: [String] = []
        let long = "a-file-with-a-very-long-name-that-goes-on-and-on-and-does-not-stop-before-the-edge.config.generated.ts"
        for shape in ["plain", "long", "wide", "emoji"] {
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 900, height: 700), Stage.least(1)] {
                story.when("agent names of the shape \"\(shape)\" and long file names in a \(Int(size.width)) wide window")
                let (rig, found) = lay(story, size, project: project, rows: CrewMatrixTests.rows(5, shape: shape),
                    open: [long, "深い/フォルダ/設計レビューのためのとても長い名前のファイル.md", "🚀 rocket file.txt"], folders: ["deep", "deep/one", "deep/one/two", "深い"])
                faults += found.map { "\(shape) at \(Int(size.width)): \($0)" }
                // What is cut in its row can be read whole where the pointer rests.
                BreakerHints.listen()
                var hints = Set(BreakerHints.all(rig.view))
                // A tooltip is put in a moment after its view.
                let end = Date().addingTimeInterval(2)
                while !hints.contains(long), Date() < end {
                    rig.turn(0.02)
                    hints = Set(BreakerHints.all(rig.view))
                }
                if !hints.contains(long) { faults.append("\(shape) at \(Int(size.width)): the long file name has no tooltip with its whole name") }
                if shape == "long", !hints.contains(where: { $0.hasPrefix("an-agent-whose-name-goes-on-and-on-0") }) {
                    faults.append("\(shape) at \(Int(size.width)): the long agent name has no tooltip with its whole name")
                }
                rig.close()
            }
        }
        story.expect(faults, [], "long, wide and emoji names stay inside the tree, the tabs and the rail, and each has a tooltip with the whole name")
    }

    func testTheTreeAndTheRailHiddenAndShown() throws {
        let story = Story()
        let project = try StageFixture.make()
        var faults: [String] = []
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 900, height: 700), Stage.least(1)] {
            for (tree, rail) in [(true, true), (false, true), (true, false), (false, false)] {
                story.when("files \(tree ? "shown" : "hidden"), rail \(rail ? "shown" : "hidden"), \(Int(size.width)) wide")
                let (rig, found) = lay(story, size, project: project, rows: CrewMatrixTests.rows(3)) { rig in
                    rig.bench.treeShown = tree
                    rig.bench.railShown = rail
                    rig.turn(0.4)
                }
                faults += found.map { "\(Int(size.width)) tree \(tree) rail \(rail): \($0)" }
                if !rail, let editor = rig.frames("editor").first, abs(editor.maxX - size.width) > 0.5 { faults.append("\(Int(size.width)): with the rail hidden the editor does not reach the window's edge: \(editor)") }
                rig.close()
            }
        }
        story.expect(faults, [], "hiding the files or the rail gives their room to the editor, at every size")
    }

    func testEveryPartIsSaidToVoiceOverInTheOrderItIsSeen() throws {
        let story = Story()
        let project = try StageFixture.make()
        story.given("the project with two files open, src unfolded, and 3 agents")
        let (rig, faults) = lay(story, CGSize(width: 1440, height: 900), project: project, rows: CrewMatrixTests.rows(3), open: ["src/cart.ts", "README.md"])
        defer { rig.close() }
        story.expect(faults, [], "the case itself is laid out without a fault")
        BreakerHints.listen()
        rig.turn(0.5)
        story.note("said, with what the pointer shows: \(BreakerHints.said(rig.view).map { "\($0.role) \"\($0.label)\" help \"\($0.help)\"" }.joined(separator: "\n  "))")
        let spoken = BreakerHints.spoken(rig.view)
        story.note("VoiceOver is told: \(spoken.joined(separator: " | "))")
        func place(_ label: String) -> Int? { spoken.firstIndex { $0 == label || $0.hasPrefix(label) } }
        let order = ["Project checkout-web", "Files of checkout-web", "Folder src, open", "cart.ts", "Open files", "Agents", "tests, Sonnet 5.5, needs you", "Message to the orchestrator"]
        let places = order.map(place)
        story.expect(places.map { $0 != nil }, order.map { _ in true }, "each of these is said: \(order.joined(separator: ", "))")
        story.expect(places.compactMap { $0 }, places.compactMap { $0 }.sorted(), "they are said in the order they are seen: the project, its files, the open files, the agents, the entry box")
        story.expect(spoken.contains("README.md"), "the tab that is shown is said by its file's name", actual: spoken.joined(separator: " | "))
    }
}

/// What a view tells a person who does not see it or who rests the pointer on it,
/// read the way VoiceOver reads it.
@MainActor
enum BreakerHints {
    struct Said: Equatable { var label: String; var help: String; var role: String }

    /// SwiftUI makes what it says only once something listens.
    static func listen() {
        (NSApplication.shared as NSObject).accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    static func said(_ root: NSView) -> [Said] {
        var out: [Said] = []
        // By the names of the methods, as what SwiftUI makes is of no public type.
        func text(_ item: NSObject, _ name: String) -> String {
            let selector = NSSelectorFromString(name)
            guard item.responds(to: selector), let found = item.perform(selector)?.takeUnretainedValue() else { return "" }
            return found as? String ?? (found as? NSAccessibility.Role)?.rawValue ?? ""
        }
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 60, let item = element as? NSObject else { return }
            let label = text(item, "accessibilityLabel").isEmpty ? text(item, "accessibilityTitle") : text(item, "accessibilityLabel")
            let help = text(item, "accessibilityHelp")
            if !label.isEmpty || !help.isEmpty { out.append(Said(label: label, help: help, role: text(item, "accessibilityRole"))) }
            let selector = NSSelectorFromString("accessibilityChildren")
            guard item.responds(to: selector), let children = item.perform(selector)?.takeUnretainedValue() as? [Any] else { return }
            for child in children { walk(child, depth + 1) }
        }
        walk(root, 0)
        return out
    }

    static func spoken(_ view: NSView) -> [String] { said(view).map(\.label).filter { !$0.isEmpty } }
    static func all(_ view: NSView) -> [String] { said(view).map(\.help).filter { !$0.isEmpty } }
}
