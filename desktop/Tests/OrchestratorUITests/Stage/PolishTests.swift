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
}
