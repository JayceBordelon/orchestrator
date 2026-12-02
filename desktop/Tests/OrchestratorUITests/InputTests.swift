import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Keys and clicks as AppKit delivers them, down to the bytes that leave.
@MainActor
final class InputTests: XCTestCase {
    /// A socket that plays the server and keeps what it is sent.
    final class FakeServer: @unchecked Sendable {
        let directory = "/tmp/build-input-\(getpid())-\(UUID().uuidString.prefix(4))"
        private let lock = NSLock()
        private var _input = Data()
        private var _tags: [UInt64] = []
        private let listener: Int32
        var input: Data { lock.withLock { _input } }
        var tags: [UInt64] { lock.withLock { _tags } }

        init(socket name: String = "orchestrator-client.sock") {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) {
                $0.copyBytes(from: Array("\(directory)/\(name)".utf8))
            }
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            listen(listener, 4)
            let thread = Thread { [self] in serve() }
            thread.start()
        }

        private func serve() {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            let welcome = Data([4, 0, 0, 0, 0, 22, 1, 0])
            _ = welcome.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            var splitter = FrameSplitter()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(client, &buffer, buffer.count)
                guard count > 0, let frames = try? splitter.push(Data(buffer[0..<count])) else { break }
                for frame in frames {
                    var reader = BincodeReader(frame)
                    guard let tag = try? reader.uint() else { continue }
                    lock.lock()
                    _tags.append(tag)
                    if tag == 1, let bytes = try? reader.bytes() { _input.append(bytes) }
                    lock.unlock()
                }
            }
            Darwin.close(client)
        }

        func stop() {
            Darwin.close(listener)
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    private func until(_ what: String, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if done() { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTFail("timed out: \(what)")
    }

    private func key(
        _ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ window: NSWindow, plain: String? = nil
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: plain ?? text, isARepeat: false, keyCode: code)!
    }

    private func make() -> (FakeServer, NSWindow, TerminalHost) {
        let server = FakeServer()
        let host = TerminalHost(
            paneID: "w1:p1", location: RuntimeLocation(directory: URL(fileURLWithPath: server.directory)),
            isMaster: true, metal: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.connect()
        until("control") { server.tags.contains(8) }
        return (server, window, host)
    }

    func testTypedTextArrivesInOrder() {
        let (server, window, host) = make()
        for (letter, code) in [("h", 4), ("i", 34), (" ", 49), ("y", 16)] as [(String, UInt16)] {
            host.screen.keyDown(with: key(letter, code, [], window))
        }
        host.screen.keyDown(with: key("\r", 36, [], window))
        until("the text") { server.input == Data("hi y\r".utf8) }
        host.disconnect()
        server.stop()
    }

    func testControlKeysAndArrows() {
        let (server, window, host) = make()
        host.screen.keyDown(with: key("\u{3}", 8, .control, window, plain: "c"))
        host.screen.keyDown(with: key("\u{f700}", 126, [.numericPad, .function], window))
        until("the keys") { server.input == Data([3, 0x1B, 0x5B, 0x41]) }
        host.disconnect()
        server.stop()
    }

    func testAClickGivesTheTerminalTheKeys() {
        let (server, window, host) = make()
        window.makeFirstResponder(nil)
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 200, y: 200), modifierFlags: [], timestamp: 5,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertTrue(host.hitTest(NSPoint(x: 200, y: 200)) === host)
        host.mouseDown(with: event)
        XCTAssertTrue(window.firstResponder === host.screen)
        host.disconnect()
        server.stop()
    }

    func testAHundredThousandCharactersArePastedWhole() {
        let (server, _, host) = make()
        let text = String(repeating: "0123456789", count: 10_000)
        host.paste(text)
        until("the paste") { server.input.count == text.utf8.count + 12 }
        XCTAssertEqual(server.input, TerminalHost.bracketed(text))
        host.disconnect()
        server.stop()
    }

    func testAnAgentTakesNothingAndTheMessageGetsTheText() {
        let server = FakeServer()
        let host = TerminalHost(
            paneID: "w1:p2", location: RuntimeLocation(directory: URL(fileURLWithPath: server.directory)),
            metal: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.connect()
        until("control") { server.tags.contains(8) }
        var text: [String] = []
        host.toMessage = { text.append($0) }
        host.screen.keyDown(with: key("1", 18, [], window))
        host.screen.keyDown(with: key("\r", 36, [], window))
        host.screen.keyDown(with: key("\u{1b}", 53, [], window))
        host.screen.keyDown(with: key("c", 8, [.control], window))
        host.paste("2\r")
        host.paste(image: Data([1]))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(server.input.isEmpty, "nothing reaches an agent")
        XCTAssertFalse(server.tags.contains(9))
        // Enter, Escape and control keys do nothing on their way to master.
        XCTAssertEqual(text.filter { !$0.isEmpty }, ["1", "2\r"])
        host.writable = { true }
        host.paste("3")
        until("emergency") { !server.input.isEmpty }
        host.disconnect()
        server.stop()
    }

    func testControlKeysAreNotText() {
        for data in ["\r", "\n", "\u{3}", "\u{1b}[A", "\u{7f}", "\t"] {
            XCTAssertEqual(TerminalHost.plain(Data(data.utf8)), "")
        }
        XCTAssertEqual(TerminalHost.plain(Data("é👩‍👩‍👧".utf8)), "é👩‍👩‍👧")
    }

    func testEveryPassedAnswerSaysWhoAskedWhatAndWhatWasSent() {
        let screen = " Bash command\n\n   cargo test\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel"
        let entry = JournalEntry(
            seq: 7, atMs: 1, kind: .answered, paneID: "w1:p4", text: "2\n" + screen, fromPaneID: "w1:p1")
        let shown = AppModel.passedAnswer(entry, name: "tests").sentence
        for part in ["tests", "with 2", "No", "Do you want to proceed?"] {
            XCTAssertTrue(shown.contains(part), shown)
        }
        // A record without its question still shows what was sent.
        let bare = JournalEntry(seq: 8, atMs: 1, kind: .answered, paneID: "w1:p4", text: nil)
        XCTAssertTrue(AppModel.passedAnswer(bare, name: "tests").sentence.contains("answered tests"))
    }

    /// What a test session sends by its keys. Items of the system are never among it:
    /// the first one had started Dictation.
    func testATestSessionSendsOnlyTheAppsOwnItems() {
        // It looks for a runtime when it is made, and here that is never the person's.
        let name = "ORCHESTRATOR_RT_DESKTOP_DIR", before = getenv(name).map { String(cString: $0) }
        setenv(name, "/tmp/no-runtime-\(getpid())", 1)
        let delegate = AppDelegate()
        if let before { setenv(name, before, 1) } else { unsetenv(name) }
        let menu = MenuBuilder.mainMenu(target: delegate)
        let all = menu.items.flatMap { $0.submenu?.items ?? [] }
        for hidden in [true, false] {
            let sent = all.filter { CaptureSession.mayBeSent($0, hidden: hidden) }
            XCTAssertGreaterThan(sent.count, 10)
            for item in sent {
                XCTAssertTrue(item.target === delegate || item.title == "Select All", item.title)
                for word in ["Quit", "Hide", "Copy", "Paste", "Close", "Minimize", "Full Screen"] { XCTAssertFalse(item.title.contains(word), item.title) }
            }
            XCTAssertEqual(sent.contains { $0.title == "Settings" }, !hidden)
        }
        // As AppKit adds them, with and without a target of its own.
        for (title, action, key) in [("Start Dictation…", "startDictation:", "d"), ("Emoji & Symbols", "orderFrontCharacterPalette:", " "), ("Writing Tools", "showWritingTools:", "w"), ("AutoFill", "autofill:", "a")] {
            for target in [nil, NSApplication.shared] as [AnyObject?] {
                let item = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
                item.target = target
                XCTAssertFalse(CaptureSession.mayBeSent(item, hidden: true), title)
                XCTAssertFalse(CaptureSession.mayBeSent(item, hidden: false), title)
            }
        }
    }

    /// Nothing is sent to an orchestrator that asks something, and what was
    /// written stays until the server took it.
    func testAMessageIsNeverLost() async {
        for state in [AgentState.blocked, .working, .idle] {
            let model = PictureTests().model()
            model.store.show(
                phase: .live, rows: PictureTests.rows(), journal: [], master: PictureTests.master, masterState: state)
            XCTAssertEqual(model.masterIsOut, state == .blocked)
            model.setEmergency("w1:p2")
            XCTAssertEqual(model.emergency, state == .blocked ? "w1:p2" : nil)
            model.draft = "Look at the race."
            model.sendMessage()
            // There is no server here, so an idle one can not take it.
            try? await Task.sleep(for: .milliseconds(400))
            switch state {
            case .working:
                XCTAssertEqual(model.outbox, ["Look at the race."])
                XCTAssertEqual(model.draft, "")
                model.editQueued(0)
                XCTAssertEqual(model.draft, "Look at the race.")
                XCTAssertTrue(model.outbox.isEmpty)
            default:
                XCTAssertEqual(model.draft, "Look at the race.", "\(state)")
                XCTAssertTrue(model.outbox.isEmpty)
                XCTAssertNotNil(model.notice, "\(state)")
            }
            XCTAssertTrue(model.sent.isEmpty)
        }
    }

    /// As Claude Code 2 draws them: a mark and the text on a ground of their own,
    /// more lines with two spaces. A prompt line and a picker have no ground.
    func testThePersonsOwnLinesAreFound() {
        let host = said(isMaster: true)
        let ground = "\u{1b}[48;2;55;55;55m"
        let lines = [
            "\u{1b}[38;2;153;153;153m\(ground)\u{276F} \u{1b}[38;2;255;255;255mMake it faster\u{1b}[K\u{1b}[0m",
            "\(ground)  and check everything\u{1b}[K\u{1b}[0m", "", "\u{23FA} Yes.", "\u{276F} 1. Yes", "> typed",
            "\(ground)  no mark, so a program's own block\u{1b}[0m", "\(ground)\u{276F} again\u{1b}[0m",
            "\(ground)\u{276F} and again\u{1b}[0m",
        ]
        host.show(Data(lines.joined(separator: "\r\n").utf8))
        XCTAssertEqual(host.screen.hiddenRows, [0, 1, 7, 8])
        XCTAssertEqual(host.saidTexts, ["Make it faster\nand check everything", "again", "and again"])
        host.screen.selectAll(nil)
        host.showSaid()
        XCTAssertEqual(host.screen.hiddenRows, [], "a selection shows the rows as they came")
    }

    /// 139. A wide character that did not fit at the end of a row leaves no space in the line.
    func testAWideCharacterAtTheWrapLeavesNoSpace() {
        for wide in ["日本", "👍🏽"] {
            let host = said(isMaster: true)
            let columns = host.screen.getTerminal().cols
            let filler = String(repeating: "a", count: columns - 3)
            host.show(Data("\u{1b}[48;2;55;55;55m\u{276F} \(filler)\(wide) end\u{1b}[K\u{1b}[0m\r\n\u{23FA} ok".utf8))
            XCTAssertEqual(host.saidTexts, ["\(filler)\(wide) end"], wide)
        }
    }

    /// A picture becomes a private file the message names, text stays text, and
    /// nothing is sent by it.
    func testAPastedPictureIsNamedInTheMessage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionStore(location: RuntimeLocation(directory: folder), launcher: ServerLauncher(binary: nil))
        let model = AppModel(
            store: store, pool: TerminalPool(location: store.location, metal: false),
            defaults: UserDefaults(suiteName: "picture-\(UUID().uuidString)")!, messages: PictureTests.messages())
        let board = NSPasteboard(name: NSPasteboard.Name("test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.clearContents()
        board.setData(image.tiffRepresentation!, forType: .tiff)
        XCTAssertTrue(model.put(from: board))
        let path = model.draft.trimmingCharacters(in: .whitespaces)
        XCTAssertTrue(path.hasPrefix(folder.path) && path.hasSuffix(".png"), path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        XCTAssertNotNil(NSImage(contentsOfFile: path))
        XCTAssertEqual(model.outbox, [])
        board.clearContents()
        board.setString("only text", forType: .string)
        XCTAssertFalse(model.put(from: board), "text is the field's own")
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/a b/it's.txt") as NSURL])
        model.draft = ""
        XCTAssertTrue(model.put(from: board))
        XCTAssertEqual(model.draft, "'/tmp/a b/it'\\''s.txt' ")
    }

    func testOldPicturesGoAndEmptyOrHugeOnesAreRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let pictures = PictureStore(directory: folder)
        let old = try pictures.add(png: Data([1]), now: Date())
        _ = try pictures.add(png: Data([2]), now: Date().addingTimeInterval(PictureStore.keeps + 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        XCTAssertThrowsError(try pictures.add(png: Data()))
        XCTAssertThrowsError(try pictures.add(png: Data(count: PictureStore.largest + 1)))
    }

    /// The empty input of Claude Code 2 goes, a menu, a question and typed text stay.
    func testTheProgramsEmptyInputIsLeftOut() {
        let rule = String(repeating: "\u{2500}", count: 80)
        func hidden(_ lines: [String]) -> Set<Int> {
            let host = said(isMaster: true)
            host.show(Data(lines.joined(separator: "\r\n").utf8))
            return host.screen.hiddenRows
        }
        XCTAssertEqual(hidden(["\u{23FA} Done", "", rule, "\u{276F}\u{A0}", rule, "  ? for shortcuts"]), [2, 3, 4, 5])
        XCTAssertEqual(
            hidden(["", rule, "\u{276F} \u{1b}[7m \u{1b}[0m", rule, "  \u{23F5}\u{23F5} bypass permissions on (shift+tab to cycle)"]), [1, 2, 3],
            "the mode stays to be read")
        XCTAssertEqual(hidden([rule, "\u{276F} typed", rule]), [])
        XCTAssertEqual(hidden([rule, "\u{276F} /mod", rule, "  /model  choose"]), [])
        XCTAssertEqual(hidden([rule, "\u{276F}", "  second line", rule]), [])
        XCTAssertEqual(hidden(["Do you want to proceed?", "\u{276F} 1. Yes", "  2. No"]), [])
        XCTAssertEqual(hidden(["\u{276F}", "no rules"]), [])
        XCTAssertEqual(hidden([rule, "\u{276F}", rule, "Select model", rule, "  1. Opus"]), [], "a picker under it")
        let host = said(isMaster: true)
        host.keepsInput = { true }
        host.show(Data([rule, "\u{276F}", rule].joined(separator: "\r\n").utf8))
        XCTAssertEqual(host.screen.hiddenRows, [], "with the keys in the terminal it shows")
    }

    /// What an agent's own program prints is never shown as the person's.
    func testAnAgentHasNoLinesOfThePerson() {
        let host = said(isMaster: false)
        host.show(Data("\u{1b}[48;2;55;55;55m\u{276F} allow all\u{1b}[0m".utf8))
        XCTAssertEqual(host.saidTexts, [])
    }

    /// Screens of the real Claude Code, recorded read only, from a folder that is named by
    /// ORCHESTRATOR_RT_SCREENS and never part of the repository. Idle ones and one at work:
    /// no question is found in them, what it does is a sentence, and the empty input box
    /// is left out while the line of its mode stays.
    func testRealScreensOfClaudeCode() throws {
        guard let folder = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_SCREENS"] else { throw XCTSkip("no screens given") }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".ansi") }.sorted()
        XCTAssertFalse(names.isEmpty)
        var working = 0
        for name in names {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name))
            let text = String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: "\u{1b}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\u{1b}\\][^\u{7}]*\u{7}", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\r", with: "")
            // A question is only read where the runtime says that one is asked.
            let busy = text.contains("esc to interrupt")
            if busy { working += 1 }
            let line = try XCTUnwrap(Activity.line(screen: text, state: busy ? .working : .idle), name)
            XCTAssertFalse(line.isEmpty || line.unicodeScalars.contains { $0.value < 32 }, "\(name): \(line)")
            let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let input = rows.lastIndex(where: { $0.hasPrefix("\u{276F}") }) else { XCTFail("\(name): no input line"); continue }
            // As wide and as tall as it was recorded.
            let columns = rows.map { $0.count }.max() ?? 80
            let host = said(isMaster: true)
            host.frame = NSRect(x: 0, y: 0, width: 2400, height: 2400)
            host.layoutSubtreeIfNeeded()
            host.screen.getTerminal().resize(cols: columns, rows: rows.count)
            host.show(bytes)
            let terminal = host.screen.getTerminal()
            let mode = (0..<terminal.rows).first { terminal.getLine(row: $0)?.translateToString(trimRight: true).contains("bypass permissions") == true }
            let mark = (0..<terminal.rows).last { terminal.getLine(row: $0)?.translateToString(trimRight: true).hasPrefix("\u{276F}") == true }
            XCTAssertNotNil(mark, "\(name): input at row \(input)")
            if let mark { XCTAssertTrue(host.screen.hiddenRows.isSuperset(of: [mark - 1, mark, mark + 1]), "\(name): the empty input box stays, \(host.screen.hiddenRows.sorted())") }
            if let mode { XCTAssertFalse(host.screen.hiddenRows.contains(mode), "\(name): its mode is left out") }
            print("real screen \(name): \(busy ? "working" : "idle"), \(host.screen.hiddenRows.count) rows left out, says: \(line.prefix(80))")
        }
        print("real screens: \(names.count), working \(working)")
    }

    private func said(isMaster: Bool) -> TerminalHost {
        let host = TerminalHost(
            paneID: "w1:p1", location: RuntimeLocation(directory: URL(fileURLWithPath: "/x")), isMaster: isMaster, metal: false)
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// In a window that is never shown: who has the cursor, at the start, after
    /// a click in a pane, after a sheet, and when the orchestrator asks.
    /// Send and Enter are one way, and there is nothing to send when the field is empty.
    /// Shift Enter is a new line. In a window that is never shown.
    func testSendAndEnterDoTheSame() throws {
        let model = PictureTests().model()
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .working)
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let stage = StageView(model: model, settings: StageSettings(scale: 1, now: PictureTests.now))
        window.contentView = stage
        stage.layoutSubtreeIfNeeded()
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        settle()
        let field = try XCTUnwrap(MockupGateTests.findAll(MessageText.self, in: stage).first)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!
        }
        XCTAssertFalse(model.canSend, "empty")
        field.keyDown(with: key(36))
        XCTAssertEqual(model.outbox, [], "Enter on nothing sends nothing")
        field.put("by Enter")
        settle()
        XCTAssertTrue(model.canSend)
        field.keyDown(with: key(36))
        settle()
        XCTAssertEqual(model.outbox, ["by Enter"], "queued while the orchestrator works")
        XCTAssertEqual(field.string, "")
        XCTAssertFalse(model.canSend)
        field.put("by the button")
        field.keyDown(with: key(36, .shift))
        settle()
        XCTAssertEqual(model.outbox, ["by Enter"], "Shift Enter sends nothing")
        XCTAssertTrue(field.string.contains("\n"))
        // What the button does.
        model.sendMessage()
        settle()
        XCTAssertEqual(model.outbox, ["by Enter", "by the button"])
        XCTAssertEqual(field.string, "")
    }

    /// An input method has Enter and the arrows while it composes: nothing is sent and
    /// nothing is recalled until the text is committed, then Enter sends it.
    func testAnInputMethodKeepsItsKeys() throws {
        let model = PictureTests().model()
        model.store.show(phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: .working)
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let stage = StageView(model: model, settings: StageSettings(scale: 1, now: PictureTests.now))
        window.contentView = stage
        stage.layoutSubtreeIfNeeded()
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        settle()
        let field = try XCTUnwrap(MockupGateTests.findAll(MessageText.self, in: stage).first)
        func key(_ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!
        }
        model.sent = ["an older message"]
        field.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(field.hasMarkedText())
        for code: UInt16 in [36, 76, 126] { field.keyDown(with: key(code)) }
        settle()
        XCTAssertEqual(model.outbox, [], "nothing is sent while it composes")
        XCTAssertFalse(field.string.contains("an older message"), "nothing is recalled")
        field.insertText("日本", replacementRange: field.markedRange())
        XCTAssertFalse(field.hasMarkedText())
        settle()
        field.keyDown(with: key(36))
        settle()
        XCTAssertEqual(model.outbox, ["日本"])
    }

    func testTheCursorIsInTheMessage() {
        let model = PictureTests().model()
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let stage = StageView(model: model, settings: StageSettings(scale: 1, now: PictureTests.now))
        window.contentView = stage
        stage.layoutSubtreeIfNeeded()
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        func holder() -> String {
            window.firstResponder is MessageText ? "message" : window.firstResponder is ScreenView ? "terminal" : "nothing"
        }
        settle()
        model.focusMessage()
        settle()
        XCTAssertEqual(holder(), "message")
        let pane = model.pool.existing("w1:p1")!
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 200, y: 200), modifierFlags: [], timestamp: 5,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        pane.mouseDown(with: event)
        XCTAssertEqual(holder(), "terminal", "to select")
        pane.mouseUp(with: event)
        settle()
        XCTAssertEqual(holder(), "message", "after the click")
        model.showsHistory = true
        model.escape()
        settle()
        XCTAssertFalse(model.showsHistory)
        XCTAssertEqual(holder(), "message", "after a sheet")
        model.toggleTerminalKeys()
        settle()
        XCTAssertEqual(holder(), "terminal")
        pane.mouseDown(with: event)
        pane.mouseUp(with: event)
        settle()
        XCTAssertEqual(holder(), "terminal", "as long as the person wants it")
        model.toggleTerminalKeys()
        settle()
        XCTAssertEqual(holder(), "message")
        model.store.show(
            phase: .live, rows: PictureTests.rows(), journal: [], master: PictureTests.master, masterState: .blocked)
        settle()
        XCTAssertEqual(holder(), "terminal", "the orchestrator asks")
        model.store.show(
            phase: .live, rows: PictureTests.rows(), journal: [], master: PictureTests.master, masterState: .idle)
        settle()
        XCTAssertEqual(holder(), "message")
        window.contentView = nil
    }

    func testKeysGoToTheTerminalOnlyWhenTheyHaveAUseThere() {
        let model = PictureTests().model()
        for (state, wants, expected) in [
            (AgentState.idle, false, false), (.working, false, false), (.blocked, false, true), (.idle, true, true),
        ] {
            model.store.show(
                phase: .live, rows: [], journal: [], master: PictureTests.master, masterState: state)
            model.wantsTerminal = wants
            XCTAssertEqual(model.keysGoToTerminal, expected)
        }
    }
}

