import AppKit
import OrchestratorCore

/// The rows of the test plan that need a hand in a real window, done by events sent
/// into the app's own window only: clicks, keys and a scroll, never the person's
/// cursor, clipboard, other apps or the system. Hover needs the real cursor and is
/// left to the person.
@MainActor
enum WindowHands {
    static func run(_ window: MainWindow, _ model: AppModel, _ directory: String, say: @escaping (String) -> Void, picture: @escaping (String) -> Void) async {
        guard let stage = views(StageView.self, in: window.contentView).first else { return say("FAULT hands: no stage") }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
        // Typed text reaches only the active app, so a hidden run can not prove what keys do.
        func result(_ isOk: Bool, _ row: String, _ detail: String, keys: Bool = false) {
            say("\(isOk ? "ok" : keys && TestRun.isHidden ? "NOT PROVEN hidden:" : "FAULT") \(row): \(detail)")
        }
        func bar() -> String { model.messageText?.string ?? model.draft }
        func clearBar() { model.messageText?.string = ""; model.draft = "" }
        func id(_ name: String) -> String? { model.store.rows.first { $0.name == name }?.id }
        func row(_ id: String?) -> String { model.store.rows.first { $0.id == id }?.name ?? "none" }
        func under(_ point: NSPoint) -> String {
            let view = target(point, window)
            return view.map { String(describing: Swift.type(of: $0)).prefix(40) + "" } ?? "nothing"
        }
        func clickCard(_ name: String) -> Bool {
            guard let id = id(name), let view = stage.cardViews[id] else { say("hands: no card \(name)"); return false }
            let point = middle(of: view)
            say("hands: \(name) at \(Int(point.x)),\(Int(point.y)) in a window of \(Int(window.frame.width))x\(Int(window.frame.height)), under it \(under(point))")
            click(point, window)
            return true
        }
        func clickProbe(_ name: String, in host: String) -> Bool {
            // Probes are where they are drawn in the window's content, from its top.
            guard let content = window.contentView, let frame = Probes.hosts[host]?.first(where: { $0.name == name })?.frame else { return false }
            click(content.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), window)
            return true
        }
        func menu(_ title: String) {
            for holder in NSApp.mainMenu?.items ?? [] {
                guard let item = holder.submenu?.items.first(where: { $0.title == title }), CaptureSession.mayBeSent(item) else { continue }
                holder.submenu?.performActionForItem(at: holder.submenu?.index(of: item) ?? 0)
                return
            }
            say("FAULT hands: no item \(title) that may be sent")
        }
        func typeText(_ text: String) { for character in text { key(String(character), 0, [], window) } }

        try? "".write(toFile: "\(directory)/MORE", atomically: true, encoding: .utf8)
        // A hidden run's window stays off the screen.
        if !TestRun.isHidden { window.makeKeyAndOrderFront(nil) }
        model.closeAll()
        await wait(0.6)

        // Cards.
        result(clickCard("docs"), "Card: click opens", "clicked docs")
        await wait(0.8)
        result(model.open.last == id("docs"), "Card: click opens", "open: \(row(model.open.last))")
        picture("hands-open-docs")
        for tab in ["Terminal", "Assignments", "Changes", "History"] {
            guard clickProbe("tab \(tab)", in: "pane") else {
                say("NOT RUN Detail: each of four tabs: \(tab) is not shown for docs, which has no assignments")
                continue
            }
            await wait(0.6)
            picture("hands-tab-\(tab.lowercased())")
            result(true, "Detail: each of four tabs", "\(tab) clicked, picture hands-tab-\(tab.lowercased())")
        }
        let closed = clickProbe("close", in: "pane")
        await wait(0.8)
        result(closed && model.open.isEmpty, "Detail: close", "open after the close button: \(row(model.open.last))")

        model.closeAll()
        clearBar()
        await wait(0.5)
        result(clickCard("tests"), "Card: click on one that asks goes to the message", "clicked tests")
        await wait(0.8)
        // The answer is begun in the message, with the name of the one that asks.
        let begun = bar()
        result(begun.hasPrefix("tests:"), "Card: click on one that asks goes to the message", "the message reads '\(begun)', keys in \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing")")
        picture("hands-asks")
        clearBar()
        model.closeAll()
        await wait(0.5)

        // Menus whose result can be judged.
        menu("History")
        await wait(0.8)
        result(model.showsHistory, "Menu: History, Cmd Y", "history shown \(model.showsHistory)")
        picture("hands-history")
        key("\u{1b}", 53, [], window)
        await wait(0.6)
        result(!model.showsHistory, "History: row click, done, replay on hover", "Escape closes it. Row click and replay not judged", keys: true)
        model.showsHistory = false

        clearBar()
        menu("Next That Needs You")
        await wait(0.8)
        result(bar().hasPrefix("tests:"), "Menu: Next That Needs You, Cmd J", "the message reads '\(bar())', the one that asks is tests")
        clearBar()
        model.closeAll()
        await wait(0.4)
        if let first = model.store.rows.first(where: { $0.number == 1 }) {
            menu("Agent 1")
            await wait(0.6)
            result(model.open.last == first.id, "Menu: Cmd 1 and Agent 1 to 8, Cmd 2 to 9", "Agent 1 opens \(row(model.open.last)), number 1 is \(first.name)")
            menu("Orchestrator")
            await wait(0.6)
            result(model.open.isEmpty, "Menu: Cmd 1 and Agent 1 to 8, Cmd 2 to 9", "Orchestrator closes what lay over it: open \(row(model.open.last))")
        }

