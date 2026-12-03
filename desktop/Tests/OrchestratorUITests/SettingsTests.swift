import AppKit
import Metal
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Settings in a home of the test's own, in the app's real views, off screen.
@MainActor
final class SettingsRig {
    static let world = WorldRenderer(device: MTLCreateSystemDefaultDevice())
    let root: URL
    let app: AppModel
    private(set) var model: SettingsModel
    private var window: SettingsPanelWindow?
    private(set) var view: NSView?
    private var scale: CGFloat = 1
    private var dark = true

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        app = AppModel(
            store: store, pool: TerminalPool(location: location, metal: false),
            defaults: UserDefaults(suiteName: "settings-tests")!, messages: PictureTests.messages())
        var master = PictureTests.master
        master.cwd = root.appendingPathComponent("home").path
        store.show(phase: .live, rows: [], journal: [], master: master, masterState: .idle)
        model = SettingsModel(
            app: app, home: ClaudeHome(home: root.appendingPathComponent("home")), files: SafeFiles(backups: root.appendingPathComponent("backups")))
    }

    func use(_ model: SettingsModel) { self.model = model }

    /// What is not looked at any more would be laid out with every change.
    func shut() {
        window?.contentView = nil
        window = nil
        view = nil
    }

    func close() {
        app.saveMessagesNow()
        shut()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult func put(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent("home").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    var project: String { ".claude/projects/" + ClaudeHome.folderName(root.appendingPathComponent("home").path) }

    static func memory(_ name: String, _ about: String, _ type: String, _ body: String) -> String {
        "---\nname: \(name)\ndescription: \(about)\nmetadata:\n  type: \(type)\n---\n\n\(body)\n"
    }

    func memories() throws {
        let m = project + "/memory/"
        try put(m + "MEMORY.md", "- [a](only-talk.md): x\n- [b](no-dashes.md): y\n- [c](launchd.md): z\n- [gone](gone.md)\n")
        try put(m + "only-talk.md", Self.memory("only-talk", "Jayce talks to the orchestrator only, relay what agents ask", "feedback",
            "Agents report to the orchestrator.\n\n**Why:** one place to type.\n\nSee [[no-dashes]] and [[lost-link]]. The key is sk-ant-api03-abcdefghijklmnop."))
        try put(m + "no-dashes.md", Self.memory("no-dashes", "No em dashes or semicolons in anything written", "feedback", "They read as an AI tell."))
        try put(m + "launchd.md", Self.memory("launchd", "On macOS 26.5 bootstrap loads but never starts jobs", "reference", "Use kickstart."))
        try put(m + "fork.md", Self.memory("fork", "The fork is at ~/Personal/vcer", "project", "Binary vcer."))
        try put(".claude/projects/-x-other/memory/a.md", Self.memory("a", "Of another project", "user", "Hm."))
    }

    func rest() throws {
        try put(".claude/CLAUDE.md", "# Global\n\nNever use em dashes.\n")
        try put("CLAUDE.md", "# Here\n")
        try put(".zshrc.d/build-master.md", "# Master\n")
        try put(".zshrc.d/build-agent.md", "# Agent\n")
        try put(".claude/settings.json", """
            {
              "permissions": {"allow": ["WebFetch", "Bash(git status:*)"], "deny": ["Bash(rm -rf:*)"]},
              "skillOverrides": {"teardown": "off"},
              "enabledPlugins": {"frontend-design@claude-plugins-official": true, "vercel@claude-plugins-official": false},
              "hooks": {"SessionStart": [{"matcher": "^(startup|resume|clear|compact|fork)$", "hooks": [{"type": "command", "command": "bash '/Users/me/.claude/hooks/build-agent-state.sh' session"}]}]}
            }
            """)
        try put(".claude/skills/teardown/SKILL.md", "---\nname: teardown\ndescription: End this build runtime safely. Use only when the user asks for it.\n---\n")
        try put(".claude/skills/design-taste/SKILL.md", "---\nname: design-taste\ndescription: Builds professional company websites.\n---\n")
        for (id, title) in [("1", "Make the renderer faster"), ("2", "Find the race in the socket code"), ("3", "Write the config reference")] {
            try put("\(project)/\(id).jsonl", "{\"type\":\"user\",\"cwd\":\"/x\",\"message\":{\"content\":\"Look at the atlas please, then say what you found\"}}\n{\"type\":\"ai-title\",\"aiTitle\":\"\(title)\"}\n")
        }
    }

    /// Until everything asked for is read.
    func settle(_ times: Int = 400) {
        for _ in 0..<times {
            view?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.003))
            if model.isReading.isEmpty, !model.isSearching { break }
        }
        for _ in 0..<4 {
            view?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.003))
        }
    }

    func open(_ size: CGSize, scale: CGFloat = 1, dark: Bool = true) {
        shut()
        Probes.on = true
        Probes.last = []
        self.scale = scale
        self.dark = dark
        let host = NSHostingView(rootView: SettingsView(model: model, scale: scale, now: PictureTests.now)
            .onPreferenceChange(ProbeKey.self) { Probes.last = $0 })
        host.frame = NSRect(origin: .zero, size: size)
        let window = SettingsPanelWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.settings = model
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        self.window = window
        view = host
        settle()
    }

    var layout: SettingsLayout { SettingsLayout(size: view!.bounds.size, scale: scale) }

    func press(_ code: UInt16, _ text: String = "", command: Bool = false) -> Bool {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: command ? .command : [], timestamp: 0, windowNumber: window!.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        if command { return window!.performKeyEquivalent(with: event) }
        window!.sendEvent(event)
        return true
    }

    func picture() throws -> NSBitmapImageRep {
        let view = view!, size = view.bounds.size, place = CGRect(origin: .zero, size: size), pixels: CGFloat = 2
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width * pixels), height: Int(size.height * pixels), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: pixels, y: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let part = SettingsWorld.part(layout.panel, dark: dark, solid: false)
        if let world = SettingsRig.world?.image([part], .init(size: size, scale: pixels, dark: dark, flat: false, drift: 0)) {
            context.draw(world, in: place)
        }
        for world in Shots.findAll(WorldView.self, in: view) as [NSView] { world.isHidden = true }
        let text = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        memset(text.bitmapData!, 0, text.bytesPerRow * text.pixelsHigh)
        window!.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: text) }
        text.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        return NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
    }

    /// Text outside the glass, or two on one place.
    func faults() -> [String] {
        let layout = layout, probes = Probes.last.filter { $0.name == "text" }
        // What scrolls goes under the notice, which its scroll view cuts.
        return faults(probes.filter { $0.group == 0 }.map(\.frame), layout) + faults(probes.filter { $0.group == 1 }.map(\.frame), layout)
    }

    private func faults(_ texts: [CGRect], _ layout: SettingsLayout) -> [String] {
        var found: [String] = []
        for frame in texts {
            let inPanel = frame.minX >= layout.panel.minX - 0.5 && frame.maxX <= layout.panel.maxX + 0.5
            let inSide = !layout.isNarrow && frame.minX >= layout.edge - 0.5 && frame.maxX <= layout.edge + layout.side + 0.5
            if !inPanel && !inSide { found.append("\(frame) outside of \(layout.panel)") }
        }
        for (index, a) in texts.enumerated() {
            for b in texts[(index + 1)...] {
                let both = a.intersection(b)
                if both.width > 1, both.height > 1 { found.append("\(a) on \(b)") }
            }
        }
        return found
    }
}

