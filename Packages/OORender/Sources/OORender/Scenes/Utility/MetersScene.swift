import Foundation
import Metal
import OOCore

public final class MetersScene: W4bQualityAdjustable {
    public enum Mode: String, CaseIterable {
        case spectrum, waterfall, oscilloscope, goniometer, lissajous
    }

    public static let descriptor = SceneDescriptor(id: "meters", name: "Meters", category: "Utility", params: [
        sceneSlider(.shape, "Trace Zoom", 0.45),
        sceneSlider(.density, "History Depth", 0.75),
        sceneSlider(.fill, "Display Gain", 0.5),
        sceneSlider(.edge, "Grid Level", 0.35),
    ], modes: Mode.allCases.map(\.rawValue))

    public var quality: Float = 1
    private let panels: W4bRenderPipeline
    private let traces: W4bRenderPipeline
    private let record: W4bComputePipeline
    private let history: MTLTexture
    private let placeholder: MTLTexture
    private var state = W4bSceneState()
    private var mode: Mode = .spectrum
    private var spectrum: MTLTexture?
    private var waveform: MTLTexture?
    private var meter = MeterUniforms()

    // bands in increasing frequency order, then mode, next row, row count, has spectrum
    private struct MeterUniforms {
        var low = SIMD4<Float>()
        var high = SIMD4<Float>()
        var info = SIMD4<UInt32>()
    }

    public init(device: MTLDevice, library: MTLLibrary) throws {
        panels = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_meter_panel")
        traces = try W4bRenderPipeline(device: device, library: library, vertex: "w4b_meter_trace",
                                       fragment: "w4b_meter_ink")
        record = try W4bComputePipeline(device: device, library: library, name: "w4b_meter_record")
        history = try w4bTexture("Waterfall history", device: device, format: .r16Float, width: 512, height: 192)
        placeholder = try w4bTexture("Unused meter input", device: device, format: .rg16Float,
                                     width: 1, height: 1, usage: .shaderRead)
    }

    public func resize(to: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        state.update(context, descriptor: Self.descriptor, react: false)
        if case let .choice(choice) = context.params["mode"] {
            mode = Mode(rawValue: choice) ?? .spectrum
        } else {
            mode = .spectrum
        }
        spectrum = context.assets["spectrum"].flatMap { $0.textureType == .type2D ? $0 : nil }
        waveform = context.assets["waveform"].flatMap { $0.textureType == .type2D ? $0 : nil }
        let audio = context.signals.audio?.value ?? AudioFeatures()
        meter.low = SIMD4(sceneUnit(audio.sub), sceneUnit(audio.kick), sceneUnit(audio.bass), sceneUnit(audio.lowMid))
        meter.high = SIMD4(sceneUnit(audio.snareBody), sceneUnit(audio.vocal), sceneUnit(audio.presence),
                           sceneUnit(audio.hatsAir))
        meter.info.x = UInt32(Mode.allCases.firstIndex(of: mode) ?? 0)
        meter.info.w = spectrum == nil ? 0 : 1
    }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.setResolution(width: target.width, height: target.height)
        if mode == .waterfall, let encoder = commandBuffer.makeComputeCommandEncoder() {
            encoder.label = "Record spectrum"
            encoder.setBytes(&meter, length: MemoryLayout<MeterUniforms>.stride, index: 0)
            encoder.setTexture(spectrum ?? placeholder, index: 0)
            encoder.setTexture(history, index: 1)
            record.dispatch(encoder, width: history.width)
            encoder.endEncoding()
            meter.info.y = (meter.info.y + 1) % UInt32(history.height)
            meter.info.z = min(meter.info.z + 1, UInt32(history.height))
        }
        panels.encode(into: commandBuffer, target: target) { encoder in
            encoder.setFragmentBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setFragmentBytes(&meter, length: MemoryLayout<MeterUniforms>.stride, index: 1)
            encoder.setFragmentTexture(spectrum ?? placeholder, index: 0)
            encoder.setFragmentTexture(history, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        guard meter.info.x >= 2, let waveform, waveform.width >= 2 else { return }
        let count = min(waveform.width, 256 + Int(1792 * sceneUnit(quality, fallback: 1)))
        traces.encode(into: commandBuffer, target: target, load: .load) { encoder in
            var count = UInt32(count)
            encoder.setVertexBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setVertexBytes(&meter, length: MemoryLayout<MeterUniforms>.stride, index: 1)
            encoder.setVertexBytes(&count, length: MemoryLayout<UInt32>.stride, index: 2)
            encoder.setVertexTexture(waveform, index: 0)
            encoder.drawPrimitives(type: .lineStrip, vertexStart: 0, vertexCount: Int(count))
        }
    }
}

extension W4bShaders {
    static let utility = #"""
    fragment float4 w4b_solid(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        return w4b_output(w4b_palette(f, f.knobs.x + 0.45f * f.audio.x * f.trim.w) * f.trim.x);
    }

    fragment float4 w4b_strobe(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        return w4b_output(w4b_palette(f, f.knobs.x) * f.trim.x * f.detail.z);
    }

