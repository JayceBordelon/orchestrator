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

    public init(mode: Mode?) { self.mode = mode }

    enum CodingKeys: String, CodingKey {
        case mode, untilMs = "until_ms", display, lid, lidOnBattery = "lid_on_battery"
        case awakeNow = "awake_now", lidAvailable = "lid_available"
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
