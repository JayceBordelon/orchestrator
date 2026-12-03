import Foundation

/// What happens to one open file when he and someone else both change it. It is
/// pure: an event comes in, the state changes, and what must be done comes out.
/// The one rule above all: text he has not saved is never written over, and what
/// was written on disk is never written over by his text, unless he says so.
public struct FileConflict: Equatable, Sendable {
    /// A change on disk that waits for him, because he has unsaved text in the file.
    public struct Incoming: Equatable, Sendable {
        public var text: String
        /// The agent that wrote it, or nil where it changed on disk some other way.
        public var agent: String?

        public init(text: String, agent: String?) {
            self.text = text
            self.agent = agent
        }
    }

    public enum Event: Equatable, Sendable {
        /// He changed the text in the editor.
        case typed
        /// His text is the saved text again, as after an undo.
        case untyped
        /// The file on disk has another text now.
        case diskChanged(text: String, agent: String?)
        case diskDeleted
        /// He pressed Command S, or stopped typing for a moment (`byKey` false).
        case saveAsked(byKey: Bool)
        /// His text is on disk.
        case saved
        case takeTheirs
        case keepMine
        case showDiff
        case hideDiff
    }

    public enum Effect: Equatable, Sendable {
        /// The change goes into the editor at once, live.
        case apply(text: String, agent: String?)
        /// The editor's text is replaced by this, as one step he can undo.
        case replaceEditor(String)
        /// His text is written to disk.
        case write
        /// The bar is up and he has to choose first: it is pointed at.
        case nudge
        /// His text and this one are shown side by side.
        case compare(theirs: String)
        case endCompare
    }

    /// Whether the editor holds text that is not on disk.
    public private(set) var dirty = false
    public private(set) var incoming: Incoming?
    /// The file is gone from the disk.
    public private(set) var gone = false
    public private(set) var comparing = false

    public init() {}

    /// Whether the bar that asks him to choose is shown.
    public var asks: Bool { incoming != nil || gone }

    public mutating func take(_ event: Event) -> [Effect] {
        switch event {
        case .typed:
            dirty = true
            return []
        case .untyped:
            dirty = false
            // What waited because of his text can go in now. A file that is gone stays gone.
            guard let held = incoming, !gone else { return [] }
            incoming = nil
            let ended: [Effect] = comparing ? [.endCompare] : []
            comparing = false
            return ended + [.apply(text: held.text, agent: held.agent)]
        case let .diskChanged(text, agent):
            gone = false
            // Over text he has not saved nothing is written: it waits. A newer change
            // takes the place of one that waits already.
            if dirty {
                incoming = Incoming(text: text, agent: agent)
                return comparing ? [.compare(theirs: text)] : []
            }
            return [.apply(text: text, agent: agent)]
        case .diskDeleted:
            gone = true
            incoming = nil
            let ended: [Effect] = comparing ? [.endCompare] : []
            comparing = false
            return ended
        case let .saveAsked(byKey):
            // A file that is gone is written again only by the bar's own button.
            if asks { return byKey ? [.nudge] : [] }
            return dirty ? [.write] : []
        case .saved:
            dirty = false
            gone = false
            return []
        case .takeTheirs:
            guard let held = incoming else { return [] }
            incoming = nil
            dirty = false
            let ended: [Effect] = comparing ? [.endCompare] : []
            comparing = false
            return ended + [.replaceEditor(held.text)]
        case .keepMine:
            guard asks else { return [] }
            incoming = nil
            gone = false
            let ended: [Effect] = comparing ? [.endCompare] : []
            comparing = false
            return ended + [.write]
        case .showDiff:
            guard let held = incoming, !comparing else { return [] }
            comparing = true
            return [.compare(theirs: held.text)]
        case .hideDiff:
            guard comparing else { return [] }
            comparing = false
            return [.endCompare]
        }
    }

    /// The runtime said who wrote the change that waits, a moment after it was seen.
    public mutating func named(_ agent: String) {
        if incoming != nil, incoming?.agent == nil { incoming?.agent = agent }
    }

    /// What the bar says, or nil where there is none.
    public func words(file: String) -> String? {
        if gone { return dirty ? "\(file) was deleted on disk. Your text is still here." : "\(file) was deleted on disk." }
        guard let incoming else { return nil }
        return incoming.agent.map { "\($0) changed this file while you have text in it that is not saved." }
            ?? "This file changed on disk while you have text in it that is not saved."
    }
}

/// Lines of a file he points the orchestrator at: the entry box shows it as a chip
/// and the message names it as `path:first-last`, which Claude Code reads as lines.
public enum FileReference {
    public static func make(path: String, from: Int, to: Int) -> String {
        from == to ? "\(path):\(from)" : "\(path):\(min(from, to))-\(max(from, to))"
    }

    /// The file of a reference and its lines, or nil for a plain path.
    public static func parse(_ reference: String) -> (path: String, lines: String)? {
        guard let colon = reference.lastIndex(of: ":") else { return nil }
        let lines = reference[reference.index(after: colon)...]
        guard !lines.isEmpty, lines.allSatisfy({ $0.isNumber || $0 == "-" }), lines.first?.isNumber == true else { return nil }
        return (String(reference[..<colon]), String(lines))
    }
}
