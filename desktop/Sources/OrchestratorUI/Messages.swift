import AppKit
import OrchestratorCore

/// One message that waits to go in, shown at the end of the conversation with
/// Send now and Remove.
public struct Queued: Identifiable, Equatable {
    public enum Place: Equatable {
        /// Held by the app, by its place in the outbox.
        case app(Int)
        /// On its way to the runtime.
        case sending
        /// In Claude's queue, by its uuid.
        case claude(String)
    }

    public let id: String
    public let encoded: String
    public let place: Place
}

/// What the person says to the orchestrator. There is no other way to say
/// anything, and nothing is lost: text goes only when the server took it.
extension AppModel {
    /// Whether a key has a use in the orchestrator's own terminal: it asks
    /// something, or the person chose so for a menu.
    public var keysGoToTerminal: Bool { !store.location.isWatched && (wantsTerminal || store.masterState == .blocked || store.master == nil) }

    public func focusMessage() {
        // After the view that holds it exists.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // In a project the keys stay in the editor while he is in it.
            if self.editorHasKeys { return }
            if self.keysGoToTerminal, let id = self.store.master?.paneID, let host = self.pool.existing(id),
                host.window != nil
            {
                host.window?.makeFirstResponder(host.screen)
            } else if let text = self.messageText {
                text.window?.makeFirstResponder(text)
            }
        }
    }

    /// Text from anywhere else in the window, or a sentence of the app. The
    /// person sends it.
    public func putInMessage(_ text: String) {
        focusMessage()
        guard !text.isEmpty else { return }
        guard let field = messageText else {
            draft += text
            return
        }
        field.put(text)
    }

    /// A file or picture goes with the message as a chip, once.
    public func attach(_ path: String) {
        focusMessage()
        guard !path.isEmpty, !attachments.contains(path) else { return }
        attachments.append(path)
    }

    /// Takes a chip off the message. The file stays where it is.
    public func detach(_ path: String) {
        attachments.removeAll { $0 == path }
        focusMessage()
    }

    /// A pasted picture becomes a file that goes with the message.
    func putPicture(_ png: Data) {
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime, so the picture was not kept."
            return focusMessage()
        }
        do {
            attach(try PictureStore(directory: store.location.directory).add(png: png))
        } catch {
            notice = "The picture could not be kept, so it is not in your message."
            focusMessage()
        }
    }

    /// A file that would not last, kept beside the runtime and named in the message.
    func putCopy(of url: URL) {
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime, so the file was not kept."
            return focusMessage()
        }
        do {
            attach(try PictureStore(directory: store.location.directory).add(copyOf: url))
        } catch {
            notice = "The file could not be kept, so it is not in your message."
            focusMessage()
        }
    }

    /// Whether a drag holds something the message can take.
    static func takes(_ board: NSPasteboard) -> Bool {
        let types = Set(board.types ?? [])
        return !types.isDisjoint(with: [.fileURL, .URL, .png, .tiff]) || !types.isDisjoint(with: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    /// A drop on the message or anywhere on the conversation: files as chips,
    /// pictures as a file, and files that are only promised (Photos, a screenshot's
    /// thumbnail, Mail) once they arrive.
    func takeDrop(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            urls.forEach { attach($0.path) }
            return true
        }
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            let inbox = PictureStore(directory: store.location.directory).inbox
            try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for promise in promises {
                promise.receivePromisedFiles(atDestination: inbox, options: [:], operationQueue: .main) { [weak self] url, error in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if error != nil {
                            self.notice = "A dropped file did not arrive, so it is not in your message."
                            return
                        }
                        self.putCopy(of: url)
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
            return true
        }
        return put(from: board)
    }

    /// Files and pictures as chips, links as text. False when there is none.
    func put(from board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            urls.filter(\.isFileURL).forEach { attach($0.path) }
            let links = urls.filter { !$0.isFileURL }.map(\.absoluteString)
            if !links.isEmpty { putInMessage(links.joined(separator: " ") + " ") }
            return true
        }
        guard board.string(forType: .string) == nil, let png = ScreenView.picture(on: board) else { return false }
        putPicture(png)
        return true
    }

    /// What needs the person leads to the message.
    public func askAbout(_ id: String) {
        guard let row = store.rows.first(where: { $0.id == id }) else { return focusMessage() }
        putInMessage("\(row.name): ")
    }

    public func sendMessage() {
        let typed = (messageText?.string ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = Outgoing(files: attachments, text: typed)
        guard !message.isEmpty else { return }
        let text = message.encoded
        noteCommandSent(text)
        store.dismissAnswerProblem()
        // A note about what was before is old once the person says something new.
        if notice != nil { notice = nil }
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime until it is switched. Nothing was sent, your text stays here."
            return focusMessage()
        }
        switch store.masterState {
        case .blocked:
            // It goes once the orchestrator's own question is answered.
            outbox.append(text)
            clearMessage()
        case .working where !masterHosted:
            outbox.append(text)
            clearMessage()
        case .working, .idle, .done, .unknown:
            // In the stream host it goes at once and waits in Claude's queue, which
            // takes it in after the running tool calls, as Claude Code does.
            clearMessage()
            // Behind what is on its way or waits, never past it.
            if isSending || !outbox.isEmpty {
                outbox.append(text)
                // One that was refused waits for this.
                sendNext(asked: true)
            } else {
                deliver(text, fromQueue: false)
            }
        }
    }

    /// A sentence of the app that the person asked for with a click, sent as a
    /// message is: queued while the orchestrator works, never twice.
    func send(_ text: String) {
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime until it is switched. Nothing was sent."
            return
        }
        // A second click on the same answer adds nothing.
        guard sending != text, !outbox.contains(text) else { return }
        switch store.masterState {
        case .blocked: outbox.append(text)
        case .working where !masterHosted: outbox.append(text)
        case .working, .idle, .done, .unknown:
            if isSending || !outbox.isEmpty {
                outbox.append(text)
                sendNext(asked: true)
            } else {
                deliver(text, fromQueue: false)
            }
        }
    }

    func clearMessage() {
        messageText?.put("", replacing: true)
        draft = ""
        attachments = []
    }

    /// What was queued for another orchestrator is not sent to this one. It is
    /// back in the bar, for the person to send.
    func takeBackQueue(_ why: String) {
        guard !outbox.isEmpty else { return }
        putBack(outbox)
        outbox = []
        saveMessagesNow()
        notice = "\(why), so what was queued is back here and was not sent."
    }

    /// Before what was written meanwhile, which stays, and its files as chips again.
    private func putBack(_ messages: [String]) {
        let back = Outgoing.joined(messages)
        for file in back.files where !attachments.contains(file) { attachments.append(file) }
        let text = back.text
        let now = messageText?.string ?? draft
        let both = now.isEmpty ? text : text.isEmpty ? now : text + "\n\n" + now
        if let field = messageText { field.put(both, replacing: true) } else { draft = both }
    }

    /// Takes a queued message out, unsent.
    public func removeQueued(_ index: Int) {
        guard outbox.indices.contains(index) else { return }
        queuedAnswers[outbox.remove(at: index)] = nil
    }

    /// Takes a queued message back to the bar.
    public func editQueued(_ index: Int) {
        guard outbox.indices.contains(index) else { return }
        let taken = outbox.remove(at: index)
        queuedAnswers[taken] = nil
        let message = Outgoing(taken)
        message.files.forEach { attach($0) }
        putInMessage(message.text)
    }

    func orchestratorChanged(to state: AgentState) {
        if state != .blocked, !wantsTerminal { focusMessage() }
        if state == .blocked { focusMessage() }
        guard state == .idle || state == .done else { return }
        sendNext()
    }

    private func sendNext(asked: Bool = false) {
        let state = store.masterState
        let free = state == .idle || state == .done || asked && state == .unknown
        // The stream host queues what comes while Claude works, and Send now sends it.
        let queues = state == .working && (masterHosted || wantsSendNow)
        guard !store.location.isWatched, !isSending, !outbox.isEmpty, free || queues else { return }
        let text = outbox.removeFirst()
        if let answer = queuedAnswers.removeValue(forKey: text),
            store.rows.first(where: { $0.id == answer.pane })?.question?.fingerprint != answer.question
        {
            notice = "The question that answer was for has ended, so it was not sent."
            return sendNext(asked: asked)
        }
        deliver(text, fromQueue: true)
    }

    /// Sends one message, once. It is on disk as on its way before it goes and gone
    /// from there when the answer is known, so it is never sent a second time.
    private func deliver(_ text: String, fromQueue: Bool) {
        guard !isSending else { return }
        sending = text
        saveMessagesNow()
        Task {
            let message = Outgoing(text)
            let told = await store.tellOrchestrator(message.text, files: message.files)
            sending = nil
            switch told {
            case .sent:
                if notice != nil { notice = nil }
                echoes.append(.init(text: text, at: Date()))
                // The transcript has it within seconds, an echo never stays.
                echoes.removeAll { Date().timeIntervalSince($0.at) > 90 }
                sent.append(text)
                if sent.count > 200 { sent.removeFirst() }
            case let .refused(why):
                // It was not sent, so it waits where it waited.
                if fromQueue { outbox.insert(text, at: 0) } else { putBack([text]) }
                notice = why
            case .unknown:
                // What waits behind it may build on it.
                // Each queued message is a line of its own, not a paragraph (Dec 2).
                putBack([text] + outbox)
                outbox = []
                notice = "It is not certain that this was sent. Look at the orchestrator before you send it again."
            }
            saveMessagesNow()
            if told == .sent, wantsSendNow { return sendNowWhenDelivered() }
            if told != .sent { wantsSendNow = false }
            guard told == .sent, !outbox.isEmpty else { return }
            // The orchestrator's state says when, unless it does not change.
            try? await Task.sleep(for: .seconds(2))
            sendNext()
        }
    }

    // MARK: Keys that are no text

    public func toggleTerminalKeys() {
        wantsTerminal.toggle()
        if let id = store.master?.paneID { pool.existing(id)?.showSaid() }
        focusMessage()
    }

    func copyFromPanes() {
        for id in (open + [store.master?.paneID].compactMap { $0 }) {
            if let host = pool.existing(id), host.copySelection() { return }
        }
    }

    /// Closes what lies over the orchestrator, or stops its turn. As in Claude Code,
    /// Escape twice clears what is written and keeps it in the history.
    public func escape() {
        if paletteShown || showsHistory || searching != nil || !open.isEmpty { return closeAll() }
        // In a project Escape goes back to the editor. Stopping a turn is Command Period.
        if let workbench { return workbench.focusEditor() }
        if store.masterState == .working {
            escapedAt = nil
            return keyToOrchestrator("\u{1b}")
        }
        let written = (messageText?.string ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty else { return }
        if let at = escapedAt, Date().timeIntervalSince(at) < Self.twice {
            escapedAt = nil
            clearKeepingHistory()
        } else {
            escapedAt = Date()
            hintEscapeAgain()
        }
    }

    /// Claude Code's time for the second press.
    static let twice: TimeInterval = 0.8

    /// Ctrl C: stops the turn while it runs, else clears what is written.
    public func controlC() {
        if store.masterState == .working { return stopOrchestrator() }
        clearKeepingHistory()
    }

    /// Takes what is written away, and Up brings it back, as Claude Code's history does.
    func clearKeepingHistory() {
        let written = (messageText?.string ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty else { return }
        sent.append(written)
        if sent.count > 200 { sent.removeFirst() }
        messageText?.put("", replacing: true)
        draft = ""
    }

    private func hintEscapeAgain() {
        escapeAgain = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.twice))
            self?.escapeAgain = false
        }
    }

    /// The agent whose page is shown, while it works.
    var shownWorkingAgent: AgentRow? {
        guard searching == nil, !showsHistory, let row = openRows.last, row.state == .working else { return nil }
        return row
    }

    /// Command Period: the agent whose page is shown stops, else the orchestrator.
    /// Escape goes back from the page, as before.
    public func stopShown() {
        guard let row = shownWorkingAgent else { return stopOrchestrator() }
        Task { await store.interrupt(row) }
    }

    // MARK: Claude Code's queue

    /// The orchestrator runs in the stream host, which keeps Claude Code's queue.
    var masterHosted: Bool { feed.live.hosted }

    /// What waits to go in, oldest first: what Claude holds in its queue, what is on
    /// its way, and what the app holds while the orchestrator asks something (or, for
    /// an orchestrator without the host, while it works). Messages of agents that
    /// wait in the same queue are not the person's and are not shown.
    public var queued: [Queued] {
        var out: [Queued] = []
        if masterHosted {
            out += feed.live.waiting.filter { !removing.contains($0.id) && !feed.fromAgent($0.text) }
                .map { Queued(id: $0.id, encoded: $0.encoded, place: .claude($0.id)) }
            if store.masterState == .working, let sending { out.append(Queued(id: "sending", encoded: sending, place: .sending)) }
        }
        out += outbox.enumerated().map { Queued(id: "app \($0.offset) \($0.element.hashValue)", encoded: $0.element, place: .app($0.offset)) }
        return out
    }

    /// Claude Code's Send now (Ctrl Enter, Ctrl X Ctrl S): what is written goes too,
    /// and the turn makes way for what waits.
    public func sendNow() {
        let typed = (messageText?.string ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        if !Outgoing(files: attachments, text: typed).isEmpty { sendMessage() }
        guard store.masterState == .working, !store.location.isWatched else { return }
        guard !queued.isEmpty else { return }
        wantsSendNow = true
        sendNowWhenDelivered()
    }

    /// Once nothing is on its way, the key goes. The host sends it to Claude when
    /// the message is in its queue, Claude Code in a terminal at once.
    func sendNowWhenDelivered() {
        guard wantsSendNow else { return }
        guard store.masterState == .working else {
            wantsSendNow = false
            return sendNext()
        }
        if !outbox.isEmpty { return sendNext() }
        guard !isSending else { return }
        wantsSendNow = false
        Task { await store.typeToMaster(Self.sendNowKeys, what: "Send now") }
    }

    /// Ctrl X Ctrl S, which every Claude Code takes as Send now in any terminal.
    static let sendNowKeys = "\u{18}\u{13}"

    /// The host's command that takes one waiting message out of Claude's queue.
    static func cancelKeys(_ uuid: String) -> String { "\u{1b}_orchestrator:cancel:\(uuid)\u{1b}\\" }

    /// Takes one waiting message out, unsent.
    public func remove(_ item: Queued) {
        switch item.place {
        case let .app(index): removeQueued(index)
        case .sending: break
        case let .claude(uuid):
            removing.insert(uuid)
            Task { await store.typeToMaster(Self.cancelKeys(uuid), what: "Remove") }
        }
    }

    /// Takes one waiting message back to the bar to edit.
    public func edit(_ item: Queued) {
        switch item.place {
        case let .app(index): editQueued(index)
        case .sending: break
        case .claude:
            remove(item)
            let message = Outgoing(item.encoded)
            message.files.forEach { attach($0) }
            putInMessage(message.text)
        }
    }

    /// Up with messages waiting: they all come back to the bar to edit, before what
    /// is written, as in Claude Code. False when nothing waits.
    @discardableResult
    public func takeBackQueued() -> Bool {
        let all = queued.filter { $0.place != .sending }
        guard !all.isEmpty else { return false }
        for item in all {
            guard case let .claude(uuid) = item.place else { continue }
            removing.insert(uuid)
            Task { await store.typeToMaster(Self.cancelKeys(uuid), what: "Take back") }
        }
        outbox = []
        queuedAnswers = [:]
        putBack(all.map(\.encoded))
        saveMessagesNow()
        focusMessage()
        return true
    }

    /// One key the person pressed, for the orchestrator's own program. Never
    /// while it asks something, then the terminal has the keys itself.
    func keyToOrchestrator(_ key: String) {
        guard ["\u{1b}", "\u{1b}[Z"].contains(key), store.masterState != .blocked,
            let id = store.master?.paneID
        else { return }
        // Without its terminal open in the app, the key goes through the runtime.
        guard let host = pool.existing(id) else {
            Task { await store.typeToMaster(key, what: key == "\u{1b}" ? "Stop" : "Mode") }
            return
        }
        host.send(key: key)
    }
}
