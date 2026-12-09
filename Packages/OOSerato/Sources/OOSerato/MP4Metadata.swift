import Foundation

extension TrackMetadataReader {
    func readMP4(_ file: FileHandle, end: UInt64, includeArtwork: Bool) throws -> SeratoMediaMetadata {
        var result = SeratoMediaMetadata()
        guard let moov = try atom("moov", in: 0..<end, file: file) else { return result }
        let udta = try atom("udta", in: moov, file: file)
        let meta = try atom("meta", in: udta ?? moov, file: file)
        guard let meta, meta.count >= 4,
              let items = try atom("ilst", in: (meta.lowerBound + 4)..<meta.upperBound, file: file)
        else { return result }

        var offset = items.lowerBound
        while let item = try nextAtom(at: &offset, end: items.upperBound, file: file) {
            var fieldOffset = item.payload.lowerBound
            var mean: String?
            var name: String?
            var value: Data?
            while let field = try nextAtom(at: &fieldOffset, end: item.payload.upperBound, file: file) {
                let count = field.payload.upperBound - field.payload.lowerBound
                switch field.name {
                case "mean", "name":
                    guard (4...1024).contains(count),
                          let data = try file.bytes(at: field.payload.lowerBound + 4, count: Int(count) - 4)
                    else { continue }
                    if field.name == "mean" { mean = String(data: data, encoding: .utf8) }
                    else { name = String(data: data, encoding: .utf8) }
                case "data":
                    guard value == nil, (8...32 * 1024 * 1024).contains(count),
                          includeArtwork || item.name != "covr" else { continue }
                    value = try file.bytes(at: field.payload.lowerBound, count: Int(count))
                default: break
                }
            }
            guard let value else { continue }
            let raw = value.dropFirst(8)
            let text = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
            switch item.name {
            case "©nam": result.setText(\.title, text)
            case "©ART": result.setText(\.artist, text)
            case "©alb": result.setText(\.album, text)
            case "©gen": result.setText(\.genre, text)
            case "©cmt": result.setText(\.comment, text)
            case "©grp": result.setText(\.grouping, text)
            case "tmpo":
                if raw.count == 2 { result.setBPM(Double(beNumber(raw))) }
            case "covr":
                guard !raw.isEmpty, result.artwork == nil else { continue }
                switch beNumber(value.prefix(4)) & 0xffffff {
                case 13: result.artwork = SeratoArtwork(data: raw, mediaType: "image/jpeg")
                case 14: result.artwork = SeratoArtwork(data: raw, mediaType: "image/png")
                default: break
                }
            case "----":
                if mean == "com.serato.dj", name == "markersv2" || name == "beatgrid",
                   let blob = decodeSeratoBase64(raw) {
                    var object = BinaryReader(blob)
                    guard object.terminated() == "application/octet-stream", object.take(1) == Data([0]),
                          let description = object.terminated(), let bytes = object.take(object.remaining)
                    else { continue }
                    result.readSeratoObject(description, payload: bytes)
                } else if mean == "com.apple.iTunes", name?.uppercased() == "INITIALKEY" {
                    result.setText(\.key, text)
                } else if mean == "com.apple.iTunes", name?.uppercased() == "BPM" {
                    result.setBPM(text.flatMap(Double.init))
                }
            default: break
            }
        }
        return result
    }

    private func atom(_ name: String, in range: Range<UInt64>, file: FileHandle) throws -> Range<UInt64>? {
        var offset = range.lowerBound
        while let atom = try nextAtom(at: &offset, end: range.upperBound, file: file) {
            if atom.name == name { return atom.payload }
        }
        return nil
    }

    private func nextAtom(at offset: inout UInt64, end: UInt64, file: FileHandle) throws
        -> (name: String, payload: Range<UInt64>)? {
        guard offset <= end, end - offset >= 8, let header = try file.bytes(at: offset, count: 8),
              let name = String(data: header.suffix(4), encoding: .isoLatin1) else { return nil }
        var length = beNumber(header.prefix(4))
        var headerSize: UInt64 = 8
        if length == 0 {
            length = end - offset
        } else if length == 1 {
            guard end - offset >= 16, let extended = try file.bytes(at: offset + 8, count: 8) else { return nil }
            length = beNumber(extended)
            headerSize = 16
        }
        guard length >= headerSize, length <= end - offset else { return nil }
        let payload = (offset + headerSize)..<(offset + length)
        offset += length
        return (name, payload)
    }
}
