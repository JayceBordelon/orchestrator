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
        "src/ui/View1.tsx": "export {}\n",
        "src/ui/View2.tsx": "export {}\n",
        "src/ui/View8.tsx": "export {}\n",
        "src/ui/cart.css": "a {}\n",
    ]

    func testTheTreeOfAProjectWithFilesOfManyKinds() throws {
        let story = Story()
        // The last at large text in a narrow tree, as UX-14 found it (names cut with room to spare).
        for (dark, scale, width) in [(false, 1.0, 280.0), (true, 1.0, 280.0), (false, 1.6, 240.0)] as [(Bool, CGFloat, CGFloat)] {
            let root = try StageFixture.make(Self.files)
            story.given("the project \(root.lastPathComponent) with files of many kinds, \(dark ? "dark" : "light"), text \(scale)")
            let rig = StageRig(story, project: root, size: NSSize(width: 1300, height: 800), rows: CrewShotsTests.rows(), state: .working)
            defer { rig.close() }
            rig.ready()
            let path = { (name: String) in root.appendingPathComponent(name).path }
            story.when("src and tests are opened, cart.ts is in front, and an agent writes cart.ts and checkout.ts")
            rig.bench.tree.toggle(path("src"))
            story.wait(for: "src to be open", seconds: 5) { rig.bench.tree.rows.contains { $0.entry.path == path("src/cart.ts") } }
            rig.bench.tree.toggle(path("tests"))
            story.wait(for: "tests to be open", seconds: 5) { rig.bench.tree.rows.contains { $0.entry.path == path("tests/cart.test.ts") } }
            rig.bench.tree.toggle(path("src/ui"))
            story.wait(for: "src/ui to be open", seconds: 5) { rig.bench.tree.rows.contains { $0.entry.path == path("src/ui/View1.tsx") } }
            rig.open("src/cart.ts")
            rig.bench.select(path("src/cart.ts"), focus: false)
            _ = rig.ask(.follow(false))
            rig.bench.toggleFollow()
            rig.model.workbench?.heard([StageLiveTests.edited(1, "w1:p2", path("src/format.ts")), StageLiveTests.edited(2, "w1:p5", path("src/api/checkout.ts"))])
            try Data("export const money = (n: number) => n.toFixed(2);\n".utf8).write(to: URL(fileURLWithPath: path("src/format.ts")))
            try Data("export {}\n".utf8).write(to: URL(fileURLWithPath: path("src/api/checkout.ts")))
            story.wait(for: "the changes to be seen", seconds: 10) { rig.bench.unseen.count == 2 }

            story.wait(for: "the built in icon theme to be read", seconds: 10) { IconThemeStore.shared.theme != nil }
            let host = NSHostingView(rootView: FileTreeView(bench: rig.bench, tree: rig.bench.tree, marks: rig.bench.live)
                .environment(\.textScale, scale))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 720 * scale)
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: 720 * scale), styleMask: [.borderless], backing: .buffered, defer: false)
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
            let image = Self.draw(host)
            let colors = Set(stride(from: 0, to: image.pixelsHigh, by: 7).flatMap { y in
                stride(from: 0, to: image.pixelsWide, by: 5).map { image.colorAt(x: $0, y: y)?.description ?? "" }
            })
            story.expect(colors.count > 8, "the tree shows more than a ground", actual: "\(colors.count) colors")
            try Self.keep(image, "tree-\(dark ? "dark" : "light")\(scale > 1 ? "-large-text" : "")", story)
        }
    }

    /// Answers recorded from open-vsx.org, from the core tests' fixtures.
    final class Recorded: OpenVSXTransport, @unchecked Sendable {
        static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OrchestratorCoreTests/Fixtures/openvsx")
        func get(_ url: URL, most: Int) async throws -> Data {
            let api = "https://open-vsx.org/api"
            let pages = [OpenVSX.searchURL("icons").absoluteString: "search-icons.json",
                         "\(api)/vscode-icons-team/vscode-icons/13.0.0/file/package.json": "manifest-vscode-icons.json",
                         "\(api)/miguelsolorio/fluent-icons/0.0.19/file/package.json": "manifest-fluent-icons.json",
                         "\(api)/BeardedBear/beardedicons/1.22.0/file/package.json": "manifest-beardedicons.json"]
            // The logos were not recorded (Open VSX sends them on to another host): stand ins of one tint each.
            if url.lastPathComponent.hasSuffix(".png") { return Self.logo(url.path.contains("Bearded") ? .systemOrange : .systemBlue) }
            guard let name = pages[url.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return try Data(contentsOf: Self.folder.appendingPathComponent(name))
        }

        static func logo(_ tint: NSColor) -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            tint.setFill()
            NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 56, height: 56), xRadius: 12, yRadius: 12).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 20, y: 20, width: 24, height: 24)).fill()
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:]) ?? Data()
        }
    }

    func testTheFileIconsSettingsWithTheBuiltInThemeAndAnOpenVSXSearch() throws {
        let story = Story()
        for dark in [false, true] {
            story.given("the file icons settings, \(dark ? "dark" : "light"), with Material chosen and a search for icons")
            let store = IconThemeStore(defaults: UserDefaults(suiteName: "icons-\(UUID().uuidString)")!,
                                       library: IconThemeLibrary(folder: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("icons-\(UUID().uuidString)")),
                                       transport: Recorded())
            story.wait(for: "the theme", seconds: 10) { store.theme != nil }
            store.find("icons")
            story.wait(for: "the search", seconds: 10) { if case .found = store.search { return true } else { return false } }
            if case let .found(hits) = store.search {
                story.expect(hits.map(\.id), ["vscode-icons-team.vscode-icons", "BeardedBear.beardedicons"], "only extensions with file icon themes are shown")
            }
            _ = store.preview(.material)
            if case let .found(hits) = store.search {
                for hit in hits { _ = store.picture(hit) }
                story.wait(for: "the results' pictures", seconds: 10) { hits.allSatisfy { store.pictures[$0.id] != nil } }
            }
            let host = NSHostingView(rootView: FileIconsSettings(store: store).padding(24).frame(width: 640, alignment: .topLeading)
                .background(Stage.chrome).environment(\.textScale, 1))
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: NSSize(width: 640, height: max(size.height, 400)))
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 640, height: host.frame.height), styleMask: [.borderless], backing: .buffered, defer: false)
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
            try Self.keep(Self.draw(host), "file-icons-settings-\(dark ? "dark" : "light")", story)
            store.choose(.simple)
            story.expect(store.choice, .simple, "a choice is taken")
            story.expect(store.defaults.string(forKey: IconThemeStore.defaultsKey) ?? "", "simple", "and kept")
        }
    }

    static func draw(_ host: NSView) -> NSBitmapImageRep {
        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: image) }
        return image
    }

    static func keep(_ image: NSBitmapImageRep, _ name: String, _ story: Story) throws {
        guard let folder = Story.runFolder?.appendingPathComponent("pictures") else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Shots.write(image, folder.appendingPathComponent("\(name).png").path)
        story.note("picture kept: pictures/\(name).png")
    }
}
