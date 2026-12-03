import Foundation

/// A text as the editor holds it: the lines between its line ends. A line end is a
/// line feed, with or without a carriage return before it. A text that ends in a line
/// end has an empty last line, so every text has at least one line.
public struct TextLines: Equatable, Sendable {
    public var lines: [String]
    /// Whether most of its line ends have a carriage return.
    public var crlf: Bool
    /// A carriage return that is no part of a line end. The editor would break the
    /// line there, so such a text is given to it whole and never in hunks.
    public var hasLoneReturn: Bool

    public init(_ text: String) {
        var lines: [String] = []
        var returns = 0, feeds = 0, lone = false
        var text = text
        text.withUTF8 { bytes in
            let count = bytes.count
            guard let base = bytes.baseAddress else {
                lines = [""]
                return
            }
            var start = 0
            while start <= count {
                let found = memchr(base + start, 0x0A, count - start).map { base.distance(to: $0.assumingMemoryBound(to: UInt8.self)) }
                var end = found ?? count
                if found != nil {
                    feeds += 1
                    if end > start, base[end - 1] == 0x0D {
                        returns += 1
                        end -= 1
                    }
                }
                if !lone, end > start, memchr(base + start, 0x0D, end - start) != nil { lone = true }
                lines.append(String(decoding: UnsafeBufferPointer(start: base + start, count: end - start), as: UTF8.self))
                guard let found else { break }
                start = found + 1
            }
        }
        self.lines = lines
        crlf = returns * 2 > feeds
        hasLoneReturn = lone
    }

    public init(lines: [String], crlf: Bool = false) {
        self.lines = lines.isEmpty ? [""] : lines
        self.crlf = crlf
        hasLoneReturn = false
    }

    /// The text again, with one kind of line end throughout.
    public var text: String { lines.joined(separator: crlf ? "\r\n" : "\n") }

    /// The lines after hunks were put in. Hunks are in lines of the text before, in
    /// order, and do not overlap. Nil where a hunk does not fit.
    public func applying(_ edits: [LineEdit]) -> [String]? {
        var out: [String] = []
        out.reserveCapacity(lines.count)
        var at = 0
        for edit in edits {
            guard edit.start >= at, edit.remove >= 0, edit.start + edit.remove <= lines.count else { return nil }
            out.append(contentsOf: lines[at..<edit.start])
            out.append(contentsOf: edit.lines)
            at = edit.start + edit.remove
        }
        out.append(contentsOf: lines[at...])
        return out
    }
}

/// What changed between two texts, as hunks of lines for the editor.
public enum LineDiff {
    public struct Result: Equatable, Sendable {
        public var edits: [LineEdit]
        /// How many lines the text before has, which the hunks were made against.
        public var base: Int
        /// How many lines the text after has.
        public var lines: Int
        /// Whether the kind of line end changed, which no hunk says.
        public var endsChanged: Bool
        /// The editor must take the text whole: hunks can not say this change.
        public var whole: Bool
        /// The last line of the text after that a hunk touched, from 1. Nil with no hunk.
        public var lastLine: Int?
    }

    /// The most steps the search for the shortest change takes before it settles for
    /// one hunk over everything between the first and the last difference.
    static let mostSteps = 4_000_000
    static let mostDistance = 1200

    public static func edits(from old: String, to new: String) -> Result {
        var old = old, new = new
        return old.withUTF8 { a in new.withUTF8 { b in edits(a, b) } }
    }

    /// One line of a text: where it starts, and how long it is without its line end.
    private struct Line {
        var start: Int
        var count: Int
    }

