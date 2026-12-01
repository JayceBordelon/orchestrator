import Darwin
import Foundation

/// What is in a file the app shows or edits.
public enum FileContent: Equatable, Sendable {
    case missing
    case text(String)
    case tooLarge(Int)
    /// Not text, not a file, or not ours to read, in words.
    case unreadable(String)

    public var text: String? { if case let .text(text) = self { text } else { nil } }
}

/// One change that was made, with all it takes to take it back.
public struct FileChange: Equatable, Sendable {
    public let url: URL
    public let before: Data?
    public let after: Data?
}

public enum SafeFileError: Error, Equatable {
    /// Someone else changed it meanwhile. What is there now is untouched.
    case changed(FileContent)
    case refused(String)
}

/// Reads and writes files that agents and editors change too. A write happens
/// whole or not at all, and only over what was read. What was there is kept.
public struct SafeFiles: Sendable {
    public static let limit = 1 << 20
    private let backups: URL
    public let mayWrite: Bool
    /// Called between the check and the swap, in tests.
    var meanwhile: (@Sendable () -> Void)?

    public init(backups: URL, mayWrite: Bool = true) {
        self.backups = backups
        self.mayWrite = mayWrite
    }

    // MARK: Read

    public static func read(_ url: URL, limit: Int = limit) -> FileContent {
        switch load(url, limit) {
        case let .success(data):
            guard let data else { return .missing }
            guard let text = String(data: data, encoding: .utf8), !data.contains(0) else {
                return .unreadable("This is not text.")
            }
            return .text(text)
        case let .failure(.tooLarge(size)): return .tooLarge(size)
        case let .failure(.other(why)): return .unreadable(why)
        }
    }

    private enum LoadError: Error { case tooLarge(Int), other(String) }

    /// Never waits on a pipe or a device, and never reads more than the limit.
    private static func load(_ url: URL, _ limit: Int) -> Result<Data?, LoadError> {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return errno == ENOENT || errno == ENOTDIR
                ? .success(nil)
                : .failure(.other(errno == EACCES || errno == EPERM ? "macOS does not let the app read it." : String(cString: strerror(errno))))
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .failure(.other("This is not a file."))
        }
        guard info.st_size <= limit else { return .failure(.tooLarge(Int(info.st_size))) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return .success(data) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.other(String(cString: strerror(errno))))
            }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit { return .failure(.tooLarge(data.count)) }
        }
    }

    // MARK: Write

    /// Puts `text` in place of `base`, or nothing in place of it. Nil stands for
    /// a file that is not there.
    public func write(_ url: URL, _ text: String?, over base: String?) throws -> FileChange {
        try put(url, text.map { Data($0.utf8) }, over: base.map { Data($0.utf8) })
    }

    /// Takes a change back, if nothing came after it.
    public func undo(_ change: FileChange) throws { _ = try put(change.url, change.before, over: change.after) }

    /// All of them, or none.
    public func write(_ parts: [(url: URL, text: String?, base: String?)]) throws -> [FileChange] {
        var made: [FileChange] = []
        do {
            for part in parts { made.append(try write(part.url, part.text, over: part.base)) }
        } catch {
            for change in made.reversed() { try? undo(change) }
            throw error
        }
        return made
    }

    private func put(_ link: URL, _ after: Data?, over before: Data?) throws -> FileChange {
        guard mayWrite else { throw SafeFileError.refused("Nothing is written in a test run.") }
        guard (after?.count ?? 0) <= Self.limit else { throw SafeFileError.refused("It is too long.") }
        // A link stays a link, what it leads to is written.
        let url = link.resolvingSymlinksInPath()
        func now() -> FileContent { Self.read(url) }
        guard case let .success(there) = Self.load(url, Self.limit), there == before else {
            throw SafeFileError.changed(now())
        }
        let change = FileChange(url: link, before: before, after: after)
        if before == after { return change }
        guard access(before == nil ? url.deletingLastPathComponent().path : url.path, W_OK) == 0 else {
            throw SafeFileError.refused("macOS does not let the app write it.")
        }
        let kept = try keep(before, of: url)
        let folder = url.deletingLastPathComponent()
        let fresh = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        if let after {
            try Self.create(fresh, after, like: before == nil ? nil : url)
        }
        meanwhile?()
        func done() { try? FileManager.default.removeItem(at: fresh) }
        switch (before, after) {
        case (nil, _?):
            // Only where still nothing is.
            guard renamex_np(fresh.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                done()
                if code == EEXIST { throw SafeFileError.changed(now()) }
                throw SafeFileError.refused(String(cString: strerror(code)))
            }
        case (let before?, _?):
            // The two trade places, then what came out is looked at. It is never
            // lost, whoever wrote in between.
            guard renamex_np(fresh.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
                let code = errno
                done()
                if code == ENOENT { throw SafeFileError.changed(now()) }
                throw SafeFileError.refused(String(cString: strerror(code)))
            }
            guard case .success(before) = Self.load(fresh, Self.limit) else {
                if renamex_np(fresh.path, url.path, UInt32(RENAME_SWAP)) == 0 { done() }
                throw SafeFileError.changed(now())
            }
            done()
        case (let before?, nil):
            guard Darwin.rename(url.path, fresh.path) == 0 else { throw SafeFileError.changed(now()) }
            guard case .success(before) = Self.load(fresh, Self.limit) else {
                _ = renamex_np(fresh.path, url.path, UInt32(RENAME_EXCL))
                throw SafeFileError.changed(now())
            }
            done()
        case (nil, nil): break
        }
        Log.shared.info("settings: wrote \(url.lastPathComponent), kept \(kept?.lastPathComponent ?? "nothing")")
        return change
    }

    /// On the disk before anything points to it, with the rights of the old one.
    private static func create(_ url: URL, _ data: Data, like old: URL?) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SafeFileError.refused(String(cString: strerror(errno))) }
        func fail() -> SafeFileError {
            let why = String(cString: strerror(errno))
            Darwin.close(descriptor)
            unlink(url.path)
            return .refused(why)
        }
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + sent, data.count - sent) }
            if count < 0 {
                if errno == EINTR { continue }
                throw fail()
            }
            sent += count
        }
        if let old {
            let from = Darwin.open(old.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if from >= 0 {
                fcopyfile(from, descriptor, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR))
                Darwin.close(from)
            }
        }
        guard fsync(descriptor) == 0 else { throw fail() }
        Darwin.close(descriptor)
    }

    /// What is replaced, where only the person can read it.
    private func keep(_ data: Data?, of url: URL) throws -> URL? {
        guard let data else { return nil }
        let manager = FileManager.default
        try manager.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let place = backups.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(4))-\(url.lastPathComponent)")
        try Self.create(place, data, like: nil)
        let all = (try? manager.contentsOfDirectory(atPath: backups.path))?.sorted() ?? []
        for old in all.dropLast(200) { try? manager.removeItem(at: backups.appendingPathComponent(old)) }
        return place
    }
}
