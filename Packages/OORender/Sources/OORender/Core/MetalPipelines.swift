import Foundation
import Metal

public enum RenderError: Error {
    case missingShader(String)
    case pipeline(String)
    case texture(String)
    case encoder(String)
    case commandQueue
    case commandBuffer
    case unknownScene(String)
}

/// Compile once before starting the render driver. The same library can be passed to scenes
/// that share these functions. Scene-specific libraries remain independently owned.
public final class RenderPipelines: Sendable {
    public let device: any MTLDevice
    public let library: any MTLLibrary
    let composition: any MTLComputePipelineState
    let overlay: any MTLComputePipelineState
    let geometry: any MTLComputePipelineState
    let feedback: any MTLComputePipelineState
    let colour: any MTLComputePipelineState
    let fade: any MTLComputePipelineState
    let histogram: any MTLComputePipelineState
    let exposure: any MTLComputePipelineState
    let flashMeasure: any MTLComputePipelineState
    let flashDecide: any MTLComputePipelineState
    let flashApply: any MTLComputePipelineState
    let present: any MTLRenderPipelineState
    public let outputPixelFormat: MTLPixelFormat

    public init(device: any MTLDevice, outputPixelFormat: MTLPixelFormat = RenderFormat.programPixelFormat) throws {
        self.device = device
        self.outputPixelFormat = outputPixelFormat
        let source = try ["Common", "Composition", "Effects", "Safety"].map { name in
            guard let url = Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders") else {
                throw RenderError.missingShader(name)
            }
            return "#line 1 \"" + name + ".metal\"\n" + (try String(contentsOf: url, encoding: .utf8))
        }.joined(separator: "\n")
        let options = MTLCompileOptions()
        // Preserve finite checks for scene and shader failures.
        if #available(macOS 15, *) {
            options.mathMode = .safe
        } else {
            options.fastMathEnabled = false
        }
        let library = try device.makeLibrary(source: source, options: options)
        self.library = library

        func function(_ name: String) throws -> any MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw RenderError.missingShader(name) }
            return function
        }

        func compute(_ name: String) throws -> any MTLComputePipelineState {
            try device.makeComputePipelineState(function: function("oo_" + name))
        }

        composition = try compute("compose")
        overlay = try compute("overlay")
        geometry = try compute("geometry")
        feedback = try compute("feedback")
        colour = try compute("colour")
        fade = try compute("fade")
        histogram = try compute("histogram")
        exposure = try compute("exposure")
        flashMeasure = try compute("flashMeasure")
        flashDecide = try compute("flashDecide")
        flashApply = try compute("flashApply")

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "On One Program Output"
        descriptor.vertexFunction = try function("oo_screen")
        descriptor.fragmentFunction = try function("oo_present")
        descriptor.colorAttachments[0].pixelFormat = outputPixelFormat
        present = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

func dispatch(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState,
              width: Int, height: Int) {
    let groupWidth = pipeline.threadExecutionWidth
    let groupHeight = min(8, pipeline.maxTotalThreadsPerThreadgroup / groupWidth)
    encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
}

extension MTLComputeCommandEncoder {
    func setValue<T>(_ value: T, at index: Int) {
        withUnsafeBytes(of: value) { setBytes($0.baseAddress!, length: $0.count, index: index) }
    }
}
