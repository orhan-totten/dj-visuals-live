import CoreGraphics
import Foundation
import ImageIO
import OOCore
import UniformTypeIdentifiers

public enum AssetImages {
    public static func frame(at url: URL, index: Int = 0, maximumSize: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              index >= 0, index < CGImageSourceGetCount(source) else {
            throw AssetError.invalidMedia(url.lastPathComponent)
        }
        return try frame(from: source, index: index, maximumSize: maximumSize)
    }

    static func frame(from source: CGImageSource, index: Int, maximumSize: Int? = nil) throws -> CGImage {
        // Thumbnail creation applies the orientation stored in JPEG, HEIC and TIFF.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize ?? max(width, height, 1)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw AssetError.invalidMedia("Image frame \(index) could not be decoded.")
        }
        return image
    }

    static func inspect(_ url: URL) throws -> AssetPreview {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw AssetError.invalidMedia(url.lastPathComponent)
        }
        let first = try frame(from: source, index: 0, maximumSize: 512)
        let count = CGImageSourceGetCount(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? first.width
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? first.height
        let swapsAxes = (5...8).contains(properties?[kCGImagePropertyOrientation] as? Int ?? 1)
        let delays = animationDelays(source)
        let duration = delays.isEmpty ? nil : delays.reduce(0, +)
        var preview = try AssetPreview(image: first, metadata: AssetMetadata(
            width: swapsAxes ? height : width, height: swapsAxes ? width : height,
            duration: duration, framesPerSecond: duration.map { Double(count) / $0 }, frameCount: count
        ))
        // Animated logos can have an opaque opening frame.
        if !delays.isEmpty, preview.metadata.hasAlpha != true {
            for index in 1..<count {
                let image = try frame(from: source, index: index, maximumSize: 512)
                if try ImagePixels(image, maximumSize: 128).hasAlpha {
                    preview.metadata.hasAlpha = true
                    break
                }
            }
        }
        return preview
    }

    static func animationDelays(_ source: CGImageSource) -> [Double] {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let type = CGImageSourceGetType(source),
              [UTType.gif.identifier, UTType.png.identifier, UTType.webP.identifier].contains(type as String) else {
            return []
        }
        return (0..<count).map { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            for key in ["{GIF}", "{PNG}", "{WebP}"] {
                guard let animation = properties?[key] as? [String: Any] else { continue }
                let delay = (animation["UnclampedDelayTime"] ?? animation["DelayTime"]) as? Double ?? 0.1
                return delay.isFinite && delay >= 0.01 ? delay : 0.1
            }
            return 0.1
        }
    }

    public static func palette(from image: CGImage) throws -> [PaletteColor] {
        try ImagePixels(image, maximumSize: 100).palette()
    }

    public static func hasTransparency(in image: CGImage) throws -> Bool {
        try ImagePixels(image, maximumSize: 512).hasAlpha
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw AssetError.invalidMedia("PNG output could not be opened.")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else {
            throw AssetError.invalidMedia("PNG output could not be written.")
        }
    }
}

struct AssetPreview {
    var thumbnail: CGImage
    var metadata: AssetMetadata
    var palette: [PaletteColor]

    init(image: CGImage, metadata: AssetMetadata = AssetMetadata(), analyzeColor: Bool = true) throws {
        let pixels = try ImagePixels(image, maximumSize: 256)
        thumbnail = try pixels.image()
        self.metadata = metadata
        if analyzeColor {
            self.metadata.hasAlpha = metadata.hasAlpha ?? pixels.hasAlpha
            palette = try AssetImages.palette(from: thumbnail)
        } else {
            palette = []
        }
    }
}

struct ImagePixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    init(_ image: CGImage, maximumSize: Int) throws {
        let scale = min(1, Double(maximumSize) / Double(max(image.width, image.height)))
        width = max(1, Int((Double(image.width) * scale).rounded()))
        height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = Self.context(width: width, height: height), let data = context.data else {
            throw AssetError.invalidMedia("Image raster could not be allocated.")
        }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: colorSpace, bitmapInfo: bitmapInfo)
    }

    var hasAlpha: Bool {
        stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] < 255 }
    }

    func image() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: Self.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw AssetError.invalidMedia("Image raster could not be read.")
        }
        return image
    }

    func palette() -> [PaletteColor] {
        let samples: [SIMD3<Double>] = stride(from: 0, to: bytes.count, by: 4).compactMap { offset in
            let alpha = Double(bytes[offset + 3])
            guard alpha >= 32 else { return nil }
            return Lab.fromSRGB(SIMD3(Double(bytes[offset]), Double(bytes[offset + 1]), Double(bytes[offset + 2])) / alpha)
        }
        guard let first = samples.min(by: { $0.x < $1.x }) else { return [] }
        var centers = [first]
        for _ in 1..<5 {
            let next = samples.max {
                Self.distanceToNearest($0, centers) < Self.distanceToNearest($1, centers)
            } ?? first
            centers.append(next)
        }
        for _ in 0..<20 {
            var sums = Array(repeating: SIMD3<Double>.zero, count: centers.count)
            var counts = Array(repeating: 0, count: centers.count)
            for sample in samples {
                let index = centers.indices.min {
                    Lab.distanceSquared(sample, centers[$0]) < Lab.distanceSquared(sample, centers[$1])
                } ?? 0
                sums[index] += sample
                counts[index] += 1
            }
            let next = centers.indices.map { counts[$0] == 0 ? centers[$0] : sums[$0] / Double(counts[$0]) }
            let converged = zip(centers, next).allSatisfy { Lab.distanceSquared($0, $1) < 0.001 }
            centers = next
            if converged { break }
        }
        return centers.sorted { $0.x < $1.x }.map(Lab.toSRGB)
    }

    private static func distanceToNearest(_ sample: SIMD3<Double>, _ centers: [SIMD3<Double>]) -> Double {
        centers.reduce(.infinity) { min($0, Lab.distanceSquared(sample, $1)) }
    }
}

private enum Lab {
    static func distanceSquared(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = a - b
        return d.x * d.x + d.y * d.y + d.z * d.z
    }

    static func fromSRGB(_ color: SIMD3<Double>) -> SIMD3<Double> {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func f(_ value: Double) -> Double {
            value > 216.0 / 24389 ? cbrt(value) : (24389.0 / 27 * value + 16) / 116
        }
        let (r, g, b) = (linear(color.x), linear(color.y), linear(color.z))
        let x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047)
        let y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
        let z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883)
        return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    static func toSRGB(_ color: SIMD3<Double>) -> PaletteColor {
        func inverse(_ value: Double) -> Double {
            value > 6.0 / 29 ? value * value * value : (116 * value - 16) * 27 / 24389
        }
        func encoded(_ channel: Double) -> Float {
            let value = channel <= 0.0031308 ? 12.92 * channel : 1.055 * pow(channel, 1 / 2.4) - 0.055
            return Float(max(0, min(1, value)))
        }
        let y = (color.x + 16) / 116
        let (x, z) = (0.95047 * inverse(y + color.y / 500), 1.08883 * inverse(y - color.z / 200))
        let luminance = inverse(y)
        return PaletteColor(red: encoded(3.2404542 * x - 1.5371385 * luminance - 0.4985314 * z),
                            green: encoded(-0.9692660 * x + 1.8760108 * luminance + 0.0415560 * z),
                            blue: encoded(0.0556434 * x - 0.2040259 * luminance + 1.0572252 * z))
    }
}
