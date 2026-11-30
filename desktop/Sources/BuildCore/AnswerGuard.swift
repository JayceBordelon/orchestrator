import Foundation

/// Where an input came from, as far as the app can tell.
public struct InputSource: Equatable, Sendable {
    public enum Kind: String, Sendable { case click, key, none }

    public var kind: Kind
    /// Seconds since boot, like `NSEvent.timestamp`.
    public var pressedAt: TimeInterval
    public var releasedAt: TimeInterval
    public var isRepeat: Bool
    /// The process that made the event. 0 is the hardware.
    public var process: Int64
    public var appActive: Bool
    public var windowKey: Bool
    /// When the window last became the key window.
    public var keySince: TimeInterval
    /// When the user, by a click or a chosen command, put the focus here.
    public var focusSince: TimeInterval?

    public init(
        kind: Kind, pressedAt: TimeInterval, releasedAt: TimeInterval, isRepeat: Bool = false,
        process: Int64 = 0, appActive: Bool, windowKey: Bool, keySince: TimeInterval,
        focusSince: TimeInterval? = nil
    ) {
        self.kind = kind
        self.pressedAt = pressedAt
        self.releasedAt = releasedAt
        self.isRepeat = isRepeat
        self.process = process
        self.appActive = appActive
        self.windowKey = windowKey
        self.keySince = keySince
        self.focusSince = focusSince
    }

    public var description: String {
        String(
            format: "%@ pressed %.3f released %.3f repeat %d process %lld active %d key %d since %.3f focus %.3f",
            kind.rawValue, pressedAt, releasedAt, isRepeat ? 1 : 0, process, appActive ? 1 : 0,
            windowKey ? 1 : 0, keySince, focusSince ?? -1)
    }
}

/// The only judge of whether an input may reach an agent that asks something.
/// An answer needs a person who saw this question and meant this choice.
public struct AnswerGuard: Sendable {
    public static let minimumView: TimeInterval = 0.5

    public enum Verdict: Equatable, Sendable {
        case allowed
        case refused(String)
    }

    private struct Shown: Sendable {
        var fingerprint: String
        var since: TimeInterval
    }

    private var shown: [String: Shown] = [:]
    public init() {}

    /// Called with what is on screen. A changed question starts its time anew.
    public mutating func show(_ id: String, fingerprint: String, at time: TimeInterval) {
        if shown[id]?.fingerprint != fingerprint {
            shown[id] = Shown(fingerprint: fingerprint, since: time)
        }
    }

    /// A card that moved may have moved another choice under the pointer.
    public mutating func moved(_ id: String, at time: TimeInterval) {
        shown[id]?.since = time
    }

    public mutating func hide(_ id: String) { shown[id] = nil }

    /// All of the questions leave the screen, for example with the window.
    public mutating func hideAll() { shown.removeAll() }

    public func isShown(_ id: String) -> Bool { shown[id] != nil }

    public func judge(_ id: String, fingerprint: String, source: InputSource) -> Verdict {
        guard source.kind != .none else { return .refused("it was not a click or a key") }
        guard source.process == 0 else { return .refused("another program sent it") }
        guard !source.isRepeat else { return .refused("the key was held down") }
        guard source.appActive, source.windowKey else {
            return .refused("the window was not in front")
        }
        guard source.pressedAt >= source.keySince + Self.minimumView else {
            return .refused("the window had only just come to the front")
        }
        guard source.releasedAt >= source.pressedAt else { return .refused("the press was unclear") }
        guard let card = shown[id] else { return .refused("the question was not on screen") }
        guard card.fingerprint == fingerprint else { return .refused("the question changed") }
        guard source.pressedAt >= card.since + Self.minimumView else {
            return .refused("the question had only just appeared")
        }
        if source.kind == .key {
            guard let focus = source.focusSince, source.pressedAt >= focus + Self.minimumView else {
                return .refused("you had not chosen this terminal")
            }
        }
        return .allowed
    }
}
