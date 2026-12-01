import Foundation

/// Whether the Mac stays awake: what is set, and what is held now.
public struct Awake: Equatable, Sendable, Decodable {
    public enum Mode: String, Sendable, CaseIterable {
        case off, whileWorking = "while_working", always, until
    }

    /// Nil when it is one of a newer runtime.
    public var mode: Mode?
    public var untilMs: UInt64?
    public var display = false
    public var lid = false
    public var lidOnBattery = false
    public var awakeNow = false
    public var lidAvailable = false
    public var lidNow = false
    /// It may still be held though it should not be.
    public var lidNotReleased = false
    /// Why what is chosen is not held, as the runtime says it.
    public var awakeWhy: String?
    public var lidWhy: String?
    /// Who works or waits for its own job.
    public var holders: [String] = []

    public init(mode: Mode?) { self.mode = mode }

    enum CodingKeys: String, CodingKey {
        case mode, untilMs = "until_ms", display, lid, lidOnBattery = "lid_on_battery"
        case awakeNow = "awake_now", lidAvailable = "lid_available"
        case lidNow = "lid_now", lidNotReleased = "lid_not_released", awakeWhy = "awake_why", lidWhy = "lid_why", holders
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = Mode(rawValue: try values.decode(String.self, forKey: .mode))
        untilMs = try values.decodeIfPresent(UInt64.self, forKey: .untilMs)
        display = try values.decode(Bool.self, forKey: .display)
        lid = try values.decode(Bool.self, forKey: .lid)
        lidOnBattery = try values.decode(Bool.self, forKey: .lidOnBattery)
        awakeNow = try values.decode(Bool.self, forKey: .awakeNow)
        lidAvailable = try values.decodeIfPresent(Bool.self, forKey: .lidAvailable) ?? false
        lidNow = try values.decodeIfPresent(Bool.self, forKey: .lidNow) ?? false
        lidNotReleased = try values.decodeIfPresent(Bool.self, forKey: .lidNotReleased) ?? false
        awakeWhy = try values.decodeIfPresent(String.self, forKey: .awakeWhy)
        lidWhy = try values.decodeIfPresent(String.self, forKey: .lidWhy)
        holders = try values.decodeIfPresent([String].self, forKey: .holders) ?? []
    }

    /// When it ends, if that is a time one can name.
    public var end: Date? {
        guard mode == .until, let untilMs, untilMs < 1 << 52 else { return nil }
        return Date(timeIntervalSince1970: Double(untilMs) / 1000)
    }
}

extension ApiClient {
    private struct Reply: Decodable { var awake: Awake }

    public func awake() async throws -> Awake {
        try JSONDecoder().decode(Reply.self, from: await call("awake.get")).awake
    }

    public func setAwake(_ change: [String: any Sendable]) async throws -> Awake {
        try JSONDecoder().decode(Reply.self, from: await call("awake.set", change)).awake
    }
}
