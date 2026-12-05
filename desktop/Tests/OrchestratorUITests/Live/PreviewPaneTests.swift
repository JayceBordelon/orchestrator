import AppKit
import Combine
import OrchestratorTestSupport
import SwiftUI
import WebKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The Preview pane with a real web view in a window nobody sees: a static app shown,
/// a change that goes to its page, the outline of what a write changed, an error of the
/// page in plain words, and pictures of every state, light and dark.
@MainActor
final class PreviewPaneTests: XCTestCase {
    func app() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orch-live-pane-\(UUID().uuidString.prefix(6))/shop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PreviewRig.index.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try PreviewRig.about.write(to: folder.appendingPathComponent("about.html"), atomically: true, encoding: .utf8)
        try "body { margin: 0 }\n".write(to: folder.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)
        return folder
    }

    func change(_ folder: URL, _ name: String) -> AgentChange {
        AgentChange(path: folder.appendingPathComponent(name).path, kind: .wrote, agent: "builder", pane: "p1")
    }

    func testAStaticAppIsShownAndAChangeGoesToThePageItRenders() throws {
        let story = Story()
        let folder = try app()
        story.given("a static app with index.html and about.html, its Preview pane open")
        let rig = PreviewRig(story, folder: folder)
        defer { rig.close() }
        rig.waitForPage()
        let text = rig.state()["text"] as? String ?? ""
        story.expect(text.hasPrefix("Fresh bread") && text.hasSuffix("Add to cart"), "the page shows index.html", actual: text)
        story.expect(rig.session.current ?? "", "/", "the page said where it is")
        story.when("the agent writes about.html")
        try PreviewRig.about.replacingOccurrences(of: "Our story", with: "Our new story").write(to: folder.appendingPathComponent("about.html"), atomically: true, encoding: .utf8)
        let route = rig.session.take(change(folder, "about.html"))
        story.expect(route, .path("/about.html"), "about.html is its own page")
        story.expect(rig.session.front, 1, "the preview asks to come forward")
        story.wait(for: "the preview to show about.html", seconds: 10) { rig.session.current == "/about.html" }
        story.expect((rig.state()["text"] as? String ?? "").contains("Our new story"), "it shows the new text")
        story.when("the agent writes the README, which no page shows")
        try "x".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        story.expect(rig.session.take(change(folder, "README.md")), .none, "not the preview's")
        story.expect(rig.session.front, 1, "the preview does not ask to come forward for it")
    }

    func testWhatAWriteChangesIsOutlinedSoftlyAndThePageIsNeverBlocked() throws {
        let story = Story()
        let folder = try app()
        let rig = PreviewRig(story, folder: folder)
        defer { rig.close() }
        rig.waitForPage()
        story.given("the page is shown and nothing is marked")
        story.expect(rig.state()["marks"] as? Int ?? -1, 0, "no mark before a write")
        story.when("the page changes on its own, with no write of an agent")
        rig.script("document.querySelector('h1').textContent = 'Fresh bread!'")
        rig.run(0.3)
        story.expect(rig.state()["marks"] as? Int ?? -1, 0, "a change nobody wrote is not marked")
        story.when("an agent's write asks for the mark (as the session does for a file the page shows) and the page changes in the next moment, as hot reload does")
        var marked: [(Double, Int)] = []
        rig.bridge.onMarked = { marked.append(($0, $1)) }
        rig.bridge.mark(dark: rig.dark)
        rig.run(0.1)
        let wrote = Date().timeIntervalSince1970
        rig.script("document.querySelector('.price').textContent = '$4.50'; document.querySelector('.card').classList.add('sale')")
        story.wait(for: "the page to outline what changed", seconds: 5) { !marked.isEmpty }
        let delay = ((marked.first?.0 ?? wrote) - wrote) * 1000
        story.note("the mark came \(Int(delay)) ms after the page changed")
        Budgets.record("live-mark-after-dom-change-ms", max(delay, 0), budget: 100, unit: "ms")
        story.expect((marked.first?.1 ?? 0) >= 1, "at least one element is outlined", actual: "\(marked)")
        story.expect((marked.first?.1 ?? 99) <= Live.Mark.most, "at most \(Live.Mark.most) outlines")
        let marks = rig.state()["marks"] as? Int ?? 0
        story.expect(marks >= 1, "the outline is in the page now", actual: "\(marks)")
        rig.picture("live-mark-\(rig.dark ? "dark" : "light")")
        story.then("the outline takes no click: the button under it still works")
        let clicked = rig.script("const b = document.querySelector('button'); const r = b.getBoundingClientRect(); const hit = document.elementFromPoint(r.left + 4, r.top + 4); hit === b || b.contains(hit)") as? Bool
        story.expect(clicked ?? false, true, "the element under the mark is what a click reaches")
        story.then("and it fades away")
        rig.run(Live.Mark.hold + Live.Mark.fade + 0.3)
        story.expect(rig.state()["marks"] as? Int ?? -1, 0, "no mark stays")
    }

    func testAnErrorOfThePageIsSaidInPlainWordsAndALoadClearsIt() throws {
        let story = Story()
        let folder = try app()
        let rig = PreviewRig(story, folder: folder)
        defer { rig.close() }
        rig.waitForPage()
        story.when("the page throws")
        // From a script of the page itself: one the app runs from outside would only say "Script error."
        rig.script("const s = document.createElement('script'); s.textContent = 'setTimeout(() => { const cart = {}; cart.items.push(1) }, 0)'; document.body.appendChild(s)")
        story.wait(for: "the pane to hear it", seconds: 5) { !rig.session.problems.isEmpty }
        let problem = rig.session.problems.first
        story.expect(problem?.source, .page, "an error of the page")
        story.expect(problem?.title.hasPrefix("undefined is not an object") ?? false, "the title is the message without its type's name", actual: problem?.title ?? "")
        story.expect(problem?.title.hasSuffix("(TypeError)") ?? false, "the kind of error comes after", actual: problem?.title ?? "")
        story.when("the agent's next write reloads the page")
        rig.session.take(change(folder, "index.html"))
        rig.run(0.5)
        story.expect(rig.session.problems, [], "what the old page said is over")
    }

    func testThePageSaysItsErrorWithTheFileOfTheApp() {
        let problem = PreviewBridge.problem(
            message: "Uncaught ReferenceError: total is not defined", file: "http://127.0.0.1:5173/src/Cart.tsx?t=1712", line: 14,
            stack: "Cart@http://127.0.0.1:5173/src/Cart.tsx?t=1712:14:9\nrenderWithHooks@http://127.0.0.1:5173/node_modules/.vite/deps/react-dom.js:1:1", base: nil,
            console: false)
        XCTAssertEqual(problem.title, "total is not defined in src/Cart.tsx, line 14")
        XCTAssertEqual(problem.file, "src/Cart.tsx")
        let logged = PreviewBridge.problem(message: "Each child in a list should have a unique \"key\" prop.", file: nil, line: nil, stack: nil, base: nil, console: true)
        XCTAssertEqual(logged.title, "The page logged: Each child in a list should have a unique \"key\" prop.")
    }

    func testPicturesOfEveryStateLightAndDark() throws {
        let story = Story()
        for dark in [false, true] {
            let folder = try app()
            let look = dark ? "dark" : "light"
            story.given("the pane in a \(look) window")
            let rig = PreviewRig(story, folder: folder, dark: dark)
            defer { rig.close() }
            rig.waitForPage()
            rig.picture("live-1-running-\(look)")
            story.when("the phone width is chosen")
            rig.device(.phone)
            rig.picture("live-2-phone-\(look)")
            rig.device(.full)
            story.when("the build fails")
            rig.session.pageSaid(LiveProblem(source: .page, title: "cart.items is undefined in src/Cart.tsx, line 14", detail: "TypeError: cart.items is undefined\n    at Cart (src/Cart.tsx:14:9)", file: "src/Cart.tsx", line: 14))
            rig.run(0.4)
            rig.picture("live-3-problem-\(look)")
            story.when("the dev server is starting, then failed, then the folder has no frontend")
            rig.session.tail = ["  VITE v6.0.3  ready in 312 ms"]
            for (name, phase) in [
                ("4-starting", LiveSession.Phase.starting), ("5-installing", .installing), ("6-restarting", .restarting(attempt: 2, seconds: 2)),
                ("7-failed", .failed("The dev server keeps stopping: Can't find ./Buton, imported in src/App.tsx")),
                ("8-nothing", .nothing("api has no frontend to preview.")),
            ] {
                rig.session.phase = phase
                rig.run(0.3)
                rig.picture("live-\(name)-\(look)")
            }
        }
    }
}

