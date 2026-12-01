import Foundation

/// JSON as it is written, so that one value can change and nothing else does:
/// not the order, not the spaces, not a number's form.
public struct JSONText {
    public enum Problem: Error, Equatable { case invalid, unexpected }

    private struct Member { let key: String; let start: Int; let value: Int }
    private final class Node {
        let start: Int
        var end = 0
        var members: [Member] = []
        var children: [Node] = []
        var isObject = false
        init(_ start: Int) { self.start = start }
    }

    private let bytes: [UInt8]
    private let root: Node
    public var text: String { String(decoding: bytes, as: UTF8.self) }
    public let value: Any

    public init(_ text: String) throws {
        bytes = Array(text.utf8)
        guard let value = try? JSONSerialization.jsonObject(with: Data(bytes)), value is [String: Any] else { throw Problem.invalid }
        self.value = value
        var scan = Scan(bytes: bytes)
        root = try scan.value(0)
        scan.space()
        guard scan.at == bytes.count else { throw Problem.invalid }
    }

    private struct Scan {
        let bytes: [UInt8]
        var at = 0

        mutating func space() { while at < bytes.count, [9, 10, 13, 32].contains(bytes[at]) { at += 1 } }

        private mutating func take(_ byte: UInt8) throws {
            guard at < bytes.count, bytes[at] == byte else { throw Problem.invalid }
            at += 1
        }

        private mutating func string() throws -> String {
            let start = at
            try take(34)
            while at < bytes.count, bytes[at] != 34 { at += bytes[at] == 92 ? 2 : 1 }
            try take(34)
            guard let text = try? JSONSerialization.jsonObject(with: Data(bytes[start..<at]), options: .fragmentsAllowed) as? String
            else { throw Problem.invalid }
            return text
        }

        mutating func value(_ depth: Int) throws -> Node {
            space()
            guard depth < 200, at < bytes.count else { throw Problem.invalid }
            let node = Node(at)
            switch bytes[at] {
            case 123:
                node.isObject = true
                at += 1
                space()
                var seen = Set<String>()
                while at < bytes.count, bytes[at] != 125 {
                    if !node.members.isEmpty { try take(44); space() }
                    let start = at
                    let key = try string()
                    // Twice the same key, so which one counts is a guess.
                    guard seen.insert(key).inserted else { throw Problem.unexpected }
                    space()
                    try take(58)
                    node.members.append(Member(key: key, start: start, value: node.children.count))
                    node.children.append(try value(depth + 1))
                    space()
                }
                try take(125)
            case 91:
                at += 1
                space()
                while at < bytes.count, bytes[at] != 93 {
                    if !node.children.isEmpty { try take(44) }
                    node.children.append(try value(depth + 1))
                    space()
                }
                try take(93)
            case 34: _ = try string()
            default:
                while at < bytes.count, !([44, 93, 125, 9, 10, 13, 32] as [UInt8]).contains(bytes[at]) { at += 1 }
                guard at > node.start else { throw Problem.invalid }
            }
            node.end = at
            return node
        }
    }

    /// The text with a boolean or a string at this place.
    public func setting(_ path: [String], to new: Any) throws -> String {
        var node = root
        var rest = path[...]
        while let key = rest.first, node.isObject, let member = node.members.first(where: { $0.key == key }) {
            node = node.children[member.value]
            rest = rest.dropFirst()
        }
        var out = bytes
        if rest.isEmpty {
            out.replaceSubrange(node.start..<node.end, with: Array(try Self.written(new).utf8))
        } else {
            guard node.isObject else { throw Problem.unexpected }
            let outer = indent(of: node.start)
            let inner = node.members.first.flatMap { ownLine($0.start) } ?? outer + "  "
            let step = inner.hasPrefix(outer) && inner.count > outer.count ? String(inner.dropFirst(outer.count)) : "  "
            var lines = "\(inner)\(try Self.written(rest.first!)): "
            var depth = inner
            for key in rest.dropFirst() {
                depth += step
                lines += "{\n\(depth)\(try Self.written(key)): "
            }
            lines += try Self.written(new)
            for _ in rest.dropFirst() {
                depth = String(depth.dropLast(step.count))
                lines += "\n\(depth)}"
            }
            if let last = node.children.last {
                out.insert(contentsOf: Array((",\n" + lines).utf8), at: last.end)
            } else {
                out.replaceSubrange(node.start..<node.end, with: Array("{\n\(lines)\n\(outer)}".utf8))
            }
        }
        return try checked(out, path) { _ in new }
    }

    /// The text without this member.
    public func removing(_ path: [String]) throws -> String {
        var node = root
        for key in path.dropLast() {
            guard let member = node.members.first(where: { $0.key == key }) else { return text }
            node = node.children[member.value]
        }
        guard let index = node.members.firstIndex(where: { $0.key == path.last }) else { return text }
        var out = bytes
        if node.members.count == 1 {
            out.replaceSubrange(node.start..<node.end, with: Array("{}".utf8))
        } else if index > 0 {
            out.removeSubrange(node.children[index - 1].end..<node.children[index].end)
        } else {
            out.removeSubrange(node.members[0].start..<node.members[1].start)
        }
        return try checked(out, path) { _ in nil }
    }

    /// What was written has to mean what was meant.
    private func checked(_ out: [UInt8], _ path: [String], _ change: (Any?) -> Any?) throws -> String {
        func changed(_ value: Any?, _ rest: ArraySlice<String>) -> Any? {
            guard let key = rest.first else { return change(value) }
            var object = value as? [String: Any] ?? [:]
            object[key] = changed(object[key], rest.dropFirst())
            return object
        }
        let want = changed(value, path[...]) as? NSDictionary
        let got = try? JSONSerialization.jsonObject(with: Data(out)) as? NSDictionary
        guard let want, let got, want.isEqual(got) else { throw Problem.unexpected }
        return String(decoding: out, as: UTF8.self)
    }

    private static func written(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    private func indent(of at: Int) -> String {
        var start = at
        while start > 0, bytes[start - 1] != 10 { start -= 1 }
        return String(decoding: bytes[start...].prefix { $0 == 32 || $0 == 9 }, as: UTF8.self)
    }

    /// The indent of what is first on its line.
    private func ownLine(_ at: Int) -> String? {
        let indent = indent(of: at)
        var start = at
        while start > 0, bytes[start - 1] != 10 { start -= 1 }
        return start + indent.utf8.count == at ? indent : nil
    }
}
