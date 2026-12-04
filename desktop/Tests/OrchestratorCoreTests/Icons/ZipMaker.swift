import Compression
import Foundation

@testable import OrchestratorCore

/// Makes zips for tests, also ones that lie: wrong names, links, encryption, bad sizes.
struct ZipMaker {
    struct Item {
        var name: String
        var data: Data
        var deflate = true
        var link = false
        var encrypted = false
        /// Says it unpacks to this many bytes, whatever it holds.
        var claimed: Int?
        var crc: UInt32?
    }

    var items: [Item] = []

    mutating func add(_ name: String, _ text: String, deflate: Bool = true) { items.append(Item(name: name, data: Data(text.utf8), deflate: deflate)) }
    mutating func add(_ item: Item) { items.append(item) }

    static func deflate(_ data: Data) -> Data {
        if data.isEmpty { return Data() }
        var out = Data(count: data.count + 1024)
        let size = out.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, data.count + 1024,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return out.prefix(size)
    }

    func make() -> Data {
        var out = Data(), directory = Data()
        func u16(_ v: Int, _ to: inout Data) { to.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func u32(_ v: UInt32, _ to: inout Data) { to.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]) }
        for item in items {
            let packed = item.deflate ? Self.deflate(item.data) : item.data
            let method = item.deflate ? 8 : 0
            let crc = item.crc ?? CRC32.of(item.data)
            let name = Data(item.name.utf8)
            let flags = item.encrypted ? 1 : 0
            let offset = UInt32(out.count)
            u32(0x0403_4B50, &out); u16(20, &out); u16(flags, &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(packed.count), &out); u32(UInt32(item.claimed ?? item.data.count), &out)
            u16(name.count, &out); u16(0, &out); out.append(name); out.append(packed)
            u32(0x0201_4B50, &directory); u16(3 << 8 | 20, &directory); u16(20, &directory); u16(flags, &directory); u16(method, &directory)
            u16(0, &directory); u16(0, &directory); u32(crc, &directory); u32(UInt32(packed.count), &directory)
            u32(UInt32(item.claimed ?? item.data.count), &directory); u16(name.count, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory)
            let mode: UInt32 = item.link ? 0o120777 : 0o100644
            u32(mode << 16, &directory); u32(offset, &directory); directory.append(name)
        }
        let start = UInt32(out.count)
        out.append(directory)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(items.count, &out); u16(items.count, &out)
        u32(UInt32(directory.count), &out); u32(start, &out); u16(0, &out)
        return out
    }
}