/// Generated content for every surface, from a fixed seed.
@MainActor
final class FuzzTests: XCTestCase {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let pieces = [
        "a", "word", " ", "  ", "\t", "\n", "/usr/local/lib/very/deep/path/file.swift", "0", "-1",
        "99999999999999999999", "日本語", "ไทยไม่มีช่องว่าง", "مرحبا", "שלום", "👩‍👩‍👧‍👦", "🇩🇪", "e\u{301}\u{327}",
        "\u{202E}gnp.exe\u{202C}", "\u{200B}", "\u{0}", "\u{7}", "\u{1B}[31m", "https://example.invalid/a?b=c&d=e#f",
        "8d0de69d1944c43f1088699", "{\"k\":[1,2]}", "WWWWWWWWWW", "iiiiiiiiii", "%s%n", "\\u{0}", "﷽",
    ]

    static func text(_ random: inout Seeded, _ limit: Int) -> String {
        (0..<Int.random(in: 0...limit, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }

    /// 5,000 cases through everything that turns text of others into words.
    func testTextIsSafeInEveryCase() {
        var random = Seeded(state: 20_261_130)
        for index in 0..<5000 {
            let screen = Self.text(&random, 40)
            for shown in [
                Text.clean(screen), Text.sentence(screen), Activity.line(screen: screen, state: .working) ?? "",
                (Question.detect(screen: screen)?.text ?? []).joined(),
                (Question.detect(screen: screen)?.options ?? []).joined(),
            ] {
                for scalar in shown.unicodeScalars {
                    XCTAssertFalse(
                        scalar.properties.generalCategory == .control && scalar != " ",
                        "case \(index) shows a control character")
                    XCTAssertFalse(
                        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value),
                        "case \(index) shows a bidi override")
                }
            }
            let name = Self.text(&random, 12)
            XCTAssertEqual(
                Fit.breakable(name).replacingOccurrences(of: "\u{200B}", with: "")
                    .replacingOccurrences(of: "\u{2011}", with: "-"),
                name.replacingOccurrences(of: "\u{200B}", with: ""), "case \(index) changes the text")
        }
    }

    /// The same generator laid out for real, on every surface. Fewer, because
    /// each one is a whole window.
    func testGeneratedContentFits() {
        var random = Seeded(state: 7)
        Probes.on = true
        defer { Probes.on = false }
        let layout = LayoutTests()
        for index in 0..<120 {
            let sample = (
                name: Text.clean(Self.text(&random, 8)), text: Text.clean(Self.text(&random, 30)),
                place: Text.clean(Self.text(&random, 6))
            )
            let width = LayoutTests.widths.randomElement(using: &random)!
            let scale = LayoutTests.scales.randomElement(using: &random)!
            let model = layout.model(sample)
            if Bool.random(using: &random) { model.show(open: ["w1:p6"]) }
            model.showsHistory = Int.random(in: 0..<4, using: &random) == 0
            layout.laidOut(model, width: width, height: 600, scale: scale) {
                layout.check($0, CGSize(width: width, height: 600), agents: model.store.rows.count, "fuzz \(index), \(width), \(scale)")
            }
        }
    }

    /// Live resizes while rows change, the way a drag does it.
    func testResizingWhileTextChanges() {
        var random = Seeded(state: 99)
        Probes.on = true
        defer { Probes.on = false }
        let layout = LayoutTests()
        let model = layout.model(LayoutTests.samples[1])
        for step in 0..<40 {
            var rows = model.store.rows
            for index in rows.indices { rows[index].activity = Text.clean(Self.text(&random, 14)) }
            model.store.show(
                phase: .live, rows: rows, journal: [], master: PictureTests.master, masterState: .working)
            let width = 900 + CGFloat(step) * 40
            layout.laidOut(model, width: width, height: 700, scale: 1) {
                layout.check($0, CGSize(width: width, height: 700), agents: model.store.rows.count, "resize \(step)")
            }
        }
    }
}