@MainActor
final class SettingsTests: XCTestCase {
    private var rig: SettingsRig!

    override func setUp() async throws { rig = try SettingsRig() }
    override func tearDown() async throws { rig.close() }

    private func read(_ page: SettingsPage, _ item: String? = nil) {
        rig.model.show(page, item: item)
        rig.settle()
    }

    // MARK: Pictures and sizes

    /// Every page in both looks.
    func testPictures() throws {
        try rig.memories()
        try rig.rest()
        for dark in [true, false] {
            for page in SettingsPage.allCases {
                rig.shut()
                rig.model.opened = nil
                read(page, page == .memories ? "only-talk" : nil)
                if page == .usage {
                    rig.model.usage = [
                        UsageRow(id: "a", name: "Orchestrator", usage: SessionUsage(model: "claude-opus-5-5", effort: "medium", context: 123_456, written: 1_480_000)),
                        UsageRow(id: "b", name: "renderer", usage: nil),
                    ]
                }
                if page == .orchestrator {
                    rig.model.master = SessionUsage(model: "claude-opus-5-5", effort: "medium")
                    rig.app.awake = AwakeTests.shipped
                }
                for (name, size) in [("wide", CGSize(width: 900, height: 620)), ("small", CGSize(width: 440, height: 326))] {
                    rig.open(size, dark: dark)
                    let image = try rig.picture()
                    if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                        try Shots.write(image, "\(directory)/settings-\(page.rawValue)-\(name)-\(dark ? "dark" : "light").png")
                    }
                }
            }
            read(.memories)
            rig.model.edit(rig.model.memories.memories.first { $0.slug == "only-talk" }!.url)
            rig.model.type(rig.model.editor!.text + "More.\n")
            try rig.put(rig.project + "/memory/only-talk.md", SettingsRig.memory("only-talk", "Changed by an agent", "feedback", "Other words."))
            rig.model.save()
            XCTAssertNotNil(rig.model.editor?.theirs)
            rig.open(CGSize(width: 900, height: 620), dark: dark)
            let image = try rig.picture()
            if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                try Shots.write(image, "\(directory)/settings-conflict-\(dark ? "dark" : "light").png")
            }
            rig.model.discard()
            try rig.memories()
            read(.memories)
            rig.model.remove(rig.model.memories.memories[0])
            rig.open(CGSize(width: 900, height: 620), dark: dark)
            let notice = try rig.picture()
            if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                try Shots.write(notice, "\(directory)/settings-notice-\(dark ? "dark" : "light").png")
            }
            try rig.memories()
        }
    }

    /// No text leaves the glass and none lies on another, at any size.
    func testTheSizeMatrix() throws {
        try rig.memories()
        try rig.rest()
        let long = String(repeating: "supercalifragilistic-", count: 20)
        try rig.put(rig.project + "/memory/\(String(repeating: "l", count: 120)).md", SettingsRig.memory(long, String(repeating: "word ", count: 100), "reference", "[[\(long)]]"))
        var cells = 0
        for size in [CGSize(width: 440, height: 326), .init(width: 560, height: 800), .init(width: 719, height: 400), .init(width: 900, height: 620), .init(width: 1440, height: 900), .init(width: 5120, height: 1400)] {
            for scale in [0.8, 1, 1.5, 2] as [CGFloat] {
                for page in SettingsPage.allCases {
                    for editing in [false, true] where !editing || page == .memories {
                        rig.shut()
                        rig.model.closeEditor()
                        read(page, page == .memories ? "only-talk" : nil)
                        rig.model.notice = page == .skills ? .init(text: "teardown: off from the next start of a session on.", changes: [FileChange(url: rig.root, before: nil, after: nil)], tell: "x") : nil
                        if page == .usage {
                            rig.model.usage = [UsageRow(id: "a", name: long, usage: SessionUsage(model: "claude-opus-5-5", effort: "medium", context: 123_456, written: 1_480_000))]
                        }
                        if editing { rig.model.newMemory() }
                        if page == .orchestrator { rig.app.awake = AwakeTests.shipped }
                        rig.open(size, scale: scale)
                        XCTAssertEqual(rig.faults(), [], "\(page) \(size) \(scale) \(editing)")
                        cells += 1
                    }
                }
            }
        }
        XCTAssertEqual(cells, 6 * 4 * 8)
    }

    // MARK: Hostile contents

    func testHostileFilesAreShownOrSaidToBeSo() throws {
        let m = rig.project + "/memory/"
        try rig.put(m + "MEMORY.md", String(repeating: "- [x](", count: 5000))
        try rig.put(m + "empty.md", "")
        try rig.put(m + "huge.md", String(repeating: "x", count: SafeFiles.limit + 5))
        try rig.put(m + "long.md", SettingsRig.memory("long", "one line", "user", String(repeating: "word ", count: 100_000)))
        try rig.put(m + "lines.md", SettingsRig.memory("lines", "many lines", "user", String(repeating: "word\n", count: 100_000)))
        try rig.put(m + "evil.md", SettingsRig.memory("evil\u{202E}\u{1b}[31m", "a\u{200B}\u{0007}b", "user", "\u{1b}]0;x\u{7}text\u{202E}"))
        try Data([0xFF, 0x00, 0xFE]).write(to: rig.root.appendingPathComponent("home/" + m + "bytes.md"))
        for index in 0..<600 { try rig.put(m + "n\(index).md", SettingsRig.memory("n\(index)", "x", "user", "x")) }
        try rig.put(".claude/settings.json", "{\"hooks\": {\"a\": [[[")
        try rig.put(rig.project + "/1.jsonl", String(repeating: "{", count: 100_000))
        try rig.put(rig.project + "/2.jsonl", "{\"type\":\"user\",\"message\":{\"content\":\"\\u001b[31m\\u202e hello\"}}\n")
        for page in SettingsPage.allCases {
            let start = Date()
            read(page)
            rig.open(CGSize(width: 900, height: 620))
            XCTAssertEqual(rig.faults(), [], "\(page)")
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, "\(page)")
        }
        read(.memories)
        XCTAssertEqual(rig.model.memories.memories.count, 606)
        for slug in ["huge", "bytes", "empty", "long", "lines", "evil"] {
            let start = Date()
            rig.model.opened = rig.model.memories.memories.first { $0.slug == slug }?.id
            XCTAssertNotNil(rig.model.opened, slug)
            rig.model.query = slug
            rig.model.opened = slug + ".md"
            rig.open(CGSize(width: 900, height: 620))
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, slug)
        }
        for slug in ["huge", "bytes"] {
            rig.model.edit(rig.model.memories.memories.first { $0.slug == slug }!.url)
            XCTAssertNil(rig.model.editor, slug)
            XCTAssertNotNil(rig.model.notice)
        }
        read(.skills)
        XCTAssertNotNil(rig.model.extensions.problem)
        rig.model.setHooks(false)
        XCTAssertEqual(SafeFiles.read(rig.model.home.settings).text, "{\"hooks\": {\"a\": [[[")
    }

    func testAnEmptyHome() throws {
        for page in SettingsPage.allCases {
            read(page)
            rig.open(CGSize(width: 900, height: 620))
            XCTAssertEqual(rig.faults(), [])
        }
        XCTAssertEqual(ClaudeHome.names(in: rig.root.appendingPathComponent("home")), [], "looking writes nothing")
    }

    // MARK: Editing

    private func text(_ name: String) -> String? { SafeFiles.read(rig.root.appendingPathComponent("home/" + name)).text }

    func testAMemoryIsChangedAndTakenBack() throws {
        try rig.memories()
        let file = rig.project + "/memory/only-talk.md", before = text(file)!
        read(.memories)
        rig.model.activate("only-talk.md")
        XCTAssertEqual(rig.model.opened, "only-talk.md")
        XCTAssertFalse(rig.model.memories.memories.contains { $0.body.contains("sk-ant") })
        rig.model.edit(rig.model.memories.memories.first { $0.slug == "only-talk" }!.url)
        XCTAssertFalse(rig.model.editor!.text.contains("sk-ant"))
        rig.model.type(rig.model.editor!.text.replacingOccurrences(of: "one place", with: "a single place"))
        rig.model.save()
        rig.settle()
        XCTAssertEqual(text(file), before.replacingOccurrences(of: "one place", with: "a single place"))
        XCTAssertNil(rig.model.editor)
        rig.model.takeBack()
        XCTAssertEqual(text(file), before)
    }

    func testWhatIsWrittenIsKeptUntilItIsSavedOrDiscarded() throws {
        try rig.memories()
        read(.memories)
        let url = rig.model.memories.memories[0].url
        rig.model.edit(url)
        rig.model.type("unsaved")
        // The orchestrator leads elsewhere meanwhile.
        read(.sessions, "x")
        XCTAssertNil(rig.model.editor)
        read(.memories)
        rig.model.edit(url)
        XCTAssertEqual(rig.model.editor?.text, "unsaved")
        rig.model.save()
        XCTAssertNotNil(rig.model.editor?.problem, "no front matter is no memory")
        rig.model.discard()
        rig.model.edit(url)
        XCTAssertNotEqual(rig.model.editor?.text, "unsaved")
    }

    func testAChangeUnderneathIsShownAndNotOverwritten() throws {
        try rig.memories()
        let file = rig.project + "/memory/no-dashes.md"
        read(.memories)
        rig.model.edit(rig.model.memories.memories.first { $0.slug == "no-dashes" }!.url)
        rig.model.type(rig.model.editor!.text + "Mine.\n")
        let theirs = SettingsRig.memory("no-dashes", "Theirs", "feedback", "Theirs.")
        try rig.put(file, theirs)
        rig.model.save()
        XCTAssertEqual(text(file), theirs)
        XCTAssertEqual(rig.model.editor?.theirs, theirs)
        rig.model.save()
        XCTAssertEqual(text(file), theirs, "not at the second try either")
        rig.model.takeTheirs()
        XCTAssertEqual(rig.model.editor?.text, theirs)
        XCTAssertTrue(rig.model.editor!.mine!.contains("Mine."))
        rig.model.type(theirs + "Both.\n")
        rig.model.save()
        XCTAssertEqual(text(file), theirs + "Both.\n")
    }

    func testAMemoryIsMadeAndDeleted() throws {
        try rig.memories()
        read(.memories)
        let index = text(rig.project + "/memory/MEMORY.md")!
        rig.model.newMemory()
        rig.model.save()
        XCTAssertNotNil(rig.model.editor?.problem)
        rig.model.type(SettingsRig.memory("New one", "About", "user", "Body"))
        rig.model.save()
        rig.settle()
        XCTAssertEqual(rig.model.selected, "new-one.md")
        XCTAssertEqual(text(rig.project + "/memory/MEMORY.md"), index + "- [New one](new-one.md): About\n")
        rig.model.remove(rig.model.memories.memories.first { $0.slug == "new-one" }!)
        XCTAssertNil(text(rig.project + "/memory/new-one.md"))
        XCTAssertEqual(text(rig.project + "/memory/MEMORY.md"), index)
        // Also when one was elsewhere meanwhile.
        read(.usage)
        XCTAssertNil(rig.model.notice)
        rig.model.takeBack()
        XCTAssertNotNil(text(rig.project + "/memory/new-one.md"))
    }

    func testSwitchesWriteOneValue() throws {
        try rig.rest()
        read(.skills)
        let before = text(".claude/settings.json")!
        rig.model.setSkill(rig.model.extensions.skills.first { $0.name == "teardown" }!, true)
        rig.model.setPlugin(rig.model.extensions.plugins.first { $0.name == "vercel" }!, true)
        XCTAssertEqual(rig.model.extensions.skills.filter(\.isOn).count, 2)
        XCTAssertEqual(
            text(".claude/settings.json"),
            before.replacingOccurrences(of: "{\"teardown\": \"off\"}", with: "{}").replacingOccurrences(of: "official\": false", with: "official\": true"))
        rig.model.takeBack()
        rig.settle()
        XCTAssertFalse(rig.model.extensions.plugins.first { $0.name == "vercel" }!.isOn)
    }

    func testTheOrchestratorLeadsToAPageAndChangesNothing() throws {
        try rig.memories()
        try rig.rest()
        XCTAssertNil(SettingsPage.named("nonsense"))
        XCTAssertEqual(SettingsPage.named("Memory"), .memories)
        read(.memories, "Only-Talk")
        XCTAssertEqual(rig.model.opened, "only-talk.md")
        read(.memories, "launchd never starts")
        XCTAssertEqual(rig.model.query, "launchd never starts")
        read(.sessions, "Make the renderer faster")
        XCTAssertEqual(rig.model.opened, "1")
        XCTAssertNil(rig.model.editor)
        XCTAssertEqual(ClaudeHome.names(in: rig.root), ["home"], "nothing was written, so nothing was kept")
    }

    func testASessionGoesOnThroughTheOrchestrator() throws {
        try rig.rest()
        read(.sessions)
        XCTAssertEqual(rig.model.sessions.count, 3)
        rig.model.query = "atlas"
        rig.settle()
        XCTAssertEqual(rig.model.matches.count, 3)
        rig.model.goOn(rig.model.sessions.first { $0.id == "2" }!)
        XCTAssertEqual(rig.app.draft, "Go on with the session \"Find the race in the socket code\" (2). ")
    }

    // MARK: Keys and VoiceOver

    func testEverythingIsReachedByKeys() throws {
        try rig.memories()
        try rig.rest()
        read(.memories)
        rig.open(CGSize(width: 900, height: 620))
        _ = rig.press(125)
        XCTAssertEqual(rig.model.selected, "fork.md")
        _ = rig.press(125)
        _ = rig.press(36)
        XCTAssertEqual(rig.model.opened, "launchd.md")
        XCTAssertTrue(rig.press(14, "e", command: true))
        XCTAssertNotNil(rig.model.editor)
        rig.model.type(rig.model.editor!.text + "x")
        XCTAssertTrue(rig.press(1, "s", command: true))
        XCTAssertNil(rig.model.editor)
        rig.settle()
        XCTAssertTrue(rig.press(6, "z", command: true))
        XCTAssertEqual(rig.model.notice?.text, "Taken back.")
        XCTAssertTrue(rig.press(45, "n", command: true))
        XCTAssertEqual(rig.model.editor?.isNew, true)
        _ = rig.press(53)
        XCTAssertNil(rig.model.editor)
        rig.settle()
        XCTAssertTrue(rig.press(51, "\u{7f}", command: true))
        XCTAssertNil(text(rig.project + "/memory/launchd.md"))
        XCTAssertTrue(rig.press(6, "z", command: true))
        XCTAssertNotNil(text(rig.project + "/memory/launchd.md"))
        rig.model.query = "x"
        _ = rig.press(53)
        XCTAssertEqual(rig.model.query, "")
        for page in [SettingsPage.instructions, .skills, .usage, .sessions, .appearance, .orchestrator] {
            XCTAssertTrue(rig.press(30, "]", command: true))
            XCTAssertEqual(rig.model.page, page)
        }
        rig.settle()
        _ = rig.press(125)
        _ = rig.press(125)
        _ = rig.press(36)
        XCTAssertNotNil(rig.model.editor)
    }

    func testEverySwitchAndChoiceHasAKey() throws {
        try rig.memories()
        try rig.rest()
        let kept = (Preferences.defaults, Preferences.textScale)
        Preferences.defaults = UserDefaults(suiteName: "settings-look-\(UUID().uuidString)")!
        defer { Preferences.defaults = kept.0 }
        read(.appearance)
        rig.open(CGSize(width: 900, height: 620))
        _ = rig.press(125)
        XCTAssertEqual(rig.model.selected, "text")
        _ = rig.press(124)
        XCTAssertEqual(Preferences.textScale, 1.1)
        _ = rig.press(123)
        XCTAssertEqual(Preferences.textScale, 1)
        for look in SettingsModel.Look.allCases {
            _ = rig.press(125)
            XCTAssertEqual(rig.model.selected, look.rawValue)
            let before = rig.model.isOn(look)
            _ = rig.press(49)
            XCTAssertEqual(rig.model.isOn(look), !before, look.rawValue)
        }
        read(.memories)
        _ = rig.press(124)
        rig.settle()
        XCTAssertEqual(rig.model.memories.memories.map(\.slug), ["a"])
        read(.skills)
        XCTAssertEqual(rig.model.items.last, "hooks")
        rig.model.activate("hooks")
        XCTAssertFalse(rig.model.extensions.hooksRun)
        read(.orchestrator)
        // Running without permission questions is implied, never a setting.
        XCTAssertFalse(rig.model.items.contains("bypass"))
        read(.sessions)
        _ = rig.press(125)
        XCTAssertTrue(rig.press(36, "\r", command: true))
        XCTAssertTrue(rig.app.draft.hasPrefix("Go on with the session"))
    }

    /// A copy of a real home, never the home itself. `ORCHESTRATOR_RT_DESKTOP_HOME`
    /// is the copy and `ORCHESTRATOR_RT_SETTINGS_CWD` where its orchestrator is.
    func testACopyOfARealHome() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let cwd = environment["ORCHESTRATOR_RT_SETTINGS_CWD"], let copy = environment["ORCHESTRATOR_RT_DESKTOP_HOME"] else {
            throw XCTSkip("no copy")
        }
        var master = PictureTests.master
        master.cwd = cwd
        rig.app.store.show(phase: .live, rows: [], journal: [], master: master, masterState: .idle)
        let home = ClaudeHome.forThisRun(environment: environment, isTest: true, home: URL(fileURLWithPath: NSHomeDirectory()))
        XCTAssertEqual(home.home.path, copy)
        let model = SettingsModel(app: rig.app, home: home, files: SafeFiles(backups: rig.root, mayWrite: false))
        rig.use(model)
        for page in SettingsPage.allCases {
            let start = Date()
            model.show(page)
            rig.settle(4000)
            print("read \(page) in \(Date().timeIntervalSince(start)) s")
            rig.open(CGSize(width: 900, height: 620))
            XCTAssertEqual(rig.faults(), [], "\(page)")
        }
        print("memories \(model.memories.memories.count), folders \(model.memoryFolders.count), faults \(model.memories.memories.flatMap(\.faults))")
        print("skills \(model.extensions.skills.count), plugins \(model.extensions.plugins.count), hooks \(model.extensions.hooks.count), sessions \(model.sessions.count)")
        XCTAssertNil(model.extensions.problem)
        model.show(.sessions)
        rig.settle(4000)
        let start = Date()
        model.query = "orchestrator"
        rig.settle(10_000)
        print("found \(model.matches.count) in \(Date().timeIntervalSince(start)) s")
        // A switch there and back leaves the settings as they were.
        for plugin in model.extensions.plugins {
            let there = try JSONText(XCTUnwrap(home.changingSettings(["enabledPlugins", plugin.id], to: !plugin.isOn).text))
            XCTAssertEqual(try there.setting(["enabledPlugins", plugin.id], to: plugin.isOn), SafeFiles.read(home.settings).text)
        }
    }

    /// The window itself, in hidden runs only: nothing may come to the screen.
    func testTheWindowInAHiddenRun() throws {
        guard TestRun.isHidden else { throw XCTSkip("only hidden") }
        XCTAssertTrue(rig.app.showSettings(page: "memories"))
        XCTAssertFalse(rig.app.showSettings(page: "nonsense"))
        let window = try XCTUnwrap(NSApplication.shared.windows.first { $0 is SettingsPanelWindow } as? SettingsPanelWindow)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.settings?.page, .memories)
        XCTAssertEqual(window.settings?.home.home.path, "/nonexistent")
        XCTAssertFalse(window.settings!.files.mayWrite)
        XCTAssertTrue(rig.app.showSettings(page: "usage"))
        XCTAssertEqual(window.settings?.page, .usage)
        SettingsWindow.leave()
    }
}