    private static func edits(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Result {
        let empty = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { empty.deallocate() }
        let pa = a.baseAddress ?? UnsafePointer(empty), pb = b.baseAddress ?? UnsafePointer(empty)
        let na = a.count, nb = b.count

        // What both begin with, up to the end of its last whole line.
        var prefix = same(pa, pb, min(na, nb))
        while prefix > 0, pa[prefix - 1] != 0x0A { prefix -= 1 }
        // What both end with, from the start of a line in both.
        let most = min(na, nb) - prefix
        var suffix = sameBack(pa + na, pb + nb, most)
        func startsLine(_ s: Int) -> Bool {
            let ia = na - s, ib = nb - s
            return (ia == 0 || pa[ia - 1] == 0x0A) && (ib == 0 || pb[ib - 1] == 0x0A)
        }
        if suffix > 0, !startsLine(suffix) {
            // After the next line end in what they share, both are at the start of a line.
            let from = na - suffix
            if let found = memchr(pa + from, 0x0A, suffix) {
                suffix -= pa.distance(to: found.assumingMemoryBound(to: UInt8.self)) - from + 1
            } else {
                suffix = 0
            }
        }
        // A carriage return left of the cut belongs to a line end that the cut split.
        let before = countLines(pa, prefix)
        let oldMiddle = lines(pa + prefix, na - prefix - suffix, toEnd: suffix == 0)
        let newMiddle = lines(pb + prefix, nb - prefix - suffix, toEnd: suffix == 0)
        let after = suffix > 0 ? countLines(pa + (na - suffix), suffix) + 1 : 0
        let base = before + oldMiddle.count + after
        let total = before + newMiddle.count + after

        let ma = pa + prefix, mb = pb + prefix
        func equal(_ x: Int, _ y: Int) -> Bool {
            let l = oldMiddle[x], r = newMiddle[y]
            return l.count == r.count && (l.count == 0 || memcmp(ma + l.start, mb + r.start, l.count) == 0)
        }
        func text(_ line: Line) -> String { String(decoding: UnsafeBufferPointer(start: mb + line.start, count: line.count), as: UTF8.self) }

        var edits: [LineEdit] = []
        let script = shortest(oldMiddle.count, newMiddle.count, equal)
        if let script {
            // Runs of lines that go and come, next to each other, are one hunk.
            var x = 0, y = 0, index = 0
            while index < script.count {
                let (keepX, keepY) = script[index]
                // From (x, y) to (keepX, keepY) lines go and come, then one line is kept.
                if keepX > x || keepY > y {
                    edits.append(LineEdit(start: before + x, remove: keepX - x, lines: newMiddle[y..<keepY].map(text)))
                }
                x = keepX + 1
                y = keepY + 1
                index += 1
            }
            if x < oldMiddle.count || y < newMiddle.count {
                edits.append(LineEdit(start: before + x, remove: oldMiddle.count - x, lines: newMiddle[min(y, newMiddle.count)...].map(text)))
            }
        } else if !oldMiddle.isEmpty || !newMiddle.isEmpty {
            edits.append(LineEdit(start: before, remove: oldMiddle.count, lines: newMiddle.map(text)))
        }

        var last: Int?
        var shift = 0
        for edit in edits {
            last = edit.lines.isEmpty ? min(edit.start + shift + 1, total) : edit.start + shift + edit.lines.count
            shift += edit.lines.count - edit.remove
        }
        let endsA = ends(pa, na), endsB = ends(pb, nb)
        return Result(
            edits: edits, base: base, lines: total, endsChanged: endsA.crlf != endsB.crlf && endsB.feeds > 0,
            whole: endsA.lone || endsB.lone, lastLine: last)
    }

    /// How many bytes two texts share from their start.
    private static func same(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ count: Int) -> Int {
        var at = 0
        let block = 4096
        while at + block <= count, memcmp(a + at, b + at, block) == 0 { at += block }
        while at < count, a[at] == b[at] { at += 1 }
        return at
    }

    /// How many bytes two texts share before their ends.
    private static func sameBack(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ count: Int) -> Int {
        var at = 0
        let block = 4096
        while at + block <= count {
            let from = at + block
            let left: UnsafePointer<UInt8> = a - from, right: UnsafePointer<UInt8> = b - from
            guard memcmp(left, right, block) == 0 else { break }
            at += block
        }
        while at < count {
            let left: UnsafePointer<UInt8> = a - (at + 1), right: UnsafePointer<UInt8> = b - (at + 1)
            guard left.pointee == right.pointee else { break }
            at += 1
        }
        return at
    }

    private static func countLines(_ text: UnsafePointer<UInt8>, _ count: Int) -> Int {
        var found = 0, at = 0
        while at < count, let next = memchr(text + at, 0x0A, count - at) {
            found += 1
            at = text.distance(to: next.assumingMemoryBound(to: UInt8.self)) + 1
        }
        return found
    }

    /// The lines of a part of a text. A part that reaches the end of the text has the
    /// last line too, which no line end closes.
    private static func lines(_ text: UnsafePointer<UInt8>, _ count: Int, toEnd: Bool) -> [Line] {
        var out: [Line] = []
        var start = 0
        while start < count, let next = memchr(text + start, 0x0A, count - start) {
            var end = text.distance(to: next.assumingMemoryBound(to: UInt8.self))
            let feed = end
            if end > start, text[end - 1] == 0x0D { end -= 1 }
            out.append(Line(start: start, count: end - start))
            start = feed + 1
        }
        if toEnd { out.append(Line(start: start, count: count - start)) }
        return out
    }

    private static func ends(_ text: UnsafePointer<UInt8>, _ count: Int) -> (crlf: Bool, feeds: Int, lone: Bool) {
        var feeds = 0, returns = 0, at = 0
        while at < count, let next = memchr(text + at, 0x0A, count - at) {
            let end = text.distance(to: next.assumingMemoryBound(to: UInt8.self))
            feeds += 1
            if end > 0, text[end - 1] == 0x0D { returns += 1 }
            at = end + 1
        }
        // Every carriage return that is no part of a line end.
        var all = 0
        at = 0
        while at < count, let next = memchr(text + at, 0x0D, count - at) {
            all += 1
            at = text.distance(to: next.assumingMemoryBound(to: UInt8.self)) + 1
        }
        return (returns * 2 > feeds, feeds, all > returns)
    }

    /// The lines that are kept in the shortest change from n lines to m lines, as pairs
    /// of their places before and after (Myers). Nil where the search would take too
    /// long, and for nothing to compare.
    private static func shortest(_ n: Int, _ m: Int, _ equal: (Int, Int) -> Bool) -> [(Int, Int)]? {
        if n == 0 || m == 0 { return n == 0 && m == 0 ? [] : nil }
        let limit = min(n + m, mostDistance)
        var steps = 0
        var trace: [[Int]] = []
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        let offset = limit + 1
        var found = -1
        search: for d in 0...limit {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            var k = -d
            while k <= d {
                var x: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1]
                } else {
                    x = v[offset + k - 1] + 1
                }
                var y = x - k
                while x < n, y < m, equal(x, y) {
                    x += 1
                    y += 1
                    steps += 1
                }
                steps += 1
                v[offset + k] = x
                if x >= n, y >= m {
                    found = d
                    break search
                }
                k += 2
            }
            if steps > mostSteps { return nil }
        }
        guard found >= 0 else { return nil }
        // Back along the way that was taken, collecting the lines that were kept.
        var kept: [(Int, Int)] = []
        var x = n, y = m
        var d = found
        while d > 0 {
            let row = trace[d]
            // row holds v before step d, for k from -d-1 to d+1.
            func at(_ k: Int) -> Int { row[k + d + 1] }
            let k = x - y
            let previous = (k == -d || (k != d && at(k - 1) < at(k + 1))) ? k + 1 : k - 1
            let px = at(previous), py = px - previous
            // The lines kept after this step's one change.
            while x > px, y > py {
                kept.append((x - 1, y - 1))
                x -= 1
                y -= 1
            }
            x = px
            y = py
            d -= 1
        }
        while x > 0, y > 0 {
            kept.append((x - 1, y - 1))
            x -= 1
            y -= 1
        }
        return kept.reversed()
    }
}
