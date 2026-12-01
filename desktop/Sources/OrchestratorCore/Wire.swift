import Foundation

public enum MouseButton: UInt8, Sendable { case left, right, middle }

public enum MouseAction: Equatable, Sendable {
    case down(MouseButton), up(MouseButton), drag(MouseButton)
    case moved, scrollUp, scrollDown, scrollLeft, scrollRight
}

/// Messages the app sends. The numbers are the enum order of
/// `ClientMessage` in `src/protocol/wire.rs`, pinned by tests on both sides.
public enum ClientMessage: Equatable, Sendable {
    case hello(version: UInt32, cols: UInt16, rows: UInt16, cellWidth: UInt32, cellHeight: UInt32)
    case input(Data)
    case clipboardImage(ext: String, Data)
    case resize(cols: UInt16, rows: UInt16, cellWidth: UInt32, cellHeight: UInt32)
    case detach
    case scroll(up: Bool, lines: UInt16, column: UInt16?, row: UInt16?, modifiers: UInt8)
    case observe(target: String)
    case control(target: String, takeover: Bool)
    case mouse(MouseAction, column: UInt16, row: UInt16, modifiers: UInt8)

    public func encoded() -> Data {
        var out = BincodeWriter()
        switch self {
        case let .hello(version, cols, rows, width, height):
            out.uint(0)
            out.uint(UInt64(version))
            out.uint(UInt64(cols))
            out.uint(UInt64(rows))
            out.uint(UInt64(width))
            out.uint(UInt64(height))
            out.bool(false)
        case let .input(data):
            out.uint(1)
            out.bytes(data)
        case let .clipboardImage(ext, data):
            out.uint(2)
            out.uint(0)
            out.string(ext)
            out.bytes(data)
        case let .resize(cols, rows, width, height):
            out.uint(3)
            out.uint(UInt64(cols))
            out.uint(UInt64(rows))
            out.uint(UInt64(width))
            out.uint(UInt64(height))
            out.bool(false)
        case .detach:
            out.uint(4)
        case let .scroll(up, lines, column, row, modifiers):
            out.uint(6)
            out.uint(0)
            out.uint(up ? 0 : 1)
            out.uint(UInt64(lines))
            out.optionalUInt(column.map(UInt64.init))
            out.optionalUInt(row.map(UInt64.init))
            out.byte(modifiers)
        case let .observe(target):
            out.uint(7)
            out.string(target)
        case let .control(target, takeover):
            out.uint(8)
            out.string(target)
            out.bool(takeover)
        case let .mouse(action, column, row, modifiers):
            out.uint(16)
            switch action {
            case let .down(button): out.uint(0); out.uint(UInt64(button.rawValue))
            case let .up(button): out.uint(1); out.uint(UInt64(button.rawValue))
            case let .drag(button): out.uint(2); out.uint(UInt64(button.rawValue))
            case .moved: out.uint(3)
            case .scrollUp: out.uint(4)
            case .scrollDown: out.uint(5)
            case .scrollLeft: out.uint(6)
            case .scrollRight: out.uint(7)
            }
            out.uint(0)
            out.uint(UInt64(column))
            out.uint(UInt64(row))
            out.byte(0)
            out.byte(modifiers)
            out.uint(1)
        }
        return out.data
    }

    public func framed() -> Data {
        let payload = encoded()
        var out = Data(capacity: payload.count + 4)
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

/// Messages the app reads. Anything it has no use for is `.other`, so a newer
/// server that adds messages does not end the connection.
public enum ServerMessage: Equatable, Sendable {
    case welcome(version: UInt32, error: String?)
    case terminal(seq: UInt64, width: UInt16, height: UInt16, full: Bool, bytes: Data)
    case graphics(Data)
    case shutdown(reason: String?)
    case notify(message: String, body: String?)
    case clipboard(String)
    case mouseCapture(Bool)
    case bell(UInt16)
    case keyboard(flags: UInt16, modifyOtherKeys: UInt8)
    case other(UInt64)

    public static func decode(_ data: Data) throws -> ServerMessage {
        var reader = BincodeReader(data)
        let tag = try reader.uint()
        let message: ServerMessage
        switch tag {
        case 0:
            let version = UInt32(try reader.uint(max: UInt64(UInt32.max)))
            _ = try reader.uint()
            message = .welcome(version: version, error: try reader.optionalString())
        case 1:
            let seq = try reader.uint()
            let width = UInt16(try reader.uint(max: 0xFFFF))
            let height = UInt16(try reader.uint(max: 0xFFFF))
            let full = try reader.bool()
            message = .terminal(
                seq: seq, width: width, height: height, full: full, bytes: try reader.bytes())
        case 2: message = .graphics(try reader.bytes())
        case 3: message = .shutdown(reason: try reader.optionalString())
        case 4:
            _ = try reader.uint()
            message = .notify(message: try reader.string(), body: try reader.optionalString())
        case 5: message = .clipboard(try reader.string())
        case 8:
            let enabled = try reader.bool()
            _ = try reader.bool()
            message = .mouseCapture(enabled)
        case 9: message = .bell(UInt16(try reader.uint(max: 0xFFFF)))
        case 16:
            let flags = UInt16(try reader.uint(max: 0xFFFF))
            message = .keyboard(flags: flags, modifyOtherKeys: try reader.byte())
        default: return .other(tag)
        }
        guard reader.remaining == 0 else { throw WireError.trailing(reader.remaining) }
        return message
    }
}

/// Cuts a byte stream into length prefixed frames, however it arrives.
public struct FrameSplitter {
    private var buffer = Data()
    private let limit: Int

    public init(limit: Int = Identity.maxFrame) { self.limit = limit }

    public mutating func push(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        var start = buffer.startIndex
        while buffer.endIndex - start >= 4 {
            var length = 0
            for index in 0..<4 { length |= Int(buffer[start + index]) << (8 * index) }
            guard length <= limit else { throw WireError.oversized(length) }
            guard buffer.endIndex - start - 4 >= length else { break }
            frames.append(buffer.subdata(in: (start + 4)..<(start + 4 + length)))
            start += 4 + length
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        return frames
    }
}
