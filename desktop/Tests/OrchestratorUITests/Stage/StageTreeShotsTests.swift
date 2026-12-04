import AppKit
import OrchestratorTestSupport
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Pictures of the file tree alone, light and dark: folders open and closed, files of many
/// kinds, the file in front, and changes an agent made that he has not seen.
@MainActor
final class StageTreeShotsTests: XCTestCase {
    static let files: [String: String] = [
        ".env": "TOKEN=x\n",
        ".gitignore": "node_modules\n",
        "Cargo.toml": "[package]\nname = \"shop\"\n",
        "Cargo.lock": "# lock\n",
        "Dockerfile": "FROM node\n",
        "Makefile": "all:\n",
        "docs/guide.pdf": "%PDF\n",
        "docs/logo.svg": "<svg/>\n",
        "docs/notes.txt": "notes\n",
        "scripts/deploy.sh": "#!/bin/sh\n",
        "src/App.swift": "import SwiftUI\n",
        "src/main.rs": "fn main() {}\n",
        "src/styles.css": "body {}\n",
        "src/view.tsx": "export {}\n",
        "src/schema.sql": "select 1;\n",
        "config/ci.yml": "on: push\n",
        "tests/cart.test.ts": "test(\"total\", () => {});\n",
    ]

    func testTheTreeOfAProjectWithFilesOfManyKinds() throws {
        let story = Story()
        for dark in [false, true] {
            let root = try StageFixture.make(Self.files)
            story.given("the project \(root.lastPathComponent) with files of many kinds, \(dark ? "dark" : "light")")
            let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), rows: CrewShotsTests.rows(), state: .working)
            defer { rig.close() }
            rig.ready()
            let path = { (name: String) in root.appendingPathComponent(name).path }
            story.when("src and tests are opened, cart.ts is in front, and an agent writes cart.ts and checkout.ts")
            rig.bench.tree.toggle(path("src"))
            story.wait(for: "src to be open", seconds: 5) { rig.bench.tree.rows.contains { $0.entry.path == path("src/cart.ts") } }
            rig.bench.tree.toggle(path("tests"))
            story.wait(for: "tests to be open", seconds: 5) { rig.bench.tree.rows.contains { $0.entry.path == path("tests/cart.test.ts") } }
            rig.open("src/cart.ts")
            rig.bench.select(path("src/cart.ts"), focus: false)
            _ = rig.ask(.follow(false))
            rig.bench.toggleFollow()
            rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path("src/format.ts")), StageLiveTests.edited(2, "w1:p5", path("src/api/checkout.ts"))])
            try Data("export const money = (n: number) => n.toFixed(2);\n".utf8).write(to: URL(fileURLWithPath: path("src/format.ts")))
            try Data("export {}\n".utf8).write(to: URL(fileURLWithPath: path("src/api/checkout.ts")))
            story.wait(for: "the changes to be seen", seconds: 10) { rig.bench.unseen.count == 2 }

            let host = NSHostingView(rootView: FileTreeView(bench: rig.bench, tree: rig.bench.tree, marks: rig.bench.live)
                .environment(\.textScale, 1))
            host.frame = NSRect(x: 0, y: 0, width: 280, height: 720)
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 280, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.appearance = window.appearance
            window.contentView = host
            defer {
                window.orderOut(nil)
                window.contentView = nil
            }
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: image) }
            let colors = Set(stride(from: 0, to: image.pixelsHigh, by: 7).flatMap { y in
                stride(from: 0, to: image.pixelsWide, by: 5).map { image.colorAt(x: $0, y: y)?.description ?? "" }
            })
            story.expect(colors.count > 8, "the tree shows more than a ground", actual: "\(colors.count) colors")
            if let folder = Story.runFolder?.appendingPathComponent("pictures") {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Shots.write(image, folder.appendingPathComponent("tree-\(dark ? "dark" : "light").png").path)
                story.note("picture kept: pictures/tree-\(dark ? "dark" : "light").png")
            }
        }
    }
}
