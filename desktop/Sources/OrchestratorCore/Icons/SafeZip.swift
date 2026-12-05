import Compression
import Foundation

/// Reads a zip that came from a network (a .vsix) without trusting it: every name is
/// checked before anything is written, sizes are bounded, links, encryption and zip64 are
/// refused, and every file's checksum must hold. Nothing in it is ever run.
public enum SafeZip {
    public struct Limits: Sendable {
        public var archive = 64 << 20
        public var entries = 20_000
        public var entry = 16 << 20
        public var total = 160 << 20
        /// The most a file may grow when it is unpacked, against bombs.
        public var ratio = 400
        public init() {}
    }

    public struct Entry: Sendable, Equatable {
        public var name: String
        public var method: UInt16
        public var crc: UInt32
        public var compressed: Int
        public var size: Int
        var local: Int
        public var isFolder: Bool { name.hasSuffix("/") }
    }

    public enum Failure: Error, Equatable {
        case notAZip
        case tooBig
        case tooMany
        case unsafeName(String)
        case link(String)
        case encrypted(String)
        case unsupported(String)
        case corrupt(String)
    }

    /// What the archive holds, after every name and size is checked.
    public static func entries(_ data: Data, limits: Limits = Limits()) throws -> [Entry] {
        guard data.count <= limits.archive else { throw Failure.tooBig }
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw Failure.notAZip }
        // The end record is in the last 64 KB and 22 bytes.
        var end = -1
        var at = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        while at >= floor {
            if u32(bytes, at) == 0x0605_4B50 { end = at; break }
            at -= 1
        }
        guard end >= 0 else { throw Failure.notAZip }
        let count = Int(u16(bytes, end + 10)), size = Int(u32(bytes, end + 12)), start = Int(u32(bytes, end + 16))
        if count == 0xFFFF || size == 0xFFFF_FFFF || start == 0xFFFF_FFFF { throw Failure.unsupported("zip64") }
        guard count <= limits.entries else { throw Failure.tooMany }
        guard start + size <= end else { throw Failure.corrupt("the directory") }
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var total = 0
        var seen = Set<String>()
        var p = start
        for _ in 0..<count {
            guard p + 46 <= end, u32(bytes, p) == 0x0201_4B50 else { throw Failure.corrupt("the directory") }
            let flags = u16(bytes, p + 8), method = u16(bytes, p + 10), crc = u32(bytes, p + 16)
            let compressed = Int(u32(bytes, p + 20)), plain = Int(u32(bytes, p + 24))
            let nameLength = Int(u16(bytes, p + 28)), extra = Int(u16(bytes, p + 30)), comment = Int(u16(bytes, p + 32))
            let made = u16(bytes, p + 4) >> 8, external = u32(bytes, p + 38), local = Int(u32(bytes, p + 42))
            guard p + 46 + nameLength <= end else { throw Failure.corrupt("a name") }
            guard let name = String(bytes: bytes[(p + 46)..<(p + 46 + nameLength)], encoding: .utf8) else { throw Failure.unsafeName("?") }
            guard isSafe(name) else { throw Failure.unsafeName(name) }
            // Unix made, a link by its mode.
            if made == 3, (external >> 16) & 0o170000 == 0o120000 { throw Failure.link(name) }
            if flags & 1 != 0 { throw Failure.encrypted(name) }
            guard method == 0 || method == 8 else { throw Failure.unsupported("method \(method) of \(name)") }
            if compressed == 0xFFFF_FFFF || plain == 0xFFFF_FFFF || local == 0xFFFF_FFFF { throw Failure.unsupported("zip64") }
            guard plain <= limits.entry else { throw Failure.tooBig }
            guard plain <= max(compressed, 1) * limits.ratio else { throw Failure.tooBig }
            total += plain
            guard total <= limits.total else { throw Failure.tooBig }
            // Two entries of one name, in any case, could overwrite each other.
            guard seen.insert(name.lowercased()).inserted else { throw Failure.unsafeName(name) }
            entries.append(Entry(name: name, method: method, crc: crc, compressed: compressed, size: plain, local: local))
            p += 46 + nameLength + extra + comment
        }
        return entries
    }

    /// A name that stays inside the folder it is unpacked into.
    public static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count < 1024, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        if name.count >= 2, name.dropFirst().first == ":" { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            if part == "." || part == ".." { return false }
            // Only a folder's name ends in an empty part.
            if part.isEmpty, index != parts.count - 1 { return false }
            if part.unicodeScalars.contains(where: { $0.value < 0x20 }) { return false }
        }
        return true
    }

    /// The bytes of one file, checked against its size and checksum.
    public static func read(_ entry: Entry, in data: Data) throws -> Data {
        let bytes = data
        let p = bytes.startIndex + entry.local
        guard entry.local + 30 <= bytes.count, u32(bytes, p) == 0x0403_4B50 else { throw Failure.corrupt(entry.name) }
        let start = p + 30 + Int(u16(bytes, p + 26)) + Int(u16(bytes, p + 28))
        guard start - bytes.startIndex + entry.compressed <= bytes.count else { throw Failure.corrupt(entry.name) }
        let packed = bytes[start..<(start + entry.compressed)]
        let plain: Data
        if entry.method == 0 {
            guard entry.compressed == entry.size else { throw Failure.corrupt(entry.name) }
            plain = Data(packed)
        } else {
            plain = try inflate(Data(packed), size: entry.size, name: entry.name)
        }
        guard CRC32.of(plain) == entry.crc else { throw Failure.corrupt(entry.name) }
        return plain
    }

    /// Unpacks the files `keep` takes into `folder`, which must not exist yet. Gives the names written.
    @discardableResult
    public static func extract(_ data: Data, to folder: URL, limits: Limits = Limits(), keep: (String) -> Bool) throws -> [String] {
        let entries = try entries(data, limits: limits)
        let fm = FileManager.default
        try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        // Both sides are compared as they are on disk, with every link resolved, so a
        // folder under /private/tmp or /var (which name themselves /tmp and /var once
        // they exist) is compared with itself.
        let root = folder.resolvingSymlinksInPath().path + "/"
        var written: [String] = []
        for entry in entries where !entry.isFolder && keep(entry.name) {
            let url = folder.appendingPathComponent(entry.name)
            let bytes = try read(entry, in: data)
            let parent = url.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            guard (parent.resolvingSymlinksInPath().path + "/").hasPrefix(root) else { throw Failure.unsafeName(entry.name) }
            // Plain files only, never one that could be run.
            guard fm.createFile(atPath: url.path, contents: bytes, attributes: [.posixPermissions: 0o644]) else { throw Failure.corrupt(entry.name) }
            written.append(entry.name)
        }
        return written
    }

    static func inflate(_ packed: Data, size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let made = out.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int in
            packed.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = target.bindMemory(to: UInt8.self).baseAddress, let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // Apple's zlib is raw deflate, as a zip has it.
                return compression_decode_buffer(to, size, from, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard made == size else { throw Failure.corrupt(name) }
        return out
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
    private static func u16(_ b: Data, _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: Data, _ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
}

/// The checksum a zip keeps of every file.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func of(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}
