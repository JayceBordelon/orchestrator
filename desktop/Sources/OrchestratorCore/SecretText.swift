import Foundation

/// Text as it is read when secrets are looked for: without what a terminal colors or a
/// screen does not show, in plain letters, marks and spaces. Knows where it was.
struct SecretText {
    private(set) var bytes: [UInt8] = []
    /// Where each byte was, nil where nothing changed.
    private(set) var places: [Int32]?

    init(_ raw: UnsafeBufferPointer<UInt8>) {
        guard raw.contains(where: { $0 >= 0x80 || $0 == 0x1B }) else {
            bytes = Array(raw)
            return
        }
        var out: [UInt8] = [], at: [Int32] = []
        out.reserveCapacity(raw.count)
        at.reserveCapacity(raw.count + 1)
        var index = 0
        while index < raw.count {
            let byte = raw[index]
            if byte < 0x80 {
                if byte == 0x1B, let end = Self.color(raw, index) { index = end; continue }
                out.append(byte)
                at.append(Int32(index))
                index += 1
                continue
            }
            let wide = min(byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2, raw.count - index)
            var value = UInt32(byte & (wide == 2 ? 0x1F : wide == 3 ? 0x0F : 0x07))
            for next in 1..<max(wide, 2) where index + next < raw.count { value = value << 6 | UInt32(raw[index + next] & 0x3F) }
            switch Self.plain(value) {
            case .same:
                for next in 0..<wide {
                    out.append(raw[index + next])
                    at.append(Int32(index + next))
                }
            case let .one(letter):
                out.append(letter)
                at.append(Int32(index))
            case .gone: break
            }
            index += wide
        }
        at.append(Int32(raw.count))
        bytes = out
        places = at
    }

    /// What was there in the text itself. What goes with the last letter goes too.
    func place(_ range: Range<Int>) -> Range<Int> {
        guard let places else { return range }
        return Int(places[range.lowerBound])..<Int(places[range.upperBound])
    }

    /// Behind the color a terminal was told here.
    private static func color(_ raw: UnsafeBufferPointer<UInt8>, _ at: Int) -> Int? {
        guard at + 1 < raw.count, raw[at + 1] == 0x5B else { return nil }
        var end = at + 2
        while end < raw.count, end - at < 40, raw[end] >= 0x20, raw[end] <= 0x3F { end += 1 }
        return end < raw.count && raw[end] >= 0x40 && raw[end] <= 0x7E ? end + 1 : nil
    }

    private enum Plain { case same, one(UInt8), gone }

    private static let twins: [UInt32: UInt8] = {
        var found: [UInt32: UInt8] = [0x17F: 0x73, 0x212A: 0x6B]
        for (from, to) in zip("аеорсухіѕјԁАЕОРСХКМТВНІ".unicodeScalars, "aeopcyxisjdAEOPCXKMTBHI".utf8) { found[from.value] = to }
        for mark in "“”„«»「」".unicodeScalars { found[mark.value] = 0x22 }
        for mark in "‘’‚".unicodeScalars { found[mark.value] = 0x27 }
        for mark in "–—−".unicodeScalars { found[mark.value] = 0x2D }
        for mark in "│┃┆┊║".unicodeScalars { found[mark.value] = 0x7C }
        for mark in "→⇒⟶⟹←⇐≔≡➜➔".unicodeScalars { found[mark.value] = 0x3D }
        for mark in "∶﹕꞉ː︰".unicodeScalars { found[mark.value] = 0x3A }
        for mark in "•·‣".unicodeScalars { found[mark.value] = 0x2D }
        return found
    }()

    private static func plain(_ value: UInt32) -> Plain {
        switch value {
        case 0xAD, 0x300...0x36F, 0x200B...0x200F, 0x2060...0x2064, 0xFE00...0xFE0F, 0xFEFF: return .gone
        case 0x85, 0x2028, 0x2029: return .one(0x0A)
        case 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: return .one(0x20)
        case 0xFF01...0xFF5E: return .one(UInt8(value - 0xFEE0))
        default: break
        }
        if let twin = twins[value] { return .one(twin) }
        // A digit of another script.
        if value >= 0x660, Unicode.Scalar(value)?.properties.numericType == .decimal { return .one(0x30) }
        return .same
    }
}
