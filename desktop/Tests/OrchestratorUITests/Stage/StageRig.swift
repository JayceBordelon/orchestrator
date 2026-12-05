import AppKit
import OrchestratorTestSupport
import SwiftUI
import WebKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A small project on disk, the same for every test that needs one.
enum StageFixture {
    static let files: [String: String] = [
        "README.md": "# checkout-web\n\nA small shop, for tests.\n",
        "package.json": "{\n  \"name\": \"checkout-web\",\n  \"version\": \"1.0.0\"\n}\n",
        "tsconfig.json": "{\n  \"compilerOptions\": { \"strict\": true }\n}\n",
        "src/cart.ts": """
            import { Item } from "./types";

            // The sum of what is in the cart, before tax.
            export function subtotal(items: Item[]) {
              let sum = 0;
              for (const it of items) sum += it.price * it.qty;
              return sum;
            }

            export function total(items: Item[]) {
              return subtotal(items);
            }

            """,
        "src/types.ts": "export type Item = { name: string; price: number; qty: number };\n",
        "src/format.ts": "export const money = (n: number) => `$${n.toFixed(2)}`;\n",
        "src/api/checkout.ts": """
            import { total } from "../cart";

            export async function checkout(cart) {
              const amount = total(cart.items);
              return fetch("/pay", { method: "POST", body: JSON.stringify({ amount }) });
            }

            """,
        "tests/cart.test.ts": "import { total } from \"../src/cart\";\n\ntest(\"total\", () => expect(total([])).toBe(0));\n",
    ]

    /// Makes the project in a new folder and gives its root.
    static func make(_ extra: [String: String] = [:]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stage-\(UUID().uuidString.prefix(8))/checkout-web").standardizedFileURL
        for (name, text) in files.merging(extra, uniquingKeysWith: { $1 }) {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        // By the name the system itself gives it, as a project has it.
        return URL(fileURLWithPath: PathKey.canonical(root.path))
    }
}

/// The whole window on a project, in a window nobody sees: the real views, the real
/// page. Pictures put what the web view draws into what AppKit draws.
@MainActor
final class StageRig {
    let model: AppModel
    let story: Story
    let window: NSWindow
    let view: NSView
    var bench: Workbench { site?.bench ?? model.workbench! }
    /// Set where the window is an agent's: the windows it came from, and its site.
    let agents: AgentWindows?
    let site: AgentSite?

