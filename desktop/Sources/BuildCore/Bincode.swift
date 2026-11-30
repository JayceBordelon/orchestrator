import Foundation

/// The subset of bincode 2 "standard" that the client socket uses: little
/// endian, variable length integers.
public struct BincodeWriter {
    public private(set) var data = Data()
    public init() {}

    public mutating func byte(_ value: UInt8) { data.append(value) }
    public mutating func bool(_ value: Bool) { data.append(value ? 1 : 0) }

    public mutating func uint(_ value: UInt64) {
        switch value {
        case 0..<251: data.append(UInt8(value))
        case 251...0xFFFF:
            data.append(251)
            appendLE(UInt16(value))
        case 0x1_0000...0xFFFF_FFFF:
            data.append(252)
            appendLE(UInt32(value))
        default:
            data.append(253)
            appendLE(value)
        }
    }

    public mutating func bytes(_ value: Data) {
        uint(UInt64(value.count))
        data.append(value)
    }

    public mutating func string(_ value: String) { bytes(Data(value.utf8)) }

    public mutating func optionalUInt(_ value: UInt64?) {
        guard let value else { return byte(0) }
        byte(1)
        uint(value)
    }

    private mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

public enum WireError: Error, Equatable {
    case truncated
    case invalid(String)
    case oversized(Int)
    case trailing(Int)
    case closed
    case io(Int32)
}

public struct BincodeReader {
    private let data: Data
    private var offset: Int

    public init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    public var remaining: Int { data.endIndex - offset }

    public mutating func byte() throws -> UInt8 {
        guard remaining >= 1 else { throw WireError.truncated }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func bool() throws -> Bool {
        switch try byte() {
        case 0: return false
        case 1: return true
        case let other: throw WireError.invalid("bool \(other)")
        }
    }

    public mutating func uint(max: UInt64 = .max) throws -> UInt64 {
        let first = try byte()
        let value: UInt64
        switch first {
        case 0..<251: value = UInt64(first)
        case 251: value = try little(2)
        case 252: value = try little(4)
        case 253: value = try little(8)
        default: throw WireError.invalid("integer marker \(first)")
        }
        guard value <= max else { throw WireError.invalid("integer \(value) over \(max)") }
        return value
    }

    public mutating func bytes() throws -> Data {
        let count = try uint()
        guard count <= UInt64(remaining) else { throw WireError.truncated }
        defer { offset += Int(count) }
        return data.subdata(in: offset..<(offset + Int(count)))
    }

    public mutating func string() throws -> String {
        guard let text = String(data: try bytes(), encoding: .utf8) else {
            throw WireError.invalid("utf8")
        }
        return text
    }

    public mutating func optionalString() throws -> String? {
        switch try byte() {
        case 0: return nil
        case 1: return try string()
        case let other: throw WireError.invalid("option \(other)")
        }
    }

    private mutating func little(_ count: Int) throws -> UInt64 {
        guard remaining >= count else { throw WireError.truncated }
        var value: UInt64 = 0
        for index in 0..<count { value |= UInt64(data[offset + index]) << (8 * UInt64(index)) }
        offset += count
        return value
    }
}
