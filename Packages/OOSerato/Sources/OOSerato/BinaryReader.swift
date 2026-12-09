import Foundation

/// Bounds-checked cursor shared by the history and media tag readers.
struct BinaryReader {
    let bytes: Data
    private(set) var offset = 0

    init(_ bytes: Data) { self.bytes = bytes }

    var remaining: Int { bytes.count - offset }

    mutating func take(_ count: Int) -> Data? {
        guard count >= 0, count <= remaining else { return nil }
        let start = bytes.startIndex + offset
        offset += count
        return bytes[start..<(start + count)]
    }

    mutating func uint32() -> UInt32? {
        take(4)?.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    mutating func chunk() -> (type: Data, payload: Data)? {
        guard let type = take(4), let size = uint32(), let payload = take(Int(size)) else { return nil }
        return (type, payload)
    }

    mutating func terminated(encoding: String.Encoding = .utf8, width: Int = 1) -> String? {
        let start = offset
        while let unit = take(width) {
            if unit.allSatisfy({ $0 == 0 }) {
                return String(data: bytes[(bytes.startIndex + start)..<(bytes.startIndex + offset - width)],
                              encoding: encoding)
            }
        }
        return nil
    }
}