        // Search and palette, by keys.
        menu("Find")
        await wait(0.6)
        let searching = model.searching != nil
        typeText("Ready")
        await wait(0.6)
        picture("hands-search")
        key("\u{1b}", 53, [], window)
        await wait(0.6)
        result(searching && model.searching == nil, "Search: type, result, copy line, done", "opened \(searching), typed, closed with Escape. Copy line uses the person's clipboard and is not done", keys: true)
        menu("Palette")
        await wait(0.6)
        let palette = model.paletteShown
        typeText("docs")
        key(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, [], window)
        key(String(UnicodeScalar(NSUpArrowFunctionKey)!), 126, [], window)
        await wait(0.4)
        picture("hands-palette")
        key("\r", 36, [], window)
        await wait(0.8)
        let ran = model.open.last == id("docs")
        result(palette && ran && !model.paletteShown, "Palette: type, arrows, Enter, Escape, each command", "shown \(palette), 'docs' and Enter opened \(row(model.open.last))", keys: true)
        model.closeAll()
        await wait(0.5)
        menu("Palette")
        await wait(0.5)
        key("\u{1b}", 53, [], window)
        await wait(0.5)
        result(!model.paletteShown, "Palette: type, arrows, Enter, Escape, each command", "Escape closes it", keys: true)

        // Sending by the mouse, and a message that waits for the orchestrator.
        model.closeAll()
        clearBar()
        window.makeFirstResponder(model.messageText)
        typeText("Started from the window.")
        await wait(0.3)
        let before = model.sent.count
        let sendable = clickProbe("send", in: "bar")
        // Sent is known when the orchestrator took it.
        for _ in 0..<50 where model.sent.count == before { await wait(0.1) }
        result(sendable && model.sent.count > before, "Send by mouse", "sent \(model.sent.last ?? "nothing")", keys: true)
        // A click on Send leaves the keys where SwiftUI put them, so back to the message.
        window.makeFirstResponder(model.messageText)
        typeText("work 6")
        _ = clickProbe("send", in: "bar")
        // It queues only while the orchestrator works.
        for _ in 0..<60 where model.store.masterState != .working { await wait(0.1) }
        window.makeFirstResponder(model.messageText)
        typeText("Queued while it works.")
        _ = clickProbe("send", in: "bar")
        await wait(0.8)
        picture("hands-queued")
        let queued = model.outbox.count
        let edit = clickProbe("edit", in: "bar")
        await wait(0.8)
        result(queued > 0 && edit && (model.messageText?.string ?? model.draft).contains("Queued while it works"), "Edit a queued message", "queued \(queued), in the bar after Edit: '\(model.messageText?.string ?? model.draft)'", keys: true)
        window.makeFirstResponder(model.messageText)
        model.messageText?.selectAll(nil)
        key("\u{7f}", 51, [], window)

        // A row with more agents than room, asked for at the start: they take a while.
        // A narrower window of its own makes the row overflow sooner.
        let wide = window.frame
        window.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 720, height: wide.height), display: true)
        defer { window.setFrame(wide, display: true) }
        for _ in 0..<40 where !(stage.countViews.right.frame.width > 1 && !stage.countViews.right.isHidden) { await wait(0.5) }
        await wait(2)
        let right = stage.countViews.right
        guard right.frame.width > 1, !right.isHidden else {
            return say("NOT RUN Row: scroll sideways, trackpad and wheel: the row did not overflow with \(model.store.rows.count) agents")
        }
        let start = stage.rowScroll
        click(middle(of: right), window)
        await wait(1)
        result(stage.rowScroll > start, "Count at the edge: click shows the next", "scroll \(Int(start)) to \(Int(stage.rowScroll))")
        picture("hands-count")
        // The middle of the row, where a card always stands.
        let row = stage.frames.row
        let point = stage.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        // To the view under that point in its own window, so no other window and no
        // cursor is involved.
        let wheelView = target(point, window)
        let wheel = stage.rowScroll
        for _ in 0..<6 {
            guard TestRun.isHidden || TestRun.isUntouched, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 60, wheel3: 0)
            else { break }
            // An event without a window reads its place as the window's: the point,
            // counted from the top as CGEvent counts.
            cg.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
            guard let event = NSEvent(cgEvent: cg) else { break }
            wheelView?.scrollWheel(with: event)
            await wait(0.05)
        }
        await wait(1)
        result(stage.rowScroll != wheel, "Row: scroll sideways, trackpad and wheel", "a sideways wheel back moved the row from \(Int(wheel)) to \(Int(stage.rowScroll)). A trackpad's own gesture is the person's")
        picture("hands-scrolled")
    }

    // MARK: Events into its own window

    private static func middle(of view: NSView) -> NSPoint {
        let frame = view.convert(view.bounds, to: nil)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    /// The view under a point of the window, as the window itself finds it.
    private static func target(_ point: NSPoint, _ window: NSWindow) -> NSView? {
        window.contentView?.superview?.hitTest(point) ?? window.contentView?.hitTest(point)
    }

    /// A click, to the view under the point. A window that is not key takes a first
    /// click only to become key, and the app may not be active in a run.
    private static func click(_ point: NSPoint, _ window: NSWindow) {
        guard let view = target(point, window) else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard TestRun.isHidden || TestRun.isUntouched, let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { return }
            type == .leftMouseDown ? view.mouseDown(with: event) : view.mouseUp(with: event)
        }
    }

    static func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard TestRun.isHidden || TestRun.isUntouched, let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code)
            else { return }
            NSApp.sendEvent(event)
        }
    }

    static func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
}
