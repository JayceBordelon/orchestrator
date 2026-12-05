import Foundation

/// What is sent between master and agents, as light on strands. Only real
/// entries of the journal become a pulse.
public struct Pulse: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable { case spawn, prompt, answer, message, question, report, failure, read, close }
    public enum End: Hashable, Sendable {
        case master
        case agent(String)
        /// The message bar, up either side of the orchestrator.
        case personLeft, personRight
    }

    public let id: UInt64
    public var from: End
    public var to: End
    public var kind: Kind
    /// The part of the strand that is lit, 0 to 1. Longer means more was said.
    public var length: Double

    public init(id: UInt64, from: End, to: End, kind: Kind, length: Double) {
        self.id = id
        self.from = from
        self.to = to
        self.kind = kind
        self.length = length
    }

    /// Seconds from one end to the other.
    public var duration: Double {
        switch kind {
        case .spawn: 2.0
        case .message: 3.0
        default: 2.6
        }
    }

    public var isFaint: Bool { kind == .read }
}

public enum Traffic {
    /// 60 characters are a short stream, a page is the longest.
    public static func length(_ text: String?) -> Double {
        let count = Double(text?.count ?? 0)
        return 0.15 + 0.27 * min(1, log2(1 + count / 60) / 5)
    }

    public static func pulse(
        _ entry: JournalEntry, master: String?, failed: Set<String> = []
    ) -> Pulse? {
        guard entry.paneID != master else { return message(entry, master: master) }
        let agent = Pulse.End.agent(entry.paneID)
        func end(_ id: String?) -> Pulse.End { id.map { $0 == master ? .master : .agent($0) } ?? .master }
        let sender = end(entry.fromPaneID)
        switch entry.kind {
        case .spawned:
            return Pulse(id: entry.seq, from: end(entry.parentPaneID), to: agent, kind: .spawn, length: 1)
        case .prompted:
            guard sender != agent else { return nil }
            return Pulse(
                id: entry.seq, from: sender, to: agent, kind: sender == .master ? .prompt : .message,
                length: length(entry.text))
        // Only what the orchestrator passed on comes from it.
        case .answered where entry.source ?? .orchestrator != .orchestrator: return nil
        case .answered: return Pulse(id: entry.seq, from: .master, to: agent, kind: .answer, length: 0.16)
        case .asked: return Pulse(id: entry.seq, from: agent, to: .master, kind: .question, length: 0.25)
        case .finished:
            let bad = failed.contains(entry.paneID)
            return Pulse(
                id: entry.seq, from: agent, to: .master, kind: bad ? .failure : .report, length: 0.3)
        // What was read travels from its owner to the reader.
        case .read: return Pulse(id: entry.seq, from: agent, to: sender, kind: .read, length: 0.12)
        case .closed: return Pulse(id: entry.seq, from: .master, to: agent, kind: .close, length: 0.15)
        // It moved on, which is a word to the orchestrator.
        case .progress: return Pulse(id: entry.seq, from: agent, to: .master, kind: .read, length: 0.14)
        // It told the orchestrator that it stands still.
        case .stands: return Pulse(id: entry.seq, from: agent, to: .master, kind: .question, length: 0.2)
        // A written file is seen in the editor, not as light between agents.
        case .working, .started, .attached, .awake, .server, .edited, .ide, .other: return nil
        }
    }

    /// An agent that writes to master.
    private static func message(_ entry: JournalEntry, master: String?) -> Pulse? {
        guard entry.kind == .prompted, let from = entry.fromPaneID, from != master else { return nil }
        return Pulse(
            id: entry.seq, from: .agent(from), to: .master, kind: .message, length: length(entry.text))
    }
}

/// The pulses that move now. At most eight. What is sent on the same way at the
/// same time is one longer stream, the rest waits its turn.
public struct PulseQueue {
    public static let most = 8
    static let patience = 24

    public struct Moving: Equatable {
        public var pulse: Pulse
        public var start: Double

        public init(pulse: Pulse, start: Double) {
            self.pulse = pulse
            self.start = start
        }
    }

    public private(set) var alive: [Moving] = []
    public private(set) var waiting: [Pulse] = []

    public init() {}

    public var isEmpty: Bool { alive.isEmpty && waiting.isEmpty }

    public mutating func add(_ pulse: Pulse, at now: Double) {
        drop(at: now)
        func same(_ other: Pulse) -> Bool {
            other.from == pulse.from && other.to == pulse.to && other.kind == pulse.kind
        }
        if let index = alive.firstIndex(where: { same($0.pulse) && now - $0.start < 0.3 }) {
            alive[index].pulse.length = min(0.6, max(alive[index].pulse.length, alive[index].pulse.length * 0.6 + pulse.length))
        } else if alive.count < Self.most {
            alive.append(Moving(pulse: pulse, start: now))
        } else if let index = waiting.firstIndex(where: same) {
            waiting[index].length = min(0.6, waiting[index].length + pulse.length * 0.5)
        } else if !pulse.isFaint, waiting.count < Self.patience {
            waiting.append(pulse)
        }
    }

    /// Only for pictures of one moment.
    public mutating func set(_ moving: [Moving]) { alive = moving }

    /// Takes what arrived off and lets the next ones go.
    public mutating func drop(at now: Double) {
        alive.removeAll { now - $0.start > $0.pulse.duration + 0.35 }
        while alive.count < Self.most, !waiting.isEmpty {
            alive.append(Moving(pulse: waiting.removeFirst(), start: now))
        }
    }

    /// A strand that lost its agent carries nothing.
    public mutating func keep(_ ends: Set<String>) {
        func here(_ end: Pulse.End) -> Bool {
            guard case let .agent(id) = end else { return true }
            return ends.contains(id)
        }
        alive.removeAll { !here($0.pulse.from) || !here($0.pulse.to) }
        waiting.removeAll { !here($0.from) || !here($0.to) }
    }
}
