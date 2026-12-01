import AppKit
import OrchestratorCore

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

    /// A pasted picture becomes a file the message names.
    func putPicture(_ png: Data) {
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime, so the picture was not kept."
            return focusMessage()
        }
        do {
            let path = try PictureStore(directory: store.location.directory).add(png: png)
            putInMessage(TerminalHost.quoted(path) + " ")
        } catch {
            notice = "The picture could not be kept, so it is not in your message."
            focusMessage()
        }
    }

    /// Files, pictures and text from a pasteboard. False when there is none.
    func put(from board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            putInMessage(urls.map { TerminalHost.quoted($0.isFileURL ? $0.path : $0.absoluteString) }.joined(separator: " ") + " ")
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
        let text = (messageText?.string ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !store.location.isWatched else {
            notice = "The app only watches this runtime until it is switched. Nothing was sent, your text stays here."
            return focusMessage()
        }
        switch store.masterState {
        case .working:
            outbox.append(text)
            clearMessage()
        case .blocked:
            notice = "The orchestrator asks something itself. Answer that first, your text stays here."
            focusMessage()
        case .idle, .done, .unknown:
            Task { await deliver(text) { self.clearMessage() } }
        }
    }

    private func clearMessage() {
        messageText?.put("", replacing: true)
        draft = ""
    }

    /// What was queued for another orchestrator is not sent to this one. It is
    /// back in the bar, for the person to send.
    func takeBackQueue() {
        guard !outbox.isEmpty else { return }
        let text = outbox.joined(separator: "\n\n")
        outbox = []
        let now = messageText?.string ?? draft
        let both = now.isEmpty ? text : now + "\n\n" + text
        if let field = messageText { field.put(both, replacing: true) } else { draft = both }
        notice = "The runtime was switched, so what was queued is back here and was not sent."
    }

    /// Takes a queued message back to the bar.
    public func editQueued(_ index: Int) {
        guard outbox.indices.contains(index) else { return }
        let text = outbox.remove(at: index)
        putInMessage(text)
    }

    func orchestratorChanged(to state: AgentState) {
        if state != .blocked, !wantsTerminal { focusMessage() }
        if state == .blocked { focusMessage() }
        guard !store.location.isWatched, state == .idle || state == .done, !isSending, let next = outbox.first else { return }
        Task {
            await deliver(next) {
                if self.outbox.first == next { self.outbox.removeFirst() }
            }
        }
    }

    /// Sends one message. `done` runs only when the server took it.
    private func deliver(_ text: String, done: @escaping @MainActor () -> Void) async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        switch await store.tellOrchestrator(text) {
        case .sent:
            notice = nil
            done()
            sent.append(text)
            if sent.count > 200 { sent.removeFirst() }
            strands.sayFromPerson(length: Traffic.length(text))
        case let .refused(why): notice = why
        case .unknown: notice = "It is not certain that this was sent. Look at the orchestrator before you send it again."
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

    /// Closes what lies over the orchestrator, or stops its turn.
    public func escape() {
        if paletteShown || showsHistory || searching != nil || !open.isEmpty { return closeAll() }
        if store.masterState == .working { keyToOrchestrator("\u{1b}") }
    }

    /// One key the person pressed, for the orchestrator's own program. Never
    /// while it asks something, then the terminal has the keys itself.
    func keyToOrchestrator(_ key: String) {
        guard ["\u{1b}", "\u{1b}[Z"].contains(key), store.masterState != .blocked,
            let id = store.master?.paneID, let host = pool.existing(id)
        else { return }
        host.send(key: key)
    }
}