    /// With `agent` the window is that agent's own, on the project as its directory:
    /// the pane id of one of `rows`.
    init(_ story: Story, project: URL, size: NSSize = NSSize(width: 1440, height: 900), dark: Bool = false, scale: CGFloat = 1, rows: [AgentRow] = [],
         conversation: Conversation = Conversation(), state: AgentState = .idle, page: Bool = true, visible: Bool = false, agent: String? = nil) {
        self.story = story
        Probes.on = true
        Probes.last = []
        Stage.Motion.still = !page
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        model = AppModel(store: store, pool: pool, defaults: UserDefaults(suiteName: "stage-\(UUID().uuidString)")!, messages: PictureTests.messages())
        store.show(phase: .live, rows: rows, journal: CrewShotsTests.journal, master: PictureTests.master, masterState: state)
        model.feed.show(conversation)
        let bridge = page ? EditorBridge() : nil
        // Also for the window in front: in a test process WebKit does not come to know
        // that its window is seen, and would draw nothing.
        if let bridge {
            let selector = Selector(("_setWindowOcclusionDetectionEnabled:"))
            if let method = class_getInstanceMethod(WKWebView.self, selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method_getImplementation(method), to: Setter.self)(bridge.view, selector, false)
            }
        }
        var madeAgents: AgentWindows?
        var madeSite: AgentSite?
        if let agent {
            var rows = rows
            if let index = rows.firstIndex(where: { $0.id == agent }) { rows[index].cwd = project.path }
            let shown = rows
            let made = AgentWindows(parts: AgentWindowParts(
                makeBridge: { bridge }, makeWindow: { _, _ in nil }, rows: { shown },
                defaults: UserDefaults(suiteName: "stage-agents-\(UUID().uuidString)")!))
            made.show(agent)
            madeAgents = made
            madeSite = made.site(pane: agent)
        } else {
            model.openProject(project, bridge: bridge)
        }
        // A page made later, when the editor renews its own, is taken as seen too.
        (madeSite?.bench ?? model.workbench)?.makeBridge = {
            let made = EditorBridge()
            let selector = Selector(("_setWindowOcclusionDetectionEnabled:"))
            if let method = class_getInstanceMethod(WKWebView.self, selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method_getImplementation(method), to: Setter.self)(made.view, selector, false)
            }
            return made
        }
        agents = madeAgents
        site = madeSite
        if let madeSite {
            view = NSHostingView(rootView: AgentWindowView(site: madeSite, scale: scale))
        } else {
            view = NSHostingView(rootView: MainView(model: model, now: CrewShotsTests.now, scale: scale))
        }
        view.frame = NSRect(origin: .zero, size: size)
        // In front on the display only for the runs that measure frames as they are seen,
        // and only while nobody is at the Mac. Otherwise where nobody sees it.
        var origin = NSPoint(x: -30_000, y: -30_000)
        if visible, let screen = NSScreen.main {
            origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
        }
        window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: visible ? [.titled] : [.borderless], backing: .buffered, defer: false)
        window.title = "TEST of Orchestrator. It closes by itself, and at once when you touch the Mac."
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.appearance = window.appearance
        window.contentView = view
        window.ignoresMouseEvents = true
        if visible {
            NSApplication.shared.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
        } else if page {
            window.orderBack(nil)
        }
        turn()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        model.pool.closeAll()
    }

    func resize(_ size: CGSize) {
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        turn(0.004)
        turn(0.004)
    }

    func turn(_ seconds: Double = 0.05) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutSubtreeIfNeeded()
    }

    func ready(file: StaticString = #filePath, line: UInt = #line) {
        story.wait(for: "the editor page to be ready", seconds: 30, file: file, line: line) { self.bench.editor == .ready }
    }

    /// Opens a file of the project by its path from the root and waits until the page has it.
    func open(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let path = bench.project.root.appendingPathComponent(name).path
        bench.open(path, focus: false)
        story.wait(for: "\(name) to be in its tab as text or as a word", seconds: 15, file: file, line: line) {
            self.bench.tabs.first { $0.id == path }?.body != .loading
        }
        turn(0.25)
    }

    func ask(_ command: EditorCommand, file: StaticString = #filePath, line: UInt = #line) -> EditorReply {
        var reply: EditorReply?
        bench.bridge?.tell(command) { reply = $0 }
        story.wait(for: "the page's answer to \(command.name)", seconds: 15, file: file, line: line) { reply != nil }
        return reply ?? EditorReply([:])
    }

    /// Runs a script in the page, as a person's hand would act on it.
    @discardableResult
    func script(_ source: String) -> Any? {
        var done = false
        var value: Any?
        bench.bridge?.view.evaluateJavaScript(source) { result, _ in
            value = result
            done = true
        }
        story.wait(for: "a script in the page", seconds: 10) { done }
        return value
    }

    var probes: [ProbeFrame] { Probes.last }
    func frames(_ name: String) -> [CGRect] { probes.filter { $0.name == name }.map(\.frame) }

    /// The window as it is seen: what AppKit draws, with the page's own picture in its place.
    func picture() -> NSBitmapImageRep {
        turn()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.appearance?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: image) }
        guard let web = bench.bridge?.view, web.window != nil, web.alphaValue > 0, !web.isHiddenOrHasHiddenAncestor else { return image }
        var shown = true
        var ancestor: NSView? = web.superview
        while let current = ancestor {
            if current.alphaValue < 0.5 { shown = false }
            ancestor = current.superview
        }
        guard shown else { return image }
        // The page as far as it has faded in, and the picture of its look before over it
        // while that fades.
        let fraction = web.alphaValue, cover = bench.bridge?.cover
        var snap: NSImage?
        var done = false
        web.takeSnapshot(with: nil) { found, _ in
            snap = found
            done = true
        }
        story.wait(for: "the page's picture", seconds: 10) { done }
        guard let snap, let context = NSGraphicsContext(bitmapImageRep: image) else { return image }
        let frame = web.convert(web.bounds, to: view)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // The bitmap's origin is at its foot.
        let rect = view.isFlipped ? NSRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame
        snap.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction)
        if let cover, let old = cover.image { old.draw(in: rect, from: .zero, operation: .sourceOver, fraction: cover.alphaValue) }
        NSGraphicsContext.restoreGraphicsState()
        return image
    }

    func keep(_ name: String) throws {
        let image = picture()
        guard let folder = Story.runFolder?.appendingPathComponent("pictures") else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Shots.write(image, folder.appendingPathComponent("\(name).png").path)
        story.note("picture kept: pictures/\(name).png")
    }
}
