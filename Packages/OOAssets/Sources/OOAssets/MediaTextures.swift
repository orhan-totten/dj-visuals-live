import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import OOCore
import OOHap

/// Retain this value until the consuming Metal command buffer completes.
public struct MediaTextureFrame: @unchecked Sendable {
    public let texture: any MTLTexture
    public let time: Double
    public let endTime: Double
    public let preferredTransform: CGAffineTransform
    private let backing: (CVPixelBuffer, CVMetalTexture)?

    init(texture: any MTLTexture, time: Double, endTime: Double, transform: CGAffineTransform = .identity,
         backing: (CVPixelBuffer, CVMetalTexture)? = nil) {
        self.texture = texture
        self.time = time
        self.endTime = endTime
        self.preferredTransform = transform
        self.backing = backing
    }

    func contains(_ position: Double) -> Bool {
        time - 0.00001 <= position && position < endTime
    }
}

final class MediaTextureUploader {
    let device: any MTLDevice
    private var cache: CVMetalTextureCache?
    private var hapPipeline: (any MTLComputePipelineState, any MTLCommandQueue)?

    init(device: any MTLDevice) {
        self.device = device
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
    }

    func frame(sample: CMSampleBuffer, source: VideoSource, time: Double, end: Double) throws -> MediaTextureFrame {
        if source.isHap {
            let hap = try HapFrame(sample: sample, width: source.width, height: source.height)
            return try MediaTextureFrame(texture: texture(hap), time: time, endTime: end, transform: source.transform)
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else {
            throw AssetError.unsupportedVideoCodec(source.codec)
        }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        var handle: CVMetalTexture?
        if let cache, CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm, width, height, 0, &handle
        ) == kCVReturnSuccess, let handle, let texture = CVMetalTextureGetTexture(handle) {
            return MediaTextureFrame(texture: texture, time: time, endTime: end, transform: source.transform,
                                     backing: (buffer, handle))
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw AssetError.metalUnavailable }
        let texture = try upload(base, .bgra8Unorm, width, height, CVPixelBufferGetBytesPerRow(buffer))
        return MediaTextureFrame(texture: texture, time: time, endTime: end, transform: source.transform)
    }

    func texture(_ image: CGImage) throws -> any MTLTexture {
        let pixels = try ImagePixels(image, maximumSize: max(image.width, image.height))
        return try pixels.bytes.withUnsafeBytes {
            try upload($0.baseAddress!, .rgba8Unorm, pixels.width, pixels.height, 4 * pixels.width)
        }
    }

    private func texture(_ frame: HapFrame) throws -> any MTLTexture {
        if device.supportsBCTextureCompression {
            do {
                return try compressedTexture(frame)
            } catch AssetError.metalUnavailable {
                // A device can advertise BC support while rejecting a specific texture descriptor.
            }
        }
        return try frame.rgbaBytes().withUnsafeBytes {
            try upload($0.baseAddress!, .rgba8Unorm, frame.width, frame.height, 4 * frame.width)
        }
    }

    private func compressedTexture(_ frame: HapFrame) throws -> any MTLTexture {
        let format: MTLPixelFormat
        let color = frame.color
        switch color.format {
        case HapTextureFormat_RGB_DXT1.rawValue: format = .bc1_rgba
        case HapTextureFormat_RGBA_DXT5.rawValue, HapTextureFormat_YCoCg_DXT5.rawValue: format = .bc3_rgba
        case HapTextureFormat_A_RGTC1.rawValue: format = .bc4_rUnorm
        case HapTextureFormat_RGBA_BPTC_UNORM.rawValue: format = .bc7_rgbaUnorm
        case HapTextureFormat_RGB_BPTC_UNSIGNED_FLOAT.rawValue: format = .bc6H_rgbuFloat
        case HapTextureFormat_RGB_BPTC_SIGNED_FLOAT.rawValue: format = .bc6H_rgbFloat
        default: throw AssetError.metalUnavailable
        }
        let width = (frame.width + 3) & ~3
        let height = (frame.height + 3) & ~3
        func uploadPlane(_ plane: HapFrame.Plane, _ format: MTLPixelFormat) throws -> any MTLTexture {
            try plane.bytes.withUnsafeBytes {
                try upload($0.baseAddress!, format, width, height, width / 4 * plane.blockBytes)
            }
        }
        let main = try uploadPlane(color, format)
        let ycocg = color.format == HapTextureFormat_YCoCg_DXT5.rawValue
        if !ycocg, format != .bc4_rUnorm, width == frame.width, height == frame.height { return main }
        if hapPipeline == nil {
            let library = try device.makeLibrary(source: Self.hapMetalSource, options: nil)
            guard let function = library.makeFunction(name: "ooHapColor"), let queue = device.makeCommandQueue() else {
                throw AssetError.metalUnavailable
            }
            hapPipeline = (try device.makeComputePipelineState(function: function), queue)
        }
        guard let (pipeline, queue) = hapPipeline, let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else { throw AssetError.metalUnavailable }
        let alpha = try frame.alpha.map { try uploadPlane($0, .bc4_rUnorm) } ?? main
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: [.bc6H_rgbFloat, .bc6H_rgbuFloat].contains(format) ? .rgba16Float : .rgba8Unorm,
            width: frame.width, height: frame.height, mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let output = device.makeTexture(descriptor: descriptor) else { throw AssetError.metalUnavailable }
        var mode: UInt32 = ycocg ? (frame.alpha == nil ? 1 : 2) : (format == .bc4_rUnorm ? 3 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(main, index: 0)
        encoder.setTexture(alpha, index: 1)
        encoder.setTexture(output, index: 2)
        encoder.setBytes(&mode, length: MemoryLayout<UInt32>.size, index: 0)
        let executionWidth = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: frame.width, height: frame.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: executionWidth, height: 4, depth: 1))
        encoder.endEncoding()
        buffer.commit()
        // This sits on the pre-roll or decode worker. The render thread only consumes ready textures.
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else { throw AssetError.metalUnavailable }
        return output
    }

    private func upload(_ bytes: UnsafeRawPointer, _ format: MTLPixelFormat,
                        _ width: Int, _ height: Int, _ stride: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                   height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw AssetError.metalUnavailable }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: stride)
        return texture
    }

    private static let hapMetalSource = """
        #include <metal_stdlib>
        using namespace metal;

        kernel void ooHapColor(texture2d<float> color [[texture(0)]],
                               texture2d<float> alpha [[texture(1)]],
                               texture2d<float, access::write> target [[texture(2)]],
                               constant uint& mode [[buffer(0)]],
                               uint2 p [[thread_position_in_grid]]) {
            constexpr sampler nearest(coord::pixel, filter::nearest);
            float2 uv = float2(p) + 0.5;
            float4 value = color.sample(nearest, uv);
            if (mode == 1 || mode == 2) {
                float2 chroma = (value.rg - 128.0 / 255.0) / (1.0 + value.b * 8.0);
                value = float4(value.a + chroma.x - chroma.y, value.a + chroma.y,
                               value.a - chroma.x - chroma.y, mode == 2 ? alpha.sample(nearest, uv).r : 1.0);
            } else if (mode == 3) {
                value = float4(1.0, 1.0, 1.0, value.r);
            }
            target.write(value, p);
        }
        """
}
