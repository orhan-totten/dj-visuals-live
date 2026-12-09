import Foundation

extension TrackMetadataReader {
    func readID3(_ file: FileHandle, at start: UInt64, end: UInt64,
                 includeArtwork: Bool) throws -> SeratoMediaMetadata {
        var result = SeratoMediaMetadata()
        guard end - start >= 10, let header = try file.bytes(at: start, count: 10),
              header.prefix(3) == Data("ID3".utf8), [2, 3, 4].contains(header[3]),
              let size = syncSafe(header.suffix(4)), size <= 32 * 1024 * 1024,
              UInt64(size) <= end - start - 10, let tag = try file.bytes(at: start + 10, count: size)
        else { return result }

        let major = header[3]
        let tagFlags = header[5]
        if major == 2, tagFlags & 0x40 != 0 { return result } // Compressed v2.2 tag.
        let tagUnsynchronized = tagFlags & 0x80 != 0
        var reader = BinaryReader(major < 4 && tagUnsynchronized ? undoUnsync(tag) : tag)
        if major >= 3, tagFlags & 0x40 != 0 {
            guard let length = reader.take(4) else { return result }
            let extensionSize = major == 4 ? syncSafe(length).map { $0 - 4 } : Int(beNumber(length))
            guard let extensionSize, reader.take(extensionSize) != nil else { return result }
        }
        while let id = reader.take(major == 2 ? 3 : 4), id.first != 0,
              let length = reader.take(major == 2 ? 3 : 4) {
            let size = major == 4 ? syncSafe(length) : Int(beNumber(length))
            let flags: UInt8
            if major >= 3 {
                guard let format = reader.take(2)?.last else { break }
                flags = format
            } else {
                flags = 0
            }
            guard let size, let frame = reader.take(size) else { break }
            if major == 3, flags & 0xc0 != 0 { continue } // Compressed or encrypted.
            if major == 4, flags & 0x0c != 0 { continue }

            var payload = BinaryReader(major == 4 && (tagUnsynchronized || flags & 0x02 != 0) ? undoUnsync(frame) : frame)
            if (major == 3 && flags & 0x20 != 0) || (major == 4 && flags & 0x40 != 0) {
                guard payload.take(1) != nil else { continue }
            }
            if major == 4, flags & 0x01 != 0 {
                guard payload.take(4) != nil else { continue }
            }
            guard let encoding = payload.take(1)?.first?.id3Encoding else { continue }
            let key = String(decoding: id, as: UTF8.self)

            switch key {
            case "GEOB", "GEO":
                guard payload.terminated(encoding: .isoLatin1) != nil,
                      payload.terminated(encoding: encoding.encoding, width: encoding.width) != nil,
                      let name = payload.terminated(encoding: encoding.encoding, width: encoding.width),
                      let bytes = payload.take(payload.remaining) else { continue }
                result.readSeratoObject(name, payload: bytes)
            case "APIC", "PIC":
                guard includeArtwork else { continue }
                let type: String?
                if key == "PIC" {
                    let format = payload.take(3).map { String(decoding: $0, as: UTF8.self) }
                    switch format {
                    case "JPG": type = "image/jpeg"
                    case "PNG": type = "image/png"
                    default: type = nil
                    }
                } else {
                    type = payload.terminated(encoding: .isoLatin1)
                }
                guard let type, type.hasPrefix("image/"), let pictureType = payload.take(1)?.first,
                      payload.terminated(encoding: encoding.encoding, width: encoding.width) != nil,
                      let bytes = payload.take(payload.remaining), !bytes.isEmpty else { continue }
                if result.artwork == nil || pictureType == 3 {
                    result.artwork = SeratoArtwork(data: bytes, mediaType: type)
                }
            case "COMM", "COM":
                guard payload.take(3) != nil,
                      payload.terminated(encoding: encoding.encoding, width: encoding.width) != nil else { continue }
                let comment = decodeText(&payload, encoding: encoding.encoding)
                if comment?.contains("#vis:") == true { result.comment = comment }
                else { result.setText(\.comment, comment) }
            case "TIT2", "TT2": result.setText(\.title, decodeText(&payload, encoding: encoding.encoding))
            case "TPE1", "TP1": result.setText(\.artist, decodeText(&payload, encoding: encoding.encoding))
            case "TALB", "TAL": result.setText(\.album, decodeText(&payload, encoding: encoding.encoding))
            case "TCON", "TCO": result.setText(\.genre, decodeText(&payload, encoding: encoding.encoding))
            case "TBPM", "TBP": result.setBPM(decodeText(&payload, encoding: encoding.encoding).flatMap(Double.init))
            case "TKEY", "TKE": result.setText(\.key, decodeText(&payload, encoding: encoding.encoding))
            case "TIT1", "TT1", "GRP1": result.setText(\.grouping, decodeText(&payload, encoding: encoding.encoding))
            default: break
            }
        }
        return result
    }

    private func syncSafe(_ data: Data) -> Int? {
        guard data.allSatisfy({ $0 < 128 }) else { return nil }
        return data.reduce(0) { ($0 << 7) | Int($1) }
    }

    private func undoUnsync(_ data: Data) -> Data {
        var output = Data()
        output.reserveCapacity(data.count)
        var previousWasFF = false
        for byte in data {
            if previousWasFF && byte == 0 {
                previousWasFF = false
                continue
            }
            output.append(byte)
            previousWasFF = byte == 0xff
        }
        return output
    }

    private func decodeText(_ reader: inout BinaryReader, encoding: String.Encoding) -> String? {
        guard let bytes = reader.take(reader.remaining),
              let text = String(data: bytes, encoding: encoding) else { return nil }
        return text.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
    }
}

private extension UInt8 {
    var id3Encoding: (encoding: String.Encoding, width: Int)? {
        switch self {
        case 0: (.isoLatin1, 1)
        case 1: (.utf16, 2)
        case 2: (.utf16BigEndian, 2)
        case 3: (.utf8, 1)
        default: nil
        }
    }
}