/// The pane in a window nobody sees, with the session of a static app.
@MainActor
final class PreviewRig {
    let story: Story
    let window: NSWindow
    let session: LiveSession
    let dark: Bool
    let host: NSHostingView<AnyView>
    let bridge: PreviewBridge
    private var server: ChildProcess?

    static let index = """
        <!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="style.css"><title>Shop</title>
        <style>
        body { font: 15px -apple-system, system-ui; color: #1d2a2b; background: #fbfaf7; }
        main { max-width: 640px; margin: 64px auto; padding: 0 24px; }
        .card { border-radius: 14px; background: white; padding: 24px; box-shadow: 0 1px 2px #0001, 0 8px 24px #0000000d; }
        .price { color: #0a6a5d; font-weight: 600; }
        button { margin-top: 16px; border: 0; border-radius: 9px; background: #0a6a5d; color: white; padding: 9px 16px; font: inherit; }
        </style></head>
        <body><main><div class="card"><h1>Fresh bread</h1><p>Daily loaves, <span class="price">warm</span> from the oven.</p>
        <button onclick="this.textContent='Added'">Add to cart</button></div></main></body></html>
        """
    static let about = "<!doctype html><html><head><meta charset=\"utf-8\"><title>About</title></head><body><main><h1>Our story</h1></main></body></html>"