    struct W4bMeter {
        float4 low, high;
        uint4 info;
    };

    float w4b_bin(texture2d<float> spectrum, constant W4bMeter& m, float x) {
        if (m.info.w != 0) {
            float v = spectrum.sample(w4b_linear, float2(saturate(x), 0.5f)).r;
            return isfinite(v) ? saturate(v) : 0.0f;
        }
        uint bin = min(uint(saturate(x) * 8), 7u);
        return bin < 4 ? m.low[bin] : m.high[bin - 4];
    }

    kernel void w4b_meter_record(constant W4bMeter& m [[buffer(0)]],
                                texture2d<float> spectrum [[texture(0)]],
                                texture2d<half, access::write> history [[texture(1)]],
                                uint x [[thread_position_in_grid]]) {
        float v = w4b_bin(spectrum, m, (float(x) + 0.5f) / float(history.get_width()));
        history.write(half4(half(v)), uint2(x, m.info.y));
    }

    fragment float4 w4b_meter_panel(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]],
                                    constant W4bMeter& m [[buffer(1)]],
                                    texture2d<float> spectrum [[texture(0)]],
                                    texture2d<half, access::read> history [[texture(1)]]) {
        float2 uv = in.uv;
        float2 plot = (uv - 0.06f) / 0.88f;
        bool inside = all(plot >= 0) && all(plot <= 1);
        float gx = w4b_line(fract(plot.x * 8 + 0.5f) - 0.5f, 0.0f, 8 * f.resolution.w);
        float gy = w4b_line(fract(plot.y * 8 + 0.5f) - 0.5f, 0.0f, 8 * f.resolution.w);
        float3 color = 0.65f * f.p0.rgb + 0.007f;
        if (!inside) return w4b_output(color);
        float gain = 0.25f + 1.5f * f.trim.x;
        color += f.p3.rgb * max(gx, gy) * (0.06f + 0.25f * f.trim.z);

        if (m.info.x == 0) {
            float columns = m.info.w == 0 ? 8.0f : 64.0f;
            float bin = (floor(plot.x * columns) + 0.5f) / columns;
            float energy = saturate(w4b_bin(spectrum, m, bin) * gain);
            float bar = step(1 - energy, plot.y) * step(0.11f, fract(plot.x * columns))
                      * step(fract(plot.x * columns), 0.89f);
            color = mix(color, w4b_palette(f, mix(0.46f, 0.95f, energy)) * (0.38f + 0.62f * plot.y), bar);
        } else if (m.info.x == 1) {
            uint height = history.get_height();
            uint age = uint(plot.y * mix(24.0f, float(height), f.knobs.w));
            if (age < m.info.z) {
                uint x = min(uint(plot.x * history.get_width()), history.get_width() - 1);
                uint row = (m.info.y + height - 1 - age) % height;
                float v = saturate(float(history.read(uint2(x, row)).r) * gain);
                color += w4b_palette(f, 0.18f + 0.79f * v) * v;
            }
        } else {
            float2 p = w4b_plane(uv, f);
            float guide = max(w4b_line(p.x, 0.0f, 2 * f.resolution.w),
                              w4b_line(p.y, 0.0f, 2 * f.resolution.w));
            if (m.info.x >= 3) {
                guide = max(guide, w4b_line(length(p) - 0.78f, 0.0f, 2 * f.resolution.w));
            }
            color += f.p3.rgb * guide * (0.10f + 0.25f * f.trim.z);
        }
        return w4b_output(color);
    }

    float2 w4b_stereo(texture2d<float, access::read> wave, uint index) {
        float2 sample = wave.read(uint2(index, 0)).rg;
        return select(float2(0), clamp(sample, -1.0f, 1.0f), isfinite(sample));
    }

    vertex W4bVertex w4b_meter_trace(uint id [[vertex_id]], constant W4bFrame& f [[buffer(0)]],
                                    constant W4bMeter& m [[buffer(1)]], constant uint& count [[buffer(2)]],
                                    texture2d<float, access::read> wave [[texture(0)]]) {
        float t = float(id) / float(count - 1);
        uint index = uint(t * float(wave.get_width() - 1));
        float2 s = w4b_stereo(wave, index);
        float gain = (0.25f + 1.5f * f.trim.x) * (0.45f + 0.9f * f.knobs.x);
        float2 p;
        if (m.info.x == 2) {
            p = float2((2 * t - 1) * 0.88f, clamp((s.x + s.y) * 0.42f * gain, -0.88f, 0.88f));
        } else {
            p = m.info.x == 3 ? float2(s.x - s.y, s.x + s.y) * 0.5f : s;
            p = clamp(p * (0.79f * gain), -0.88f, 0.88f);
            p.x /= max(1.0f, f.resolution.z);
        }
        return { float4(p, 0, 1), float2(t, 0) };
    }

    fragment float4 w4b_meter_ink(W4bVertex in [[stage_in]]) {
        return float4(mix(float3(0.20f, 0.57f, 0.65f), float3(0.72f, 0.98f, 0.87f), in.uv.x), 1);
    }
    """#
}
