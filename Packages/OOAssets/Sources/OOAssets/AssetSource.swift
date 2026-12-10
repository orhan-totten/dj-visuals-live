import CryptoKit
import Foundation

struct AssetSource {
    struct Member {
        let name: String
        let url: URL
    }

    private static let imageExtensions: Set<String> = [
        "jpeg", "jpg", "png", "heic", "heif", "tiff", "tif", "webp", "gif", "psd"
    ]

    let kind: AssetKind
    let entry: URL
    let members: [Member]
    let isGroup: Bool

    static func describe(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw AssetError.invalidMedia("Import requires a local file URL.") }
        let properties = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isSymbolicLink != true else { throw AssetError.invalidMedia("Symbolic links are not media.") }
        if properties.isDirectory == true {
            let frames = try sequenceFrames(in: url)
            return Self(kind: .imageSequence, entry: url, members: frames.map(member), isGroup: true)
        }
        let ext = url.pathExtension.lowercased()
        guard properties.isRegularFile == true else {
            throw AssetError.unsupportedFormat(ext)
        }
        let kind: AssetKind
        if imageExtensions.contains(ext) {
            kind = .image
        } else if VideoSource.extensions.contains(ext) {
            kind = .video
        } else if ModelGeometry.extensions.contains(ext) {
            kind = .model
        } else if FontFile.extensions.contains(ext) {
            kind = .font
        } else {
            throw AssetError.unsupportedFormat(ext)
        }
        return Self(kind: kind, entry: url, members: [member(url)], isGroup: false)
    }

    static func sequenceFrames(in folder: URL) throws -> [URL] {
        let candidates = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles
        ).filter { imageExtensions.contains($0.pathExtension.lowercased()) }
        let frames = try candidates.filter {
            let values = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true && values.isSymbolicLink != true else {
                throw AssetError.invalidMedia("Sequence member is not a regular file: \($0.lastPathComponent)")
            }
            return true
        }
        guard !frames.isEmpty else { throw AssetError.invalidMedia("The image sequence has no frames.") }
        let locale = Locale(identifier: "en_US_POSIX")
        return frames.sorted {
            let a = $0.lastPathComponent
            let b = $1.lastPathComponent
            let order = a.compare(b, options: [.numeric], locale: locale)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
    }

    private static func member(_ url: URL) -> Member {
        Member(name: url.lastPathComponent, url: url)
    }

    func rebase(to folder: URL) -> Self {
        Self(kind: kind, entry: kind == .imageSequence ? folder : folder.appending(path: entry.lastPathComponent),
             members: members.map { Member(name: $0.name, url: folder.appending(path: $0.name)) }, isGroup: isGroup)
    }

    func hash() throws -> String {
        var digest = SHA256()
        if isGroup { digest.update(data: Data("OnOneVisuals/\(kind.rawValue)/1\0".utf8)) }
        for member in members {
            let stream = try FileHandle(forReadingFrom: member.url)
            defer { try? stream.close() }
            if isGroup {
                let name = Data(member.name.utf8)
                Self.hashLength(UInt64(name.count), using: &digest)
                digest.update(data: name)
                Self.hashLength(try stream.seekToEnd(), using: &digest)
                try stream.seek(toOffset: 0)
            }
            while let chunk = try stream.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                digest.update(data: chunk)
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hashLength(_ value: UInt64, using digest: inout SHA256) {
        withUnsafeBytes(of: value.bigEndian) { digest.update(bufferPointer: $0) }
    }

    func preview(sequenceFPS: Double) async throws -> AssetPreview {
        if kind == .imageSequence {
            guard sequenceFPS.isFinite, (1...240).contains(sequenceFPS) else {
                throw AssetError.invalidMedia("Sequence frame rate must be between 1 and 240 fps.")
            }
            var preview = try AssetImages.inspect(members[0].url)
            for member in members.dropFirst() {
                try Task.checkCancellation()
                let frame = try AssetImages.frame(at: member.url, maximumSize: 256)
                if preview.metadata.hasAlpha != true {
                    preview.metadata.hasAlpha = try AssetImages.hasTransparency(in: frame)
                }
            }
            preview.metadata.frameCount = members.count
            preview.metadata.framesPerSecond = sequenceFPS
            preview.metadata.duration = Double(members.count) / sequenceFPS
            return preview
        }
        if kind == .video { return try await VideoSource.open(entry).preview() }
        if kind == .font {
            guard !FontFile.faces(at: entry).isEmpty else {
                throw AssetError.invalidMedia("\(entry.lastPathComponent) is not a font Core Text can read.")
            }
            return try AssetPreview(image: FontFile.thumbnail(at: entry), metadata: AssetMetadata(hasAlpha: false),
                                    analyzeColor: false)
        }
        if kind == .model {
            let geometry = try ModelGeometry.load(entry)
            return try AssetPreview(image: geometry.thumbnail(), metadata: AssetMetadata(hasAlpha: false))
        }
        return try AssetImages.inspect(entry)
    }

    func watchSignature() throws -> [WatchStamp] {
        try members.map {
            let value = try $0.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return WatchStamp(name: $0.name, size: value.fileSize, modifiedAt: value.contentModificationDate)
        }
    }
}

struct WatchStamp: Equatable {
    let name: String
    let size: Int?
    let modifiedAt: Date?
}