    init(_ story: Story, folder: URL, size: NSSize = NSSize(width: 900, height: 640), dark: Bool = false) {
        self.story = story
        self.dark = dark
        session = LiveSession(agent: "builder", folder: folder, logFolder: folder.appendingPathComponent(".logs")) { ProcessInfo.processInfo.environment }
        // The app over HTTP, as a dev server serves it (a file page hides what its scripts throw).
        let port = FreePort.pick() ?? 0
        let command = DevCommand(
            executable: "/usr/bin/env", arguments: ["python3", "-m", "http.server", "\(port)", "--bind", "127.0.0.1"],
            environment: ProcessInfo.processInfo.environment, directory: folder, url: URL(string: "http://127.0.0.1:\(port)/")!)
        server = try? ChildProcess.start(command, onOutput: { _ in }, onExit: { _ in }).get()
        let began = Date()
        while !FreePort.answers(port), Date().timeIntervalSince(began) < 10 { usleep(50_000) }
        _ = session.prepare()
        session.phase = .running(command.url)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let session = session
        bridge = PreviewBridge()
        host = NSHostingView(rootView: AnyView(PreviewPane(session: session, bridge: bridge)))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        EditorBridge.takeAsSeen(bridge.view)
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        run(0.2)
    }


    func device(_ value: Live.Device) {
        bridge.device = value
        run(0.4)
    }

    func close() {
        session.stop()
        server?.stop(grace: 0.5)
        window.orderOut(nil)
        window.contentView = nil
    }

    func run(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func waitForPage() {
        story.wait(for: "the page to be shown", seconds: 20) { self.bridge.hasPage }
        run(0.3)
    }

    @discardableResult
    func script(_ source: String) -> Any? {
        var done = false
        var value: Any?
        bridge.view.evaluateJavaScript(source) { result, _ in
            value = result
            done = true
        }
        story.wait(for: "a script in the page", seconds: 10) { done }
        return value
    }

    func state() -> [String: Any] {
        var found: [String: Any]?
        bridge.state { found = $0 }
        story.wait(for: "the page's state", seconds: 10) { found != nil }
        return found ?? [:]
    }

    /// The pane drawn in process: SwiftUI's drawing, with the page's own picture where
    /// the page shows through (the ground there), so what lies over the page stays over it.
    func picture(_ name: String) {
        run(0.2)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.appearance = window.appearance
        window.appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: image) }
        let web = bridge.view
        if web.window != nil, bridge.hasPage, bridge.failure == nil, session.url != nil {
            var snap: NSImage?
            var done = false
            web.takeSnapshot(with: nil) { found, _ in
                snap = found
                done = true
            }
            story.wait(for: "the page's picture", seconds: 10) { done }
            if let snap, let tiff = snap.tiffRepresentation, let folder = Story.runFolder?.appendingPathComponent("pictures/raw") {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
                story.note("web frame \(web.frame) in \(web.superview?.frame ?? .zero) alpha \(web.alphaValue) hidden \(web.isHiddenOrHasHiddenAncestor)")
            }
            if let snap, let page = snap.cgImage(forProposedRect: nil, context: nil, hints: nil).map({ NSBitmapImageRep(cgImage: $0) }) {
                let frame = web.convert(web.bounds, to: host)
                let scaleX = CGFloat(image.pixelsWide) / host.bounds.width, scaleY = CGFloat(image.pixelsHigh) / host.bounds.height
                let left = Int(frame.minX * scaleX), top = Int((host.isFlipped ? frame.minY : host.bounds.height - frame.maxY) * scaleY)
                let width = Int(frame.width * scaleX), height = Int(frame.height * scaleY)
                // The ground as this drawing has it, read where nothing lies over the page.
                let corner = image.colorAt(x: left + 6, y: top + 12)?.usingColorSpace(.sRGB)
                let ground = corner.map { (Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? Self.groundRGB(dark: dark)
                for y in 0..<height {
                    for x in 0..<width {
                        let px = left + x, py = top + y
                        guard px < image.pixelsWide, py < image.pixelsHigh, let under = image.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                        let r = Int(under.redComponent * 255), g = Int(under.greenComponent * 255), b = Int(under.blueComponent * 255)
                        guard abs(r - ground.0) <= 3, abs(g - ground.1) <= 3, abs(b - ground.2) <= 3 else { continue }
                        let sx = x * page.pixelsWide / max(width, 1), sy = y * page.pixelsHigh / max(height, 1)
                        if let color = page.colorAt(x: sx, y: sy) { image.setColor(color, atX: px, y: py) }
                    }
                }
            }
        }
        guard let folder = Story.runFolder?.appendingPathComponent("pictures") else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let png = image.representation(using: .png, properties: [:]) { try? png.write(to: folder.appendingPathComponent("\(name).png")) }
        story.note("picture \(name).png")
    }

    static func groundRGB(dark: Bool) -> (Int, Int, Int) {
        let hex = Stage.ink(dark: dark).ground
        return (Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
    }
}

