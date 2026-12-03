import AppKit
import OrchestratorTestSupport
import WebKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The editor page in a window nobody sees, driven only through the bridge, as the
/// app drives it.
@MainActor
final class EditorRig {
    let bridge: EditorBridge
    let window: NSWindow
    let story: Story
    private(set) var events: [EditorEvent] = []
    private(set) var refusals: [EditorEvent.Refusal] = []

    init(_ story: Story, size: NSSize = NSSize(width: 900, height: 600), dark: Bool = false) {
        self.story = story
        bridge = EditorBridge()
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        bridge.view.frame = NSRect(origin: .zero, size: size)
        // The page of a window nobody sees would draw nothing and count no frames. This
        // tells WebKit to take the window as seen, in tests only.
        let selector = Selector(("_setWindowOcclusionDetectionEnabled:"))
        if let method = class_getInstanceMethod(WKWebView.self, selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method_getImplementation(method), to: Setter.self)(bridge.view, selector, false)
        }
        window.contentView = bridge.view
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        bridge.onEvent = { [weak self] in self?.events.append($0) }
        bridge.onRefusal = { [weak self] in self?.refusals.append($0) }
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
    }

    /// Waits for Monaco. The time it took is said.
    func ready(file: StaticString = #filePath, line: UInt = #line) {
        let began = Date()
        story.wait(for: "the editor page to say it is ready", seconds: 30, file: file, line: line) { bridge.isReady }
        story.note("the page was ready after \(Int(Date().timeIntervalSince(began) * 1000)) ms, logs: \(logs)")
    }

    var logs: [String] { events.compactMap { if case let .log(text) = $0 { text } else { nil } } }

    /// Sends a command and waits for the page's answer.
    @discardableResult
    func send(_ command: EditorCommand, file: StaticString = #filePath, line: UInt = #line) -> EditorReply {
        var reply: EditorReply?
        bridge.tell(command) { reply = $0 }
        story.wait(for: "the page's answer to \(command.name)", seconds: 15, file: file, line: line) { reply != nil }
        return reply ?? EditorReply([:])
    }

    func state(_ id: String? = nil) -> EditorReply { send(.state(id: id)) }

    /// Lets the page run for so long.
    func run(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Runs a script in the page, as a person's hand would act on it.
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

    /// A picture of the page, kept in the folder of the run.
    func picture(_ name: String) {
        guard let folder = Story.runFolder?.appendingPathComponent("pictures") else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var done = false
        bridge.view.takeSnapshot(with: nil) { image, _ in
            if let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent("\(name).png"))
            }
            done = true
        }
        story.wait(for: "a picture of the page", seconds: 10) { done }
    }
}
