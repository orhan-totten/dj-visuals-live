import CoreGraphics
import CoreMedia
import Foundation
import OOHap

struct HapFrame {
    struct Plane {
        let format: UInt32
        let bytes: Data

        var blockBytes: Int {
            switch format {
            case HapTextureFormat_RGB_DXT1.rawValue, HapTextureFormat_A_RGTC1.rawValue: 8
            default: 16
            }
        }
    }

    let width: Int
    let height: Int
    let color: Plane
    let alpha: Plane?

    init(sample: CMSampleBuffer, width: Int, height: Int) throws {
        guard let buffer = CMSampleBufferGetDataBuffer(sample) else {
            throw AssetError.invalidMedia("HAP sample has no compressed data.")
        }
        let length = CMBlockBufferGetDataLength(buffer)
        guard length > 0, length <= 512 * 1024 * 1024 else { throw Self.invalidFrame }
        var bytes = Data(count: length)
        let status = bytes.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { throw Self.invalidFrame }
        try self.init(bytes: bytes, width: width, height: height)
    }

    init(bytes: Data, width: Int, height: Int) throws {
        guard (1...16384).contains(width), (1...16384).contains(height), !bytes.isEmpty,
              bytes.count < Int(UInt32.max) else { throw Self.invalidFrame }
        self.width = width
        self.height = height
        let planes = try bytes.withUnsafeBytes { input -> [Plane] in
            var count: UInt32 = 0
            guard HapGetFrameTextureCount(input.baseAddress, UInt(input.count), &count) == 0,
                  (1...2).contains(count) else { throw Self.invalidFrame }
            return try (0..<count).map { index in
                var format: UInt32 = 0
                guard HapGetFrameTextureFormat(input.baseAddress, UInt(input.count), index, &format) == 0 else {
                    throw Self.invalidFrame
                }
                let blockCount = ((width + 3) / 4) * ((height + 3) / 4)
                let blockBytes = [HapTextureFormat_RGB_DXT1.rawValue, HapTextureFormat_A_RGTC1.rawValue]
                    .contains(format) ? 8 : 16
                var output = Data(count: blockCount * blockBytes)
                var used: UInt = 0
                let result = output.withUnsafeMutableBytes {
                    oo_hap_decode(input.baseAddress, UInt(input.count), index, $0.baseAddress, UInt($0.count), &used, &format)
                }
                guard result == 0, used == output.count else { throw Self.invalidFrame }
                return Plane(format: format, bytes: output)
            }
        }
        if planes.count == 1 {
            color = planes[0]
            alpha = nil
        } else {
            guard let color = planes.first(where: { $0.format == HapTextureFormat_YCoCg_DXT5.rawValue }),
                  let alpha = planes.first(where: { $0.format == HapTextureFormat_A_RGTC1.rawValue }) else {
                throw Self.invalidFrame
            }
            self.color = color
            self.alpha = alpha
        }
    }

    func rgbaBytes() -> Data {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { output in
            color.bytes.withUnsafeBytes { main in
                func decode(_ opacity: UnsafePointer<UInt8>?) {
                    oo_hap_rgba(main.bindMemory(to: UInt8.self).baseAddress, opacity, color.format,
                                Int32(width), Int32(height), output.bindMemory(to: UInt8.self).baseAddress)
                }
                if let alpha {
                    alpha.bytes.withUnsafeBytes { decode($0.bindMemory(to: UInt8.self).baseAddress) }
                } else {
                    decode(nil)
                }
            }
        }
        return bytes
    }

    func image() throws -> CGImage {
        guard let provider = CGDataProvider(data: rgbaBytes() as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: 4 * width, space: ImagePixels.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw Self.invalidFrame
        }
        return image
    }

    private static var invalidFrame: AssetError { .invalidMedia("Invalid HAP frame.") }
}
