import Foundation

/// A message to the orchestrator with the files that go before it. In the queue and
/// in the file that keeps what was written it stays one string: each file a line of
/// its own that starts with the mark, then the text. The mark is taken out of what
/// the person wrote, so their text never reads as a file.
public struct Outgoing: Equatable, Sendable {
    public static let mark: Character = "\u{FFFC}"
    public var files: [String]
    public var text: String

    public init(files: [String] = [], text: String) {
        self.files = files
        self.text = text
    }

    public init(_ encoded: String) {
        var lines = encoded.split(separator: "\n", omittingEmptySubsequences: false)
        var files: [String] = []
        while let first = lines.first, first.first == Self.mark {
            files.append(String(first.dropFirst()))
            lines.removeFirst()
        }
        self.init(files: files, text: lines.joined(separator: "\n"))
    }

    public var encoded: String {
        let text = text.filter { $0 != Self.mark }
        let files = files.map { $0.filter { $0 != Self.mark && $0 != "\n" } }.filter { !$0.isEmpty }
        return (files.map { String(Self.mark) + $0 } + (text.isEmpty && !files.isEmpty ? [] : [text])).joined(separator: "\n")
    }

    public var isEmpty: Bool { files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Several put together, as when what was queued goes back to the bar: all the
    /// files, and each text a line of its own.
    public static func joined(_ encoded: [String]) -> Outgoing {
        let all = encoded.map(Outgoing.init)
        var files: [String] = []
        for file in all.flatMap(\.files) where !files.contains(file) { files.append(file) }
        return Outgoing(files: files, text: all.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}
