import Foundation

/// Finds text in a long scrollback. Case does not matter, for any script.
public struct LineSearch: Sendable {
    public struct Match: Equatable, Sendable, Identifiable {
        /// Counted from the first line.
        public let line: Int
        public let text: String
        public var id: Int { line }
    }

    public let lines: [String]
    private let folded: [UInt8]
    /// Where each line ends in `folded`.
    private let ends: [Int]
    public static let most = 2000

    public init(_ text: String) {
        lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count + 1)
        var ends: [Int] = []
        ends.reserveCapacity(lines.count)
        for line in lines {
            if line.utf8.allSatisfy({ $0 < 128 }) {
                for byte in line.utf8 { bytes.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
            } else {
                bytes.append(contentsOf: Self.fold(line).utf8)
            }
            bytes.append(10)
            ends.append(bytes.count)
        }
        folded = bytes
        self.ends = ends
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The newest first, and how many there are in all.
    public func find(_ query: String) -> (matches: [Match], count: Int) {
        let needle = Array(Self.fold(query).utf8)
        guard !needle.isEmpty, !needle.contains(10), folded.count >= needle.count else { return ([], 0) }
        var found: [Int] = []
        folded.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                var at = 0
                var line = 0
                while at + pin.count <= hay.count,
                    let hit = memmem(hay.baseAddress! + at, hay.count - at, pin.baseAddress!, pin.count)
                {
                    let offset = hit - UnsafeMutableRawPointer(mutating: hay.baseAddress!)
                    while ends[line] <= offset { line += 1 }
                    found.append(line)
                    at = ends[line]
                }
            }
        }
        let matches = found.suffix(Self.most).reversed().map { Match(line: $0, text: lines[$0]) }
        return (Array(matches), found.count)
    }
}
