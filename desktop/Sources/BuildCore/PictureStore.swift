import Foundation

/// Pictures the person pasted into a message. The message names the file, so it
/// goes to the orchestrator as one prompt like any other.
public struct PictureStore: Sendable {
    /// What nobody asked for again after this is removed.
    public static let keeps: TimeInterval = 7 * 24 * 3600
    public static let largest = 20_000_000

    private let folder: URL

    /// A folder without a space in its path, beside the runtime.
    public init(directory: URL) { folder = directory.appendingPathComponent("pictures") }

    /// The path of a file only its person can read.
    public func add(png: Data, now: Date = Date()) throws -> String {
        guard !png.isEmpty, png.count <= Self.largest else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        removeOld(now)
        let name = "picture-\(Int(now.timeIntervalSince1970 * 1000))-\(UInt32.random(in: 0...UInt32.max)).png"
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: file.path, contents: png, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return file.path
    }

    private func removeOld(_ now: Date) {
        let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files ?? [] where file.lastPathComponent.hasPrefix("picture-") {
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, now.timeIntervalSince(changed) > Self.keeps { try? FileManager.default.removeItem(at: file) }
        }
    }
}
