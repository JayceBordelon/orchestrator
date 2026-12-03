import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Files and pictures go with a message as chips: they wait with it in the queue,
/// come back with it when it was not sent, and are kept on disk with what was written.
@MainActor
final class AttachmentTests: XCTestCase {
    private func model(_ kept: MessageFile? = nil, state: AgentState = .working) -> AppModel {
        let messages = kept ?? PictureTests.messages()
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let model = AppModel(store: store, pool: TerminalPool(location: location, metal: false),
            defaults: UserDefaults(suiteName: "attach-\(UUID().uuidString)")!, messages: messages)
        store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: state)
        return model
    }

    func testAChipGoesWithTheMessageAndWaitsWithIt() {
        let model = model()
        XCTAssertFalse(model.canSend)
        model.attach("/tmp/one.png")
        model.attach("/tmp/one.png")
        XCTAssertEqual(model.attachments, ["/tmp/one.png"], "once")
        XCTAssertTrue(model.canSend, "a picture alone can be sent")
        model.attach("/tmp/two.pdf")
        model.detach("/tmp/two.pdf")
        model.draft = "What is this?"
        model.sendMessage()
        XCTAssertEqual(model.outbox.map(Outgoing.init), [Outgoing(files: ["/tmp/one.png"], text: "What is this?")])
        XCTAssertEqual(model.attachments, [], "the chips went with it")
        XCTAssertEqual(model.draft, "")
        model.editQueued(0)
        XCTAssertEqual(model.attachments, ["/tmp/one.png"], "back as a chip, not as text")
        XCTAssertEqual(model.draft, "What is this?")
    }

    func testChipsComeBackWhenTheQueueIsTakenBack() {
        let model = model()
        model.attach("/tmp/one.png")
        model.draft = "first"
        model.sendMessage()
        model.draft = "second"
        model.sendMessage()
        model.draft = "meanwhile"
        model.takeBackQueue("The runtime was started anew")
        XCTAssertEqual(model.outbox, [])
        XCTAssertEqual(model.attachments, ["/tmp/one.png"])
        XCTAssertEqual(model.draft, "first\nsecond\n\nmeanwhile")
    }

    func testChipsAreKeptOnDiskWithWhatWasWritten() {
        let messages = PictureTests.messages()
        let first = model(messages)
        first.attach("/tmp/one.png")
        first.draft = "unsent"
        first.saveMessagesNow()
        let again = model(messages)
        XCTAssertEqual(again.attachments, ["/tmp/one.png"])
        XCTAssertEqual(again.draft, "unsent")
    }

    /// The entry box with two chips and the message with its pictures, to look at.
    func testDrawTheChipsAndAPictureMessage() throws {
        guard let out = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] else { throw XCTSkip("set ORCHESTRATOR_RT_UI_SHOTS") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chips-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("picture-1-2.png")
        let image = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { rect in
            NSColor.systemBlue.setFill(); rect.fill()
            NSColor.systemYellow.setFill(); NSBezierPath(ovalIn: NSRect(x: 100, y: 30, width: 40, height: 40)).fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        try rep.representation(using: .png, properties: [:])!.write(to: picture)
        let report = folder.appendingPathComponent("quarterly report.pdf")
        FileManager.default.createFile(atPath: report.path, contents: Data("%PDF-1.4".utf8))
        let model = model(state: .idle)
        model.attach(picture.path)
        model.attach(report.path)
        model.draft = "What is in these two?"
        for dark in [false, true] {
            let view = NSHostingView(rootView: VStack(spacing: 24) {
                YouPill(text: "What is in this picture?", pictures: [picture.path])
                EntryBox(model: model, store: model.store)
            }
            .environment(\.textScale, 1).frame(width: Crew.column).padding(28).background(Crew.ground))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: Crew.column + 56, height: 330)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = view.appearance
            window.contentView = view
            for _ in 0..<6 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let shot = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: shot)
            window.contentView = nil
            try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            try Shots.write(shot, "\(out)/chips-\(dark ? "dark" : "light").png")
        }
    }
}
