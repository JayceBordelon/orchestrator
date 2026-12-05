import AppKit
import SwiftUI
@testable import OrchestratorCore
import XCTest

@testable import OrchestratorUI

/// The small things of the project window and of test runs that the UX test found
/// (UX-42, UX-43 and the rest of ide-polish).
@MainActor
final class PolishTests: XCTestCase {
    /// UX-42: every store of the app takes its folder from one rule, so an app started for
    /// a test (which names its runtime with ORCHESTRATOR_RT_DESKTOP_DIR) never installs
    /// icon themes into the person's Library.
    func testEveryTestRunKeepsItsStateOutOfThePersonsLibrary() {
        XCTAssertEqual(MessageFile.testRun(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": "/tmp/a"], bundled: nil), "/tmp/a")
        XCTAssertEqual(MessageFile.testRun(environment: ["ORCHESTRATOR_RT_TEST_RUN": "/tmp/b"], bundled: nil), "/tmp/b")
        XCTAssertEqual(MessageFile.testRun(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": "/tmp/a"], bundled: "/tmp/c"), "/tmp/c")
        XCTAssertNil(MessageFile.testRun(environment: [:], bundled: nil))
        let folder = MessageFile.directory(environment: ["ORCHESTRATOR_RT_DESKTOP_DIR": "/tmp/a"]).path
        XCTAssertEqual(folder, "/tmp/a/desktop-state")
        let store = IconThemeStore(defaults: UserDefaults(suiteName: "polish-\(UUID().uuidString)")!)
        XCTAssertFalse(store.library.folder.path.contains("/Library/Application Support"), store.library.folder.path)
    }

    /// UX-43: one key per project ever opened piled up in the app's defaults. Projects
    /// whose folder is gone are forgotten, and only the newest are kept.
    func testTheTabsOfGoneOrOldProjectsAreForgotten() {
        let defaults = UserDefaults(suiteName: "polish-tabs-\(UUID().uuidString)")!
        let key = { (path: String) in AppModel.tabsKey + ":" + path }
        defaults.set(["tabs": [], "active": "", "at": 5.0], forKey: key("/gone"))
        for n in 0..<50 { defaults.set(["tabs": [], "active": "", "at": Double(n)], forKey: key("/here/\(n)")) }
        defaults.set(["tabs": [], "active": ""], forKey: key("/here/old-without-time"))
        defaults.set(["tabs": [], "active": "", "at": 0.0], forKey: key("/current"))
        AppModel.pruneTabs(in: defaults, keeping: key("/current")) { $0.hasPrefix("/here") }
        let left = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(AppModel.tabsKey + ":") }
        XCTAssertEqual(left.count, AppModel.keptProjects)
        XCTAssertTrue(left.contains(key("/current")), "the project being opened stays")
        XCTAssertFalse(left.contains(key("/gone")))
        XCTAssertFalse(left.contains(key("/here/old-without-time")))
        XCTAssertTrue(left.contains(key("/here/49")))
        XCTAssertFalse(left.contains(key("/here/10")))
    }

    /// UX-14: at large text a short name in a deep row ("View1.tsx" at 1.6) was cut while
    /// the row kept an empty space for a count and dot it did not show.
    func testATreeNameIsWholeWhereTheRowHasRoomAtEveryTextSize() {
        Probes.on = true
        defer { Probes.on = false }
        for scale in [1.0, 1.3, 1.6, 2.0] as [CGFloat] {
            for depth in [0, 1, 2] {
                for changes in [0, 1, 12] {
                    let name = "View1.tsx"
                    let row = FileRow(entry: FileEntry(path: "/p/src/ui/\(name)", name: name, isFolder: false), depth: depth, isOpen: false)
                    var frames: [ProbeFrame] = []
                    let view = FileRowView(row: row, isShown: false, scale: scale, changes: changes, action: {})
                        .environment(\.textScale, scale)
                        .onPreferenceChange(ProbeKey.self) { frames = $0 }
                    let host = NSHostingView(rootView: view)
                    let ideal = NSHostingView(rootView: SwiftUI.Text(name).font(Stage.label(scale)).fixedSize()).fittingSize.width
                    // Just the room the row needs: its lead, indent, icon, gap, the name,
                    // the marks it shows and its end.
                    let needed = (Tree.lead + CGFloat(depth) * Tree.indent + Tree.icon + Tree.gap) * scale + ideal
                        + FileRowView.marksWidth(changes, scale) + 8
                    host.frame = NSRect(x: 0, y: 0, width: ceil(needed) + 1, height: 60)
                    for _ in 0..<4 {
                        host.layoutSubtreeIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                    let shown = frames.first { $0.name == "file-name" }?.frame.width ?? 0
                    XCTAssertGreaterThanOrEqual(shown + 0.5, ideal, "\(name) whole at text \(scale), depth \(depth), \(changes) changes")
                }
            }
        }
    }

    /// UX-35: a count never breaks inside its number, a large one is said short.
    func testAResultsFactsKeepTheirNumbersWhole() {
        let hit = OpenVSX.Hit(namespace: "vscode-icons-team", name: "vscode-icons", version: "13.0.0", downloadCount: 1_651_496)
        let facts = FileIconsSettings.facts(hit)
        XCTAssertEqual(facts.replacingOccurrences(of: "\u{00A0}", with: " "), "vscode-icons-team · 13.0.0 · 1.7M downloads")
        let small = FileIconsSettings.facts(OpenVSX.Hit(namespace: "a", name: "b", downloadCount: 1980))
        XCTAssertFalse(small.contains(", "), "no place to break inside 1,980")
        XCTAssertEqual(facts.split(separator: " ").count, 3, "a break only after the dot between two facts")
    }

    final class Failing: OpenVSXTransport, @unchecked Sendable {
        func get(_ url: URL, most: Int) async throws -> Data { throw URLError(.notConnectedToInternet) }
    }

    /// UX-36: a failed install is said in the row he pressed, with what to do, and goes
    /// when he tries again.
    func testAFailedInstallIsSaidInItsOwnRow() async throws {
        let library = IconThemeLibrary(folder: FileManager.default.temporaryDirectory.appendingPathComponent("polish-\(UUID().uuidString)"))
        let store = IconThemeStore(defaults: UserDefaults(suiteName: "polish-\(UUID().uuidString)")!, library: library, transport: Failing())
        let hit = OpenVSX.Hit(namespace: "a", name: "b", version: "1", displayName: "B Icons",
                              files: .init(download: URL(string: "https://open-vsx.org/api/a/b/1/file/b.vsix")))
        store.install(hit)
        for _ in 0..<100 where store.failed[hit.id] == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(store.failed[hit.id], "Open VSX could not be reached, so nothing was installed. Try again.")
        XCTAssertNil(store.notice, "not far away between the built in choices")
        store.install(hit)
        XCTAssertNil(store.failed[hit.id], "trying again clears the words")
        XCTAssertEqual(IconThemeStore.words(SafeZip.Failure.unsafeName("x"), "B"),
                       "The package could not be unpacked safely, so nothing was installed. Choose another theme.")
    }

    /// UX-33: the rail said "It came from OrchestratorDes 95838 < bash 13461 < zsh 13434 <
    /// claude.exe 71050 < zsh 70788 < orchestrator 35367." Words for a person instead.
    func testTheRailNamesAProgramNotAProcessChain() {
        let chain = "OrchestratorDes 95838 < bash 13461 < zsh 13434 < claude.exe 71050 < zsh 70788 < orchestrator 35367"
        XCTAssertEqual(AppModel.program(chain), "another Orchestrator app, started by Claude Code")
        XCTAssertEqual(AppModel.program("vim 12 < zsh 11 < orchestrator 10"), "vim")
        // Seen in the scenario K rerun, the app launched under a timeout.
        XCTAssertEqual(AppModel.program("OrchestratorDes 9 < gtimeout 8 < bash 7 < claude 6 < orchestrator 5"), "another Orchestrator app, started by Claude Code")
        XCTAssertEqual(AppModel.program("node 5 < orchestrator 4"), "a Node program")
        XCTAssertEqual(AppModel.program("pid 77"), nil)
        XCTAssertNil(AppModel.program(""))
        var entry = JournalEntry(seq: 1, atMs: 1, kind: .attached, paneID: "w1:p1")
        entry.by = chain
        let sentence = AppModel.told(entry, name: "the orchestrator").sentence
        XCTAssertEqual(sentence, "Something unknown attached to the terminal of the orchestrator. It came from another Orchestrator app, started by Claude Code.")
        XCTAssertNil(sentence.range(of: "[0-9]", options: .regularExpression), "no pids")
    }

    /// UX-44: two project windows both read the trace's command file, and whichever read
    /// first took the command. Now one reader routes each line to its window.
    func testTraceCommandsReachTheWindowTheyName() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("polish-trace-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default
        func project(_ name: String) throws -> URL {
            let root = base.appendingPathComponent(name)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            for file in ["a.txt", "b.txt", "c.txt"] { try Data("\(file)\n".utf8).write(to: root.appendingPathComponent(file)) }
            return root.resolvingSymlinksInPath()
        }
        let trace = base.appendingPathComponent("trace")
        try fm.createDirectory(at: trace, withIntermediateDirectories: true)
        let before = StageTrace.folder
        StageTrace.folder = trace
        defer { StageTrace.folder = before }
        let shop = Workbench(project: Project(root: try project("shop")), bridge: nil, watches: false)
        let blog = Workbench(project: Project(root: try project("blog")), bridge: nil, watches: false)
        // A window without an editor page makes no trace of its own, so the test makes them.
        let traces = [StageTrace(shop), StageTrace(blog)]
        XCTAssertEqual(traces.compactMap { $0 }.count, 2)
        try Data("open a.txt\n@blog open b.txt\n@nowhere open c.txt\n".utf8).write(to: trace.appendingPathComponent("do"))
        try Data("open c.txt\n".utf8).write(to: trace.appendingPathComponent("do.blog"))
        try Data("open c.txt\n".utf8).write(to: trace.appendingPathComponent("do.tmp"))
        StageTrace.route(trace)
        let names = { (bench: Workbench) in bench.tabs.map { ($0.id as NSString).lastPathComponent }.sorted() }
        XCTAssertEqual(names(shop), ["a.txt"], "a plain line goes to the first window opened")
        XCTAssertEqual(names(blog), ["b.txt", "c.txt"], "an addressed line and a window's own file go to that window")
        XCTAssertFalse(fm.fileExists(atPath: trace.appendingPathComponent("do").path))
        XCTAssertTrue(fm.fileExists(atPath: trace.appendingPathComponent("do.tmp").path), "a file still being written is left alone")
        let said = (try? String(contentsOf: trace.appendingPathComponent("trace.jsonl"), encoding: .utf8)) ?? ""
        XCTAssertTrue(said.contains("unaddressed"), "a line for no window is said, not lost silently")
    }
}
